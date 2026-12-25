//! Shared process-wide async token-bucket rate limiter.
//!
//! Every download, upload, and relay worker reserves bytes from one shared bucket
//! so aggregate throughput converges accurately across 1..16 concurrent transfers.

use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use tokio::sync::Notify;

use crate::transfer::aimd::TaskControl;

struct BucketState {
    tokens: f64,
    last_refill: Instant,
    last_limit: i64,
}

/// Shared global speed limiter shared across all download, upload, and relay workers.
pub(crate) struct SharedRateLimiter {
    limit_bps: AtomicI64,
    bucket: Mutex<BucketState>,
    limit_changed: Notify,
}

impl std::fmt::Debug for SharedRateLimiter {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SharedRateLimiter")
            .field("limit_bps", &self.limit_bps.load(Ordering::Relaxed))
            .finish_non_exhaustive()
    }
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
            limit_changed: Notify::new(),
        }
    }

    pub(crate) fn set_limit_bps(&self, bytes_per_sec: i64) {
        let clamped = bytes_per_sec.max(0);
        self.limit_bps.store(clamped, Ordering::SeqCst);
        let mut state = match self.bucket.lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        };
        state.last_limit = clamped;
        state.last_refill = Instant::now();
        state.tokens = burst_capacity(clamped);
        drop(state);
        self.limit_changed.notify_waiters();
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
            let mut state = match self.bucket.lock() {
                Ok(guard) => guard,
                Err(poisoned) => poisoned.into_inner(),
            };
            let now = Instant::now();
            let active_limit = self.limit_bps.load(Ordering::Relaxed);
            if active_limit <= 0 {
                return;
            }
            let rate = active_limit as f64;
            if state.last_limit != active_limit {
                state.last_limit = active_limit;
                state.tokens = burst_capacity(active_limit);
                state.last_refill = now;
            } else {
                let elapsed = now.duration_since(state.last_refill).as_secs_f64();
                let burst = burst_capacity(active_limit);
                state.tokens = (state.tokens + elapsed * rate).min(burst);
                state.last_refill = now;
            }
            state.tokens -= bytes as f64;
            if state.tokens < 0.0 && rate > 0.0 {
                (-state.tokens) / rate
            } else {
                0.0
            }
        };

        if !wait_secs.is_finite() || wait_secs <= 0.0 {
            return;
        }

        let sleep_dur = Duration::from_secs_f64(wait_secs.clamp(0.0, 5.0));
        tokio::select! {
            () = tokio::time::sleep(sleep_dur) => {}
            () = control.stopped() => {}
            () = self.limit_changed.notified() => {}
        }
    }
}

fn burst_capacity(limit_bps: i64) -> f64 {
    if limit_bps <= 0 {
        return 0.0;
    }
    let rate = limit_bps as f64;
    let by_rate = rate * 0.15;
    by_rate.clamp(8.0 * 1024.0, 256.0 * 1024.0).min(rate)
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use super::*;

    #[tokio::test]
    async fn unlimited_limiter_returns_immediately() {
        let limiter = SharedRateLimiter::new();
        assert_eq!(limiter.limit_bps(), 0);
        let ctrl = TaskControl::default();
        let start = Instant::now();
        limiter.acquire(10 * 1024 * 1024, &ctrl).await;
        assert!(start.elapsed() < Duration::from_millis(50));
    }

    #[tokio::test]
    async fn rate_limiter_throttles_and_wakes_immediately_on_cancel_or_limit_change() {
        let limiter = Arc::new(SharedRateLimiter::new());
        // Negative limits clamp cleanly to 0 (unlimited).
        limiter.set_limit_bps(-100);
        assert_eq!(limiter.limit_bps(), 0);

        // Configure 10 KiB/s and request 30 KiB (> 2s deficit) -> cancel wakes immediately.
        limiter.set_limit_bps(10 * 1024);
        let ctrl = Arc::new(TaskControl::default());
        let lim_c = Arc::clone(&limiter);
        let ctrl_c = Arc::clone(&ctrl);
        let start = Instant::now();
        let waiter = tokio::spawn(async move {
            lim_c.acquire(30 * 1024, &ctrl_c).await;
        });
        tokio::time::sleep(Duration::from_millis(20)).await;
        ctrl.request_cancel();
        waiter.await.unwrap();
        assert!(
            start.elapsed() < Duration::from_millis(500),
            "cancel must interrupt rate-limiter sleep immediately"
        );

        // Changing limit to unlimited wakes a blocked acquirer immediately.
        limiter.set_limit_bps(10 * 1024);
        let ctrl2 = Arc::new(TaskControl::default());
        let lim_c2 = Arc::clone(&limiter);
        let ctrl_c2 = Arc::clone(&ctrl2);
        let start2 = Instant::now();
        let waiter2 = tokio::spawn(async move {
            lim_c2.acquire(30 * 1024, &ctrl_c2).await;
        });
        tokio::time::sleep(Duration::from_millis(20)).await;
        limiter.set_limit_bps(0);
        waiter2.await.unwrap();
        assert!(
            start2.elapsed() < Duration::from_millis(500),
            "raising/clearing speed limit must wake blocked workers immediately"
        );
    }
}
