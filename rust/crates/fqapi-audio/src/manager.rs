//! Priority queue, concurrency limit, pause/resume and retry policy for audio
//! downloads — the Rust counterpart of `AudioDownloader`'s scheduler
//! (`lib/services/audio_downloader.dart`).
//!
//! Ordering: the queue is a min-heap over `(index, seq)`, so the chapter nearest to the
//! reading position always wins and ties fall back to enqueue order. Pausing cancels the
//! active transfer through a `watch` channel and deliberately keeps the `.part` so the
//! next attempt resumes from the saved offset once the request carries the stored
//! identity of that part; without one the transfer starts over from byte 0.

use std::cmp::Ordering;
use std::collections::{BTreeMap, BinaryHeap, HashSet};
use std::future::Future;
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering as AtomicOrdering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::watch;

use crate::transfer::{self, AudioPaths, TransferError};
use crate::types::{
    AudioDownloadStatus, AudioDownloadTaskSnapshot, AudioSource, AudioTransferParams,
    AudioTransferResult, DownloadIdentity, DownloadKey, TransferProgressEvent,
};

/// Dart `_defaultProgressInterval`.
pub const SNAPSHOT_INTERVAL: Duration = Duration::from_millis(150);
/// Dart `_maxAttempts`.
pub const MAX_ATTEMPTS: u32 = 3;
/// Retry dwell times after attempt 1 and attempt 2.
pub const RETRY_BACKOFF: [Duration; 2] = [Duration::from_millis(300), Duration::from_millis(800)];

/// Boxed transfer future returned by [`AudioTransferRunner`].
pub type TransferFuture =
    Pin<Box<dyn Future<Output = Result<AudioTransferResult, TransferError>> + Send>>;

/// Boxed progress sink handed to a runner.
pub type ProgressSink = Box<dyn FnMut(TransferProgressEvent) + Send>;

/// Pluggable transfer implementation; the default one is [`HttpTransferRunner`].
pub trait AudioTransferRunner: Send + Sync + 'static {
    fn run(
        &self,
        params: AudioTransferParams,
        cancel: watch::Receiver<bool>,
        progress: ProgressSink,
    ) -> TransferFuture;
}

/// Production runner: the resumable HTTP transfer in [`crate::transfer`].
#[derive(Debug, Default, Clone, Copy)]
pub struct HttpTransferRunner;

impl AudioTransferRunner for HttpTransferRunner {
    fn run(
        &self,
        params: AudioTransferParams,
        cancel: watch::Receiver<bool>,
        mut progress: ProgressSink,
    ) -> TransferFuture {
        Box::pin(async move { transfer::transfer_audio_file(params, cancel, &mut *progress).await })
    }
}

/// Manager tuning. Defaults mirror the Dart constants.
#[derive(Debug, Clone)]
pub struct AudioDownloadManagerConfig {
    pub concurrency: usize,
    pub max_attempts: u32,
    /// `None` publishes every change immediately; `Some` coalesces bursts.
    pub snapshot_interval: Option<Duration>,
    pub connect_timeout: Duration,
    pub read_timeout: Duration,
}

impl Default for AudioDownloadManagerConfig {
    fn default() -> Self {
        Self {
            concurrency: 2,
            max_attempts: MAX_ATTEMPTS,
            snapshot_interval: Some(SNAPSHOT_INTERVAL),
            connect_timeout: transfer::CONNECT_TIMEOUT,
            read_timeout: transfer::READ_TIMEOUT,
        }
    }
}

/// One chapter queued for download.
#[derive(Debug, Clone)]
pub struct AudioDownloadRequest {
    pub key: DownloadKey,
    pub title: String,
    pub index: i64,
    pub source: AudioSource,
    pub stored_identity: Option<DownloadIdentity>,
}

impl AudioDownloadRequest {
    pub fn new(
        key: DownloadKey,
        title: impl Into<String>,
        index: i64,
        source: AudioSource,
    ) -> Self {
        Self {
            key,
            title: title.into(),
            index,
            source,
            stored_identity: None,
        }
    }

