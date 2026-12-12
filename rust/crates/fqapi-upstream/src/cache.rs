use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const ORDER_COMPACT_FACTOR: usize = 4;
const ORDER_COMPACT_MIN: usize = 64;
const TIMEPOINTS_FALLBACK_CAPACITY: usize = 2048;

struct CacheEntry<V> {
    value: V,
    inserted_at: Instant,
    seq: u64,
}

struct CacheInner<V> {
    entries: HashMap<String, CacheEntry<V>>,
    order: VecDeque<(String, u64)>,
    next_seq: u64,
}

/// Thread-safe bounded TTL cache with LRU-style eviction on capacity.
pub struct TtlCache<V> {
    max_entries: usize,
    ttl: Duration,
    inner: Mutex<CacheInner<V>>,
}

impl<V: Clone> TtlCache<V> {
    pub fn new(max_entries: usize, ttl: Duration) -> Self {
        Self {
            max_entries,
            ttl,
            inner: Mutex::new(CacheInner {
                entries: HashMap::with_capacity(max_entries.min(256)),
                order: VecDeque::with_capacity(max_entries.min(256)),
                next_seq: 0,
            }),
        }
    }

    pub fn get(&self, key: &str) -> Option<V> {
        self.get_at(key, Instant::now())
    }

    pub fn get_if(&self, key: &str, bypass: bool) -> Option<V> {
        if bypass {
            return None;
        }
        self.get(key)
    }

    pub fn insert(&self, key: impl Into<String>, value: V) {
        self.insert_at(key.into(), value, Instant::now());
    }

    pub fn remove(&self, key: &str) {
        if let Ok(mut inner) = self.inner.lock() {
            inner.entries.remove(key);
        }
    }

    pub fn clear(&self) {
        if let Ok(mut inner) = self.inner.lock() {
            inner.entries.clear();
            inner.order.clear();
        }
    }

    pub fn len(&self) -> usize {
        self.len_at(Instant::now())
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    fn is_expired(&self, entry: &CacheEntry<V>, now: Instant) -> bool {
        now.saturating_duration_since(entry.inserted_at) >= self.ttl
    }

    pub(crate) fn get_at(&self, key: &str, now: Instant) -> Option<V> {
        if self.max_entries == 0 || self.ttl.is_zero() {
            return None;
        }
        let mut inner = self.inner.lock().ok()?;
        let expired = inner
            .entries
            .get(key)
            .map(|entry| self.is_expired(entry, now))?;
        if expired {
            inner.entries.remove(key);
            return None;
        }

        inner.next_seq = inner.next_seq.wrapping_add(1);
        let seq = inner.next_seq;
        let value = {
            let entry = inner.entries.get_mut(key)?;
            entry.seq = seq;
            entry.value.clone()
        };
        inner.order.push_back((key.to_string(), seq));
        self.maybe_compact(&mut inner);
        Some(value)
    }

    pub(crate) fn insert_at(&self, key: String, value: V, now: Instant) {
        if self.max_entries == 0 || self.ttl.is_zero() {
            return;
        }
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };

        let ttl = self.ttl;
        if !inner.entries.contains_key(&key) && inner.entries.len() >= self.max_entries {
            inner
                .entries
                .retain(|_, entry| now.saturating_duration_since(entry.inserted_at) < ttl);
            while inner.entries.len() >= self.max_entries {
                let Some((old_key, old_seq)) = inner.order.pop_front() else {
                    if let Some(any_key) = inner.entries.keys().next().cloned() {
                        inner.entries.remove(&any_key);
                    }
                    break;
                };
                if inner
                    .entries
                    .get(&old_key)
                    .is_some_and(|entry| entry.seq == old_seq)
                {
                    inner.entries.remove(&old_key);
                }
            }
        }

        inner.next_seq = inner.next_seq.wrapping_add(1);
        let seq = inner.next_seq;
        inner.entries.insert(
            key.clone(),
            CacheEntry {
                value,
                inserted_at: now,
                seq,
            },
        );
        inner.order.push_back((key, seq));
        self.maybe_compact(&mut inner);
    }

    fn len_at(&self, now: Instant) -> usize {
        let Ok(mut inner) = self.inner.lock() else {
            return 0;
        };
        let ttl = self.ttl;
        inner
            .entries
            .retain(|_, entry| now.saturating_duration_since(entry.inserted_at) < ttl);
        inner.entries.len()
    }

    fn maybe_compact(&self, inner: &mut CacheInner<V>) {
        let threshold = self
            .max_entries
            .saturating_mul(ORDER_COMPACT_FACTOR)
            .max(ORDER_COMPACT_MIN);
        if inner.order.len() <= threshold {
            return;
        }
        let mut compacted = VecDeque::with_capacity(inner.entries.len());
        while let Some((k, seq)) = inner.order.pop_front() {
            if inner.entries.get(&k).is_some_and(|entry| entry.seq == seq) {
                compacted.push_back((k, seq));
            }
        }
        inner.order = compacted;
    }
}

