use std::sync::{Arc, Mutex, Weak};

use tokio::sync::watch;

struct Inner {
    tx: watch::Sender<bool>,
    children: Mutex<Vec<Weak<Inner>>>,
}

#[derive(Clone)]
pub struct CancelToken {
    inner: Arc<Inner>,
}

impl Default for CancelToken {
    fn default() -> Self {
        Self::new()
    }
}

impl CancelToken {
    pub fn new() -> Self {
        let (tx, _) = watch::channel(false);
        Self {
            inner: Arc::new(Inner {
                tx,
                children: Mutex::new(Vec::new()),
            }),
        }
    }

    pub fn is_cancelled(&self) -> bool {
        *self.inner.tx.borrow()
    }

    pub fn child_token(&self) -> Self {
        let mut children = self
            .inner
            .children
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if *self.inner.tx.borrow() {
            let (tx, _) = watch::channel(true);
            return Self {
                inner: Arc::new(Inner {
                    tx,
                    children: Mutex::new(Vec::new()),
                }),
            };
        }
        children.retain(|weak| weak.strong_count() > 0);
        let child = Self::new();
        children.push(Arc::downgrade(&child.inner));
        child
    }

    pub fn cancel(&self) {
        let mut stack = vec![Arc::clone(&self.inner)];
        while let Some(node) = stack.pop() {
            node.tx.send_if_modified(|cancelled| {
                if *cancelled {
                    false
                } else {
                    *cancelled = true;
                    true
                }
            });
            let children =
                std::mem::take(&mut *node.children.lock().unwrap_or_else(|e| e.into_inner()));
            for weak in children {
                if let Some(child) = weak.upgrade() {
                    stack.push(child);
                }
            }
        }
    }

    pub async fn cancelled(&self) {
        let mut rx = self.inner.tx.subscribe();
        if *rx.borrow_and_update() {
            return;
        }
        while rx.changed().await.is_ok() {
            if *rx.borrow_and_update() {
                return;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::CancelToken;

    #[test]
    fn parent_cancels_children_and_grandchildren_without_leaking_dropped() {
        let root = CancelToken::new();
        for _ in 0..50 {
            let transient = root.child_token();
            drop(transient);
        }
        let child = root.child_token();
        let sibling = root.child_token();
        let grandchild = child.child_token();
        assert_eq!(root.inner.children.lock().unwrap().len(), 2);

        child.cancel();
        assert!(child.is_cancelled());
        assert!(grandchild.is_cancelled());
        assert!(!root.is_cancelled());
        assert!(!sibling.is_cancelled());

        root.cancel();
        assert!(root.is_cancelled());
        assert!(sibling.is_cancelled());
        assert!(root.child_token().is_cancelled());
    }

    #[tokio::test]
    async fn async_cancelled_wakes_on_parent_cancel() {
        let root = CancelToken::new();
        let child = root.child_token();
        let waiter = tokio::spawn(async move {
            child.cancelled().await;
            child.is_cancelled()
        });
        tokio::task::yield_now().await;
        root.cancel();
        assert!(waiter.await.unwrap());
    }
}