    pub fn with_stored_identity(mut self, identity: Option<DownloadIdentity>) -> Self {
        self.stored_identity = identity;
        self
    }
}

/// Queue entry; `Ord` is reversed so [`BinaryHeap`] pops the smallest `(index, seq)`.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Queued {
    index: i64,
    seq: u64,
    key: DownloadKey,
    generation: u64,
}

impl Ord for Queued {
    fn cmp(&self, other: &Self) -> Ordering {
        other
            .index
            .cmp(&self.index)
            .then_with(|| other.seq.cmp(&self.seq))
    }
}

impl PartialOrd for Queued {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

#[derive(Debug)]
struct TaskState {
    request: AudioDownloadRequest,
    snapshot: AudioDownloadTaskSnapshot,
    generation: u64,
    attempts: u32,
    paused: bool,
}

#[derive(Debug)]
struct ActiveRun {
    key: DownloadKey,
    generation: u64,
    cancel: watch::Sender<bool>,
}

#[derive(Debug, Default)]
struct State {
    tasks: BTreeMap<DownloadKey, TaskState>,
    queue: BinaryHeap<Queued>,
    runs: Vec<ActiveRun>,
    discarding: HashSet<DownloadKey>,
    next_seq: u64,
}

struct Inner {
    offline_dir: PathBuf,
    config: AudioDownloadManagerConfig,
    runner: Arc<dyn AudioTransferRunner>,
    state: Mutex<State>,
    snapshots: watch::Sender<Vec<AudioDownloadTaskSnapshot>>,
    publish_pending: AtomicBool,
}

fn retry_delay(attempt: u32) -> Duration {
    let index = (attempt.saturating_sub(1) as usize).min(RETRY_BACKOFF.len() - 1);
    RETRY_BACKOFF[index]
}

impl Inner {
    fn snapshots_now(&self) -> Vec<AudioDownloadTaskSnapshot> {
        let state = self.state.lock().unwrap();
        let mut list: Vec<AudioDownloadTaskSnapshot> = state
            .tasks
            .values()
            .map(|task| task.snapshot.clone())
            .collect();
        list.sort_by(|left, right| {
            left.index
                .cmp(&right.index)
                .then_with(|| left.item_id.cmp(&right.item_id))
                .then_with(|| left.tone_id.cmp(&right.tone_id))
        });
        list
    }

    fn publish_now(&self) {
        self.snapshots.send_replace(self.snapshots_now());
    }

    /// Coalesces bursts of progress events into one snapshot per interval.
    fn schedule_publish(self: &Arc<Self>) {
        let Some(interval) = self.config.snapshot_interval else {
            self.publish_now();
            return;
        };
        if self.publish_pending.swap(true, AtomicOrdering::SeqCst) {
            return;
        }
        let inner = Arc::clone(self);
        tokio::spawn(async move {
            tokio::time::sleep(interval).await;
            inner.publish_pending.store(false, AtomicOrdering::SeqCst);
            inner.publish_now();
        });
    }

    fn enqueue(self: &Arc<Self>, request: AudioDownloadRequest) {
        let key = request.key.clone();
        let index = request.index;
        let mut state = self.state.lock().unwrap();
        let generation = state
            .tasks
            .get(&key)
            .map(|task| task.generation + 1)
            .unwrap_or(0);
        let mut snapshot = AudioDownloadTaskSnapshot::new(&key, request.title.clone(), index);
        if let Some(identity) = request.stored_identity.as_ref() {
            snapshot.total = Some(identity.total);
        }
        state.tasks.insert(
            key.clone(),
            TaskState {
                request,
                snapshot,
                generation,
                attempts: 0,
                paused: false,
            },
        );
        state.next_seq += 1;
        let seq = state.next_seq;
        state.queue.push(Queued {
            index,
            seq,
            key,
            generation,
        });
        drop(state);
        self.publish_now();
        self.pump();
    }