struct BoundedKeySetInner {
    set: HashSet<String>,
    order: VecDeque<String>,
}

/// Thread-safe bounded `HashSet<String>` with FIFO eviction.
pub struct BoundedKeySet {
    max_entries: usize,
    inner: Mutex<BoundedKeySetInner>,
}

impl BoundedKeySet {
    pub fn new(max_entries: usize) -> Self {
        Self {
            max_entries,
            inner: Mutex::new(BoundedKeySetInner {
                set: HashSet::with_capacity(max_entries.min(256)),
                order: VecDeque::with_capacity(max_entries.min(256)),
            }),
        }
    }

    pub fn contains(&self, key: &str) -> bool {
        self.inner
            .lock()
            .map(|inner| inner.set.contains(key))
            .unwrap_or(false)
    }

    pub fn insert(&self, key: impl Into<String>) {
        if self.max_entries == 0 {
            return;
        }
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        let key = key.into();
        if inner.set.contains(&key) {
            return;
        }
        while inner.set.len() >= self.max_entries {
            if let Some(oldest) = inner.order.pop_front() {
                inner.set.remove(&oldest);
            } else {
                break;
            }
        }
        inner.order.push_back(key.clone());
        inner.set.insert(key);
    }

    pub fn len(&self) -> usize {
        self.inner.lock().map(|inner| inner.set.len()).unwrap_or(0)
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// Shared bounded TTL caches and fallback state attached to `UpstreamClient` / `Ctx`.
pub struct CacheStore {
    pub book_detail: TtlCache<Arc<Vec<u8>>>,
    pub book_directory: TtlCache<Arc<Vec<u8>>>,
    pub audio_tones: TtlCache<Arc<Vec<u8>>>,
    pub fonts: TtlCache<Arc<Vec<u8>>>,
    pub timepoints_fallback: BoundedKeySet,
}

impl CacheStore {
    pub fn new() -> Self {
        Self {
            book_detail: TtlCache::new(256, Duration::from_secs(300)),
            book_directory: TtlCache::new(128, Duration::from_secs(300)),
            audio_tones: TtlCache::new(128, Duration::from_secs(600)),
            fonts: TtlCache::new(32, Duration::from_secs(1800)),
            timepoints_fallback: BoundedKeySet::new(TIMEPOINTS_FALLBACK_CAPACITY),
        }
    }
}

impl Default for CacheStore {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn ttl_cache_expires_entries_and_supports_force_bypass() {
        let cache = TtlCache::new(8, Duration::from_secs(300));
        let t0 = Instant::now();
        cache.insert_at("b1".to_string(), json!({"id": 1}), t0);

        // Hit before TTL
        assert_eq!(
            cache.get_at("b1", t0 + Duration::from_secs(299)),
            Some(json!({"id": 1}))
        );
        // Bypass ignores cached entry even before TTL
        assert_eq!(cache.get_if("b1", true), None);
        assert_eq!(cache.get_if("b1", false), Some(json!({"id": 1})));

        // Expired at/after TTL
        assert_eq!(cache.get_at("b1", t0 + Duration::from_secs(300)), None);
        assert_eq!(cache.len_at(t0 + Duration::from_secs(300)), 0);
    }

    #[test]
    fn ttl_cache_evicts_least_recently_used_at_capacity() {
        let cache = TtlCache::new(2, Duration::from_secs(300));
        let t0 = Instant::now();
        cache.insert_at("k1".to_string(), json!(1), t0);
        cache.insert_at("k2".to_string(), json!(2), t0 + Duration::from_millis(1));
        // Touch k1 so k2 becomes least recently used
        assert_eq!(
            cache.get_at("k1", t0 + Duration::from_millis(2)),
            Some(json!(1))
        );
        cache.insert_at("k3".to_string(), json!(3), t0 + Duration::from_millis(3));

        assert_eq!(
            cache.get_at("k1", t0 + Duration::from_millis(4)),
            Some(json!(1))
        );
        assert_eq!(cache.get_at("k2", t0 + Duration::from_millis(4)), None);
        assert_eq!(
            cache.get_at("k3", t0 + Duration::from_millis(4)),
            Some(json!(3))
        );
    }

    #[test]
    fn bounded_key_set_evicts_oldest_when_full() {
        let set = BoundedKeySet::new(2);
        set.insert("b1");
        set.insert("b2");
        assert!(set.contains("b1"));
        assert!(set.contains("b2"));
        set.insert("b3");
        assert!(!set.contains("b1"));
        assert!(set.contains("b2"));
        assert!(set.contains("b3"));
        assert_eq!(set.len(), 2);
    }
}
