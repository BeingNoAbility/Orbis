//! Task cancellation/pause control and Additive-Increase / Multiplicative-Decrease
//! (AIMD) concurrency controller for HTTP 429 protection.

use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;

use tokio::sync::Notify;

use crate::error::{CoreError, CoreResult};

/// Distinguishes user pause (keep `.part` + SQLite chunks) from cancel (delete `.part`).
#[derive(Debug, Default)]
pub(crate) struct TaskControl {
    pub(crate) cancel: AtomicBool,
    pub(crate) pause: AtomicBool,
    stop_notify: Notify,
}

impl TaskControl {
    pub(crate) fn request_cancel(&self) {
        self.cancel.store(true, Ordering::SeqCst);
        self.stop_notify.notify_waiters();
    }

    pub(crate) fn request_pause(&self) {
        self.pause.store(true, Ordering::SeqCst);
        self.stop_notify.notify_waiters();
    }

    pub(crate) async fn stopped(&self) {
        let notified = self.stop_notify.notified();
        tokio::pin!(notified);
        // Pin + enable BEFORE checking atomics so a concurrent `notify_waiters()`
        // can never slip in between the flag read and awaiting the future.
        notified.as_mut().enable();
        if self.is_stopped() {
            return;
        }
        notified.await;
    }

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
#[derive(Debug)]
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

    #[cfg(test)]
    pub(crate) fn current_limit(&self) -> usize {
        self.current_limit.load(Ordering::SeqCst)
    }

    pub(crate) async fn acquire(self: &Arc<Self>, control: &TaskControl) -> CoreResult<AimdPermit> {
        loop {
            let notified = self.notify.notified();
            tokio::pin!(notified);
            notified.as_mut().enable();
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
                biased;
                () = control.stopped() => {}
                () = notified => {}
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn aimd_multiplicative_decrease_floors_at_one_and_recovers_additively() {
        let aimd = AimdController::new(8);
        assert_eq!(aimd.current_limit(), 8);

        aimd.on_rate_limited();
        assert_eq!(aimd.current_limit(), 4);
        aimd.on_rate_limited();
        assert_eq!(aimd.current_limit(), 2);
        aimd.on_rate_limited();
        assert_eq!(aimd.current_limit(), 1);
        // Repeated rate limits must never drop below 1 (prevents deadlock).
        aimd.on_rate_limited();
        assert_eq!(aimd.current_limit(), 1);

        // One success is not enough to ramp up; two consecutive successes add +1.
        aimd.on_success();
        assert_eq!(aimd.current_limit(), 1);
        aimd.on_success();
        assert_eq!(aimd.current_limit(), 2);

        // Rate limit resets consecutive_ok counter.
        aimd.on_success();
        aimd.on_rate_limited();
        assert_eq!(aimd.current_limit(), 1);
        aimd.on_success();
        assert_eq!(aimd.current_limit(), 1);

        // Additive increase caps at max_concurrency.
        for _ in 0..40 {
            aimd.on_success();
        }
        assert_eq!(aimd.current_limit(), 8);
    }

    #[tokio::test]
    async fn aimd_acquire_blocks_at_limit_and_aborts_on_cancel() {
        let aimd = Arc::new(AimdController::new(1));
        let ctrl = Arc::new(TaskControl::default());

        let permit = aimd.acquire(&ctrl).await.unwrap();
        let aimd2 = Arc::clone(&aimd);
        let ctrl2 = Arc::clone(&ctrl);
        let waiter = tokio::spawn(async move { aimd2.acquire(&ctrl2).await });

        tokio::task::yield_now().await;
        ctrl.request_cancel();

        let err = waiter.await.unwrap().err().unwrap();
        assert!(matches!(err, CoreError::Cancelled));
        drop(permit);
    }

    #[tokio::test]
    async fn aimd_still_grants_permit_after_repeated_rate_limits() {
        let aimd = Arc::new(AimdController::new(4));
        for _ in 0..6 {
            aimd.on_rate_limited();
        }
        assert_eq!(aimd.current_limit(), 1);
        let ctrl = TaskControl::default();
        let _permit =
            tokio::time::timeout(std::time::Duration::from_millis(200), aimd.acquire(&ctrl))
                .await
                .expect("AIMD limit must remain >= 1")
                .unwrap();
    }
}