    fn pause(self: &Arc<Self>, key: &DownloadKey) -> bool {
        let mut state = self.state.lock().unwrap();
        let paused_now = {
            let Some(task) = state.tasks.get_mut(key) else {
                return false;
            };
            match task.snapshot.status {
                AudioDownloadStatus::Waiting | AudioDownloadStatus::Downloading => {
                    task.paused = true;
                    task.snapshot.status = AudioDownloadStatus::Paused;
                    true
                }
                _ => false,
            }
        };
        if !paused_now {
            return false;
        }
        let cancel = state
            .runs
            .iter()
            .find(|run| &run.key == key)
            .map(|run| run.cancel.clone());
        drop(state);
        if let Some(cancel) = cancel {
            let _ = cancel.send(true);
        }
        self.publish_now();
        true
    }

    fn resume(self: &Arc<Self>, key: &DownloadKey) -> bool {
        let mut state = self.state.lock().unwrap();
        let queued = {
            let Some(task) = state.tasks.get_mut(key) else {
                return false;
            };
            match task.snapshot.status {
                AudioDownloadStatus::Paused
                | AudioDownloadStatus::Failed
                | AudioDownloadStatus::Waiting => {}
                _ => return false,
            }
            task.generation += 1;
            task.paused = false;
            task.snapshot.status = AudioDownloadStatus::Waiting;
            task.snapshot.error = None;
            task.attempts = 0;
            (task.generation, task.snapshot.index)
        };
        state.next_seq += 1;
        let seq = state.next_seq;
        let (generation, index) = queued;
        state.queue.push(Queued {
            index,
            seq,
            key: key.clone(),
            generation,
        });
        drop(state);
        self.publish_now();
        self.pump();
        true
    }

    /// Cancels a running transfer, keeping the `.part` for a later resume.
    fn cancel(self: &Arc<Self>, key: &DownloadKey) -> bool {
        self.pause(key)
    }

    /// Drops a task and its resumable `.part`; active transfers are cancelled first so the
    /// deletion never races a live writer.
    fn discard(self: &Arc<Self>, key: &DownloadKey) -> bool {
        let mut state = self.state.lock().unwrap();
        let existed = state.tasks.remove(key).is_some();
        if let Some(index) = state.runs.iter().position(|run| &run.key == key) {
            let run = state.runs.remove(index);
            state.discarding.insert(key.clone());
            let _ = run.cancel.send(true);
            drop(state);
            self.publish_now();
            return true;
        }
        drop(state);
        self.publish_now();
        let inner = Arc::clone(self);
        let key = key.clone();
        tokio::spawn(async move {
            inner.remove_part_files(&key).await;
        });
        existed
    }

    async fn remove_part_files(&self, key: &DownloadKey) {
        if let Ok(paths) = AudioPaths::resolve(&self.offline_dir, key).await {
            let _ = paths.remove_part().await;
        }
    }

    fn pump(self: &Arc<Self>) {
        loop {
            let next = {
                let mut state = self.state.lock().unwrap();
                if state.runs.len() >= self.config.concurrency.max(1) {
                    return;
                }
                let mut chosen = None;
                while let Some(queued) = state.queue.pop() {
                    let ready = state.tasks.get(&queued.key).is_some_and(|task| {
                        task.generation == queued.generation
                            && task.snapshot.status == AudioDownloadStatus::Waiting
                    });
                    if ready {
                        chosen = Some(queued);
                        break;
                    }
                }
                let Some(queued) = chosen else {
                    return;
                };
                let task = state
                    .tasks
                    .get_mut(&queued.key)
                    .expect("queued task still present");
                task.snapshot.status = AudioDownloadStatus::Downloading;
                task.snapshot.error = None;
                let request = task.request.clone();
                let attempts = task.attempts;
                let (cancel, receiver) = watch::channel(false);
                state.runs.push(ActiveRun {
                    key: queued.key.clone(),
                    generation: queued.generation,
                    cancel,
                });
                (queued, request, attempts, receiver)
            };
            let (queued, request, attempts, receiver) = next;
            let inner = Arc::clone(self);
            tokio::spawn(async move {
                inner
                    .run_task(queued.key, request, queued.generation, attempts, receiver)
                    .await;
            });
        }
    }

