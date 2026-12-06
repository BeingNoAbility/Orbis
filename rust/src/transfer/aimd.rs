//! Task cancellation/pause control and Additive-Increase / Multiplicative-Decrease
//! (AIMD) concurrency controller for HTTP 429 protection.

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use tokio::sync::Notify;

use crate::error::{CoreError, CoreResult};

/// Distinguishes user pause (keep `.part` + SQLite chunks) from cancel (delete `.part`).
#[derive(Debug, Default)]
pub(crate) struct TaskControl {
    pub(crate) cancel: AtomicBool,
    pub(crate) pause: AtomicBool,
}

impl TaskControl {
    pub(crate) fn is_cancelled(&self) -> bool {
        self.cancel.load(Ordering::SeqCst)
    }

    pub(crate) fn is_paused(&self) -> bool {
        self.pause.load(Ordering::SeqCst)
    }

    pub(crate) fn is_stopped(&self) -> bool {
        self.is_cancelled() || self.is_paused()
    }
}

/// Additive-Increase / Multiplicative-Decrease concurrency limiter for 429 protection.
pub(crate) struct AimdController {
    max_concurrency: usize,
    current_limit: AtomicUsize,
    active: AtomicUsize,
    consecutive_ok: AtomicUsize,
    notify: Notify,
}

impl AimdController {
    pub(crate) fn new(max_concurrency: usize) -> Self {
        let cap = max_concurrency.clamp(1, 16);
        Self {
            max_concurrency: cap,
            current_limit: AtomicUsize::new(cap),
            active: AtomicUsize::new(0),
            consecutive_ok: AtomicUsize::new(0),
            notify: Notify::new(),
        }
    }

    pub(crate) async fn acquire(self: &Arc<Self>, control: &TaskControl) -> CoreResult<AimdPermit> {
        loop {
            if control.is_stopped() {
                return Err(CoreError::Cancelled);
            }
            let limit = self.current_limit.load(Ordering::SeqCst).max(1);
            let cur = self.active.load(Ordering::SeqCst);
            if cur < limit {
                if self
                    .active
                    .compare_exchange(cur, cur + 1, Ordering::SeqCst, Ordering::SeqCst)
                    .is_ok()
                {
                    return Ok(AimdPermit {
                        controller: Arc::clone(self),
                    });
                }
                continue;
            }
            tokio::select! {
                _ = self.notify.notified() => {}
                _ = tokio::time::sleep(Duration::from_millis(50)) => {}
            }
        }
    }

    pub(crate) fn on_rate_limited(&self) {
        self.consecutive_ok.store(0, Ordering::SeqCst);
        let mut cur = self.current_limit.load(Ordering::SeqCst);
        loop {
            let next = (cur / 2).max(1);
            match self
                .current_limit
                .compare_exchange(cur, next, Ordering::SeqCst, Ordering::SeqCst)
            {
                Ok(_) => break,
                Err(actual) => cur = actual,
            }
        }
    }

    pub(crate) fn on_success(&self) {
        let ok = self.consecutive_ok.fetch_add(1, Ordering::SeqCst) + 1;
        if ok >= 2 {
            self.consecutive_ok.store(0, Ordering::SeqCst);
            let mut cur = self.current_limit.load(Ordering::SeqCst);
            while cur < self.max_concurrency {
                match self.current_limit.compare_exchange(
                    cur,
                    cur + 1,
                    Ordering::SeqCst,
                    Ordering::SeqCst,
                ) {
                    Ok(_) => {
                        self.notify.notify_one();
                        break;
                    }
                    Err(actual) => cur = actual,
                }
            }
        }
    }
}

pub(crate) struct AimdPermit {
    controller: Arc<AimdController>,
}

impl Drop for AimdPermit {
    fn drop(&mut self) {
        self.controller.active.fetch_sub(1, Ordering::SeqCst);
        self.controller.notify.notify_one();
    }
}
