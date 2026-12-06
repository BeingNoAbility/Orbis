//! Shared process-wide async token-bucket rate limiter.
//!
//! Unlike naive per-worker sleep loops (which overshoot by N× under N concurrent
//! chunk workers and silently skip small TCP packets at high limits), every worker
//! reserves bytes from one shared bucket so aggregate throughput converges accurately
//! across 1..16 concurrent transfers from 32 KiB/s to 500 MiB/s.

use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::transfer::aimd::TaskControl;

struct BucketState {
    tokens: f64,
    last_refill: Instant,
    last_limit: i64,
}

/// Shared global speed limiter shared across all download and upload workers.
pub(crate) struct SharedRateLimiter {
    limit_bps: AtomicI64,
    bucket: Mutex<BucketState>,
}

impl SharedRateLimiter {
    pub(crate) fn new() -> Self {
        Self {
            limit_bps: AtomicI64::new(0),
            bucket: Mutex::new(BucketState {
                tokens: 0.0,
                last_refill: Instant::now(),
                last_limit: 0,
            }),
        }
    }

    pub(crate) fn set_limit_bps(&self, bytes_per_sec: i64) {
        let clamped = bytes_per_sec.max(0);
        self.limit_bps.store(clamped, Ordering::SeqCst);
        if let Ok(mut state) = self.bucket.lock() {
            state.last_limit = clamped;
            state.last_refill = Instant::now();
            state.tokens = burst_capacity(clamped);
        }
    }

    pub(crate) fn limit_bps(&self) -> i64 {
        self.limit_bps.load(Ordering::SeqCst)
    }

    /// Consumes `bytes` from the shared bucket, sleeping asynchronously without
    /// holding the mutex when the aggregate budget is in deficit.
    pub(crate) async fn acquire(&self, bytes: usize, control: &TaskControl) {
        if bytes == 0 {
            return;
        }
        let limit = self.limit_bps.load(Ordering::Relaxed);
        if limit <= 0 {
            return;
        }

        let wait_secs = {
            let Ok(mut state) = self.bucket.lock() else {
                return;
            };
            let now = Instant::now();
            let active_limit = self.limit_bps.load(Ordering::Relaxed);
            if active_limit <= 0 {
                return;
            }
            if state.last_limit != active_limit {
                state.last_limit = active_limit;
                state.tokens = burst_capacity(active_limit);
                state.last_refill = now;
            } else {
                let elapsed = now.duration_since(state.last_refill).as_secs_f64();
                let burst = burst_capacity(active_limit);
                state.tokens = (state.tokens + elapsed * active_limit as f64).min(burst);
                state.last_refill = now;
            }
            state.tokens -= bytes as f64;
            if state.tokens < 0.0 {
                (-state.tokens) / (active_limit as f64)
            } else {
                0.0
            }
        };

        if wait_secs <= 0.0 {
            return;
        }

        // Sleep in small slices so lifting the speed cap or pausing/cancelling
        // wakes promptly instead of hanging for several seconds.
        let deadline = Instant::now() + Duration::from_secs_f64(wait_secs.min(5.0));
        loop {
            if control.is_stopped() || self.limit_bps.load(Ordering::Relaxed) <= 0 {
                return;
            }
            let now = Instant::now();
            if now >= deadline {
                return;
            }
            let slice = (deadline - now).min(Duration::from_millis(100));
            tokio::time::sleep(slice).await;
        }
    }
}

fn burst_capacity(limit_bps: i64) -> f64 {
    if limit_bps <= 0 {
        return 0.0;
    }
    // Allow 150ms of smoothing burst (clamped between 8 KiB and 256 KiB, never exceeding limit).
    let by_rate = (limit_bps as f64) * 0.15;
    by_rate
        .clamp(8.0 * 1024.0, 256.0 * 1024.0)
        .min(limit_bps as f64)
}