    fn schedule_retry(
        self: &Arc<Self>,
        key: DownloadKey,
        generation: u64,
        index: i64,
        delay: Duration,
    ) {
        let inner = Arc::clone(self);
        tokio::spawn(async move {
            tokio::time::sleep(delay).await;
            let mut state = inner.state.lock().unwrap();
            let ready = state.tasks.get(&key).is_some_and(|task| {
                task.generation == generation
                    && task.snapshot.status == AudioDownloadStatus::Waiting
            });
            if !ready {
                return;
            }
            state.next_seq += 1;
            let seq = state.next_seq;
            state.queue.push(Queued {
                index,
                seq,
                key: key.clone(),
                generation,
            });
            drop(state);
            inner.pump();
        });
    }

    async fn run_task(
        self: Arc<Self>,
        key: DownloadKey,
        request: AudioDownloadRequest,
        generation: u64,
        attempts: u32,
        cancel: watch::Receiver<bool>,
    ) {
        let params = AudioTransferParams::new(
            request.key.clone(),
            request.source.clone(),
            self.offline_dir.clone(),
        )
        .with_stored_identity(request.stored_identity.clone())
        .with_timeouts(self.config.connect_timeout, self.config.read_timeout);

        let progress_inner = Arc::clone(&self);
        let progress_key = key.clone();
        let progress: ProgressSink = Box::new(move |event| {
            let changed = {
                let mut state = progress_inner.state.lock().unwrap();
                match state.tasks.get_mut(&progress_key) {
                    Some(task)
                        if task.generation == generation
                            && task.snapshot.status == AudioDownloadStatus::Downloading =>
                    {
                        task.snapshot.received = event.received;
                        if event.total.is_some() {
                            task.snapshot.total = event.total;
                        }
                        true
                    }
                    _ => false,
                }
            };
            if changed {
                progress_inner.schedule_publish();
            }
        });

        let result = self.runner.run(params, cancel, progress).await;

        let mut retry = None;
        let discarded;
        {
            let mut state = self.state.lock().unwrap();
            state
                .runs
                .retain(|run| !(run.key == key && run.generation == generation));
            discarded = state.discarding.remove(&key);
            let current = state
                .tasks
                .get(&key)
                .is_some_and(|task| task.generation == generation);
            if current {
                let task = state.tasks.get_mut(&key).expect("current task present");
                match result {
                    Ok(done) => {
                        task.snapshot.status = AudioDownloadStatus::Completed;
                        task.snapshot.received = done.bytes;
                        task.snapshot.total = Some(done.bytes);
                        task.snapshot.error = None;
                    }
                    Err(error) => {
                        if error.is_cancelled() {
                            task.snapshot.status = if task.paused {
                                AudioDownloadStatus::Paused
                            } else {
                                AudioDownloadStatus::Waiting
                            };
                        } else {
                            let attempt = attempts + 1;
                            let reason = error.to_string();
                            task.attempts = attempt;
                            if error.retryable() && attempt < self.config.max_attempts {
                                task.snapshot.status = AudioDownloadStatus::Waiting;
                                task.snapshot.error = Some(reason);
                                retry =
                                    Some((generation, task.snapshot.index, retry_delay(attempt)));
                            } else {
                                task.snapshot.status = AudioDownloadStatus::Failed;
                                task.snapshot.error = Some(reason);
                            }
                        }
                    }
                }
            }
        }

        if discarded {
            self.remove_part_files(&key).await;
        }
        self.publish_now();
        if let Some((generation, index, delay)) = retry {
            self.schedule_retry(key.clone(), generation, index, delay);
        }
        self.pump();
    }
}

/// Concurrency-limited, priority-ordered audio download manager.
///
/// Must be used from inside a Tokio runtime: queue pumping and snapshot publishing spawn
/// short-lived tasks.
#[derive(Clone)]
pub struct AudioDownloadManager {
    inner: Arc<Inner>,
}

impl AudioDownloadManager {
    pub fn new(offline_dir: impl Into<PathBuf>) -> Self {
        Self::with_config(offline_dir, AudioDownloadManagerConfig::default())
    }

    pub fn with_config(
        offline_dir: impl Into<PathBuf>,
        config: AudioDownloadManagerConfig,
    ) -> Self {
        Self::with_runner(offline_dir, config, Arc::new(HttpTransferRunner))
    }

