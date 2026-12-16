//! Best-effort instance-scoped cancellation registry.
//!
//! The C ABI `call` invocation does not carry a request id that the module can
//! correlate with a pending operation. `cancel(instance, requestId)` therefore
//! cancels **every** registered long-running operation for that instance
//! (delay tests, subscription fetches/refreshes) and treats `requestId` as a
//! log-only value. A [`CancelToken`] is created with [`begin`], registered under
//! the instance id, and automatically unregistered on [`Drop`]; cancelling wakes
//! every waiter returned by [`CancelToken::cancelled`] and flips
//! [`CancelToken::is_cancelled`].
//!
//! All state is process-global and poison-safe. Weak references in the registry
//! keep leaked vec entries bounded even if a token is torn down while another
//! thread is mid-cancel; dropping the token removes its entry eagerly.

use std::collections::HashMap;
use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};

use tokio::sync::watch;

struct TokenInner {
    cancelled: AtomicBool,
    tx: watch::Sender<bool>,
}

type Registry = Mutex<HashMap<u64, Vec<Weak<TokenInner>>>>;

fn registry() -> &'static Registry {
    static REGISTRY: OnceLock<Registry> = OnceLock::new();
    REGISTRY.get_or_init(|| Mutex::new(HashMap::new()))
}

fn lock_registry() -> std::sync::MutexGuard<'static, HashMap<u64, Vec<Weak<TokenInner>>>> {
    registry().lock().unwrap_or_else(|e| e.into_inner())
}

/// A cancellation handle for one in-flight long operation.
pub(crate) struct CancelToken {
    instance_id: u64,
    inner: Arc<TokenInner>,
}

impl CancelToken {
    /// Whether this token has been cancelled.
    pub(crate) fn is_cancelled(&self) -> bool {
        self.inner.cancelled.load(Ordering::SeqCst)
    }

    /// A future that resolves once this token is cancelled. It is also safe to
    /// await after cancellation has happened (resolves immediately).
    pub(crate) fn cancelled(&self) -> impl Future<Output = ()> + Send + 'static {
        let mut rx = self.inner.tx.subscribe();
        async move {
            if *rx.borrow() {
                return;
            }
            while rx.changed().await.is_ok() {
                if *rx.borrow() {
                    return;
                }
            }
        }
    }
}

impl Drop for CancelToken {
    fn drop(&mut self) {
        let mut map = lock_registry();
        let Some(entries) = map.get_mut(&self.instance_id) else {
            return;
        };
        entries.retain(|weak| match weak.upgrade() {
            Some(inner) => !Arc::ptr_eq(&inner, &self.inner),
            None => false,
        });
        if entries.is_empty() {
            map.remove(&self.instance_id);
        }
    }
}

/// Begin a cancellable operation for `instance_id`. The returned token's
/// registration is removed automatically when it is dropped.
pub(crate) fn begin(instance_id: u64) -> CancelToken {
    let (tx, _rx) = watch::channel(false);
    let inner = Arc::new(TokenInner {
        cancelled: AtomicBool::new(false),
        tx,
    });
    let mut map = lock_registry();
    let entries = map.entry(instance_id).or_default();
    // Opportunistically prune dead weak refs from earlier panics/drops.
    entries.retain(|weak| weak.strong_count() > 0);
    entries.push(Arc::downgrade(&inner));
    CancelToken { instance_id, inner }
}

/// Best-effort cancel every live token registered for `instance_id`. Returns
/// the number of tokens newly signalled by this call (already-cancelled tokens
/// are not counted twice).
pub(crate) fn cancel_instance(instance_id: u64) -> usize {
    let mut map = lock_registry();
    let Some(entries) = map.get_mut(&instance_id) else {
        return 0;
    };
    let mut signalled = 0usize;
    entries.retain(|weak| {
        let Some(inner) = weak.upgrade() else {
            return false;
        };
        if !inner.cancelled.swap(true, Ordering::SeqCst) {
            inner.tx.send_replace(true);
            signalled += 1;
        }
        true
    });
    signalled
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;

    static NEXT_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

    fn test_id() -> u64 {
        // Keep test ids far away from real ABI instance ids.
        10_000_000_000 + NEXT_ID.fetch_add(1, Ordering::Relaxed)
    }

    fn registered(instance_id: u64) -> usize {
        lock_registry()
            .get(&instance_id)
            .map(|entries| entries.iter().filter(|w| w.strong_count() > 0).count())
            .unwrap_or(0)
    }

    #[test]
    fn cancel_signals_all_tokens_and_is_idempotent() {
        let id = test_id();
        let first = begin(id);
        let second = begin(id);
        assert!(!first.is_cancelled());
        assert!(!second.is_cancelled());
        assert_eq!(registered(id), 2);

        assert_eq!(cancel_instance(id), 2);
        assert!(first.is_cancelled());
        assert!(second.is_cancelled());
        assert_eq!(cancel_instance(id), 0, "already-cancelled tokens are not recounted");

        drop(first);
        drop(second);
        assert_eq!(registered(id), 0, "Drop must unregister tokens");
        assert_eq!(cancel_instance(id), 0, "dropped tokens cannot be cancelled");
    }

    #[test]
    fn cancel_is_scoped_to_one_instance() {
        let a = test_id();
        let b = test_id();
        let token_a = begin(a);
        let token_b = begin(b);
        assert_eq!(cancel_instance(a), 1);
        assert!(token_a.is_cancelled());
        assert!(!token_b.is_cancelled());
        drop(token_a);
        drop(token_b);
    }

    #[test]
    fn cancelled_future_wakes_on_cancel_and_if_already_cancelled() {
        let rt = crate::bounded_runtime().expect("runtime");
        let id = test_id();
        let token = begin(id);
        let already = {
            let id = test_id();
            let token = begin(id);
            assert_eq!(cancel_instance(id), 1);
            // Awaiting a token that was cancelled before `cancelled()` still
            // resolves promptly.
            rt.block_on(async {
                tokio::time::timeout(Duration::from_secs(1), token.cancelled())
                    .await
                    .is_ok()
            })
        };
        assert!(already, "pre-cancelled future must resolve immediately");

        let cancel_thread = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(20));
            assert_eq!(cancel_instance(id), 1);
        });
        let woke = rt.block_on(async {
            tokio::time::timeout(Duration::from_secs(2), token.cancelled())
                .await
                .is_ok()
        });
        cancel_thread.join().unwrap();
        assert!(woke, "cancelled() must wake when cancel_instance fires");
        assert!(token.is_cancelled());
    }

    #[test]
    fn poisoned_registry_lock_self_heals() {
        let id = test_id();
        let poisoned = std::panic::catch_unwind(|| {
            let _guard = registry().lock().unwrap();
            panic!("intentional poison");
        });
        assert!(poisoned.is_err());
        let token = begin(id);
        assert!(!token.is_cancelled());
        assert_eq!(cancel_instance(id), 1);
        assert!(token.is_cancelled());
        drop(token);
        assert_eq!(registered(id), 0);
    }
}