    pub fn with_runner(
        offline_dir: impl Into<PathBuf>,
        config: AudioDownloadManagerConfig,
        runner: Arc<dyn AudioTransferRunner>,
    ) -> Self {
        let (snapshots, _) = watch::channel(Vec::new());
        Self {
            inner: Arc::new(Inner {
                offline_dir: offline_dir.into(),
                config,
                runner,
                state: Mutex::new(State::default()),
                snapshots,
                publish_pending: AtomicBool::new(false),
            }),
        }
    }

    /// Throttled task list (one update per `snapshot_interval`).
    pub fn subscribe(&self) -> watch::Receiver<Vec<AudioDownloadTaskSnapshot>> {
        self.inner.snapshots.subscribe()
    }

    pub fn snapshots(&self) -> Vec<AudioDownloadTaskSnapshot> {
        self.inner.snapshots_now()
    }

    pub fn snapshot(&self, key: &DownloadKey) -> Option<AudioDownloadTaskSnapshot> {
        let state = self.inner.state.lock().unwrap();
        state.tasks.get(key).map(|task| task.snapshot.clone())
    }

    pub fn enqueue(&self, request: AudioDownloadRequest) {
        self.inner.enqueue(request);
    }

    /// Cancels the active transfer and marks the task paused; `.part` survives.
    pub fn pause(&self, key: &DownloadKey) -> bool {
        self.inner.pause(key)
    }

    /// Alias of [`Self::pause`]: cancels the transfer without deleting saved bytes.
    pub fn cancel(&self, key: &DownloadKey) -> bool {
        self.inner.cancel(key)
    }

    pub fn resume(&self, key: &DownloadKey) -> bool {
        self.inner.resume(key)
    }

    /// Cancels and deletes the task and its `.part`.
    pub fn discard(&self, key: &DownloadKey) -> bool {
        self.inner.discard(key)
    }

    /// Cancels every queued and running transfer; saved parts stay on disk.
    pub fn shutdown(&self) {
        let mut state = self.inner.state.lock().unwrap();
        state.queue.clear();
        for task in state.tasks.values_mut() {
            if matches!(
                task.snapshot.status,
                AudioDownloadStatus::Waiting | AudioDownloadStatus::Downloading
            ) {
                task.paused = true;
                task.snapshot.status = AudioDownloadStatus::Paused;
            }
        }
        let cancels: Vec<watch::Sender<bool>> =
            state.runs.iter().map(|run| run.cancel.clone()).collect();
        drop(state);
        for cancel in cancels {
            let _ = cancel.send(true);
        }
        self.inner.publish_now();
    }

    /// Resolves when no task is queued or running (retry back-offs excluded).
    pub async fn wait_idle(&self) {
        loop {
            let busy = {
                let state = self.inner.state.lock().unwrap();
                !state.runs.is_empty()
                    || !state.queue.is_empty()
                    || state.tasks.values().any(|task| {
                        matches!(
                            task.snapshot.status,
                            AudioDownloadStatus::Waiting | AudioDownloadStatus::Downloading
                        )
                    })
            };
            if !busy {
                return;
            }
            tokio::time::sleep(Duration::from_millis(2)).await;
        }
    }

    /// Polls until the task reaches `status`; `None` means the timeout expired.
    pub async fn wait_for_status(
        &self,
        key: &DownloadKey,
        status: AudioDownloadStatus,
        timeout: Duration,
    ) -> Option<AudioDownloadTaskSnapshot> {
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            if let Some(snapshot) = self.snapshot(key) {
                if snapshot.status == status {
                    return Some(snapshot);
                }
            }
            if tokio::time::Instant::now() >= deadline {
                return None;
            }
            tokio::time::sleep(Duration::from_millis(2)).await;
        }
    }

    pub fn concurrency(&self) -> usize {
        self.inner.config.concurrency.max(1)
    }
}

#[allow(dead_code)]
fn active_slot_count(inner: &Inner) -> usize {
    inner.state.lock().unwrap().runs.len()
}

const _: fn() = || {
    let _ = AtomicUsize::new(0);
};
