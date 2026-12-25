import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/media_item.dart';
import 'app_log.dart';
import 'chapter_cache_store.dart';
import 'chapter_text_formatter.dart';

typedef _ChapterPrefetch = ({
  ChapterContent? fetched,
  ({String text, ChapterContent content})? cached,
  Object? error,
});

/// Thrown when an upstream chapter response parses cleanly but carries no
/// usable body text (e.g. blank or title-only). Batch downloads record it and
/// continue instead of aborting the whole book (#923).
class EmptyChapterException implements Exception {
  const EmptyChapterException([this.message = '章节正文为空']);
  final String message;

  @override
  String toString() => message;
}

/// The real failure, in one short line fit for the download report.
///
/// The old batch reported every failure as a network problem. Keep the actual
/// cause instead: transport timeouts, the API's own message,
/// or at least the thrown type. URLs are stripped so an error that embeds a
/// request cannot leak query parameters into a snackbar or the log.
String _downloadFailureReason(Object error) {
  if (error is TimeoutException) return '请求超时';
  if (error is http.ClientException) return '网络请求失败';
  if (error is EmptyChapterException) return error.message;
  if (error is StateError) {
    final text = _oneLineFailure(error.message);
    return text.isEmpty ? '下载失败（StateError）' : text;
  }
  if (error is FormatException) return '返回数据解析失败';
  final text = _oneLineFailure(error.toString());
  if (text.isEmpty || text.startsWith('Instance of ')) {
    return '下载失败（${error.runtimeType}）';
  }
  return text;
}

String _oneLineFailure(String raw, {int limit = 160}) {
  var text = raw
      .replaceAll(RegExp(r'https?://\S+'), '<url>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.length > limit) text = '${text.substring(0, limit)}…';
  return text;
}

/// Progress of one chapter batch, in the shape both surfaces render: the
/// reader's cache panel and the detail page's download action.
@immutable
class ChapterDownloadState {
  const ChapterDownloadState({
    this.running = false,
    this.completed = 0,
    this.total = 0,
    this.incompleteImages = 0,
    this.missingTextChapters = const [],
    this.failed = false,
    this.message,
  });

  final bool running;
  final int completed;
  final int total;

  /// Saved without fresh illustrations: one online view still refreshes them.
  final int incompleteImages;

  /// Confirmed empty chapters skipped during download, in reading order (#923).
  final List<Chapter> missingTextChapters;

  /// True when the batch stopped on a transport/API/parse failure.
  final bool failed;

  /// Final report, or the stop notice. Null before the first batch and while
  /// one is still running.
  final String? message;

  bool get incomplete => !running && !failed && missingTextChapters.isNotEmpty;

  double get fraction => total == 0 ? 0 : completed / total;
}

/// One batch of chapters written through [cache].
///
/// Extracted from the cache sheet so the detail page can download a whole book
/// without it; both now run this loop instead of keeping two copies. The rules
/// the sheet established stay: text already on disk is reused, chapters whose
/// illustrations expired are refreshed, and each chapter reaches
/// [onContentAvailable] before its own disk write (a failed save still leaves
/// the downloaded chapter available to an open reader).
///
/// Up to [_maxPrefetchedChapters] fetches run concurrently. Pinned text
/// downloads can buffer completed responses, but publication, progress and disk
/// writes remain ordered: a later response never overtakes the chapter before
/// it.
///
/// Note: 详情页「下载」直接下全本，批次与面板共用同一实现 — 见
/// .agents/notes/implemented/feature/2026-09-20-offline-whole-book-download.md
class ChapterDownload extends ValueNotifier<ChapterDownloadState> {
  ChapterDownload({
    required this.cache,
    required this.book,
    required this.loader,
    this.onContentAvailable,
  }) : super(const ChapterDownloadState());

  final ChapterCache cache;
  final CachedBook book;
  final Future<String> Function(Chapter chapter) loader;
  final void Function(Chapter chapter, String text, ChapterContent content)?
  onContentAvailable;

  static const _maxPrefetchedChapters = 3;
  // A slow chapter must not idle the other two requests. Bound completed
  // results too, so a stalled first response cannot buffer an entire book.
  static const _downloadWindow = _maxPrefetchedChapters * 4;

  int _job = 0;
  int _batchJob = 0;
  Completer<void>? _pendingRefresh;
  bool _disposed = false;
  bool _batchPin = false;
  int _batchTotal = 0;
  int _batchCompleted = 0;
  int _batchIncompleteImages = 0;
  List<Chapter> _batchMissingText = const [];

  /// Downloads up to [count] chapters starting at [startIndex]. Ignored while a
  /// batch runs, so a double tap cannot interleave two of them.
  ///
  /// [pin] marks the batch as the user's own download: those chapters are
  /// written outside the cache's automatic budget and are never evicted, so a
  /// whole-book batch is not truncated by [ChapterCache.chapterCapacity].
  Future<void> start({
    required int startIndex,
    required int count,
    bool pin = false,
  }) async {
    final chapters = book.chapters
        .skip(startIndex.clamp(0, book.chapters.length))
        .take(count <= 0 ? 0 : count)
        .toList(growable: false);
    await _runBatch(
      chapters,
      pin: pin,
      total: chapters.length,
      initialCompleted: 0,
      initialIncompleteImages: 0,
      preservedMissing: const [],
    );
  }

  /// Retries either one missing empty chapter or all recorded gaps while
  /// preserving the original totals and un-retried gaps (#923).
  Future<void> retryMissingText([Chapter? chapter]) async {
    if (_disposed || value.running || !value.incomplete) return;
    final gaps = value.missingTextChapters;
    final targets = chapter == null
        ? List<Chapter>.of(gaps)
        : gaps.where((c) => c.itemId == chapter.itemId).toList();
    if (targets.isEmpty) return;
    final targetIds = {for (final c in targets) c.itemId};
    final preserved = [
      for (final c in gaps)
        if (!targetIds.contains(c.itemId)) c,
    ];
    await _runBatch(
      targets,
      pin: _batchPin,
      total: _batchTotal,
      initialCompleted: _batchCompleted,
      initialIncompleteImages: _batchIncompleteImages,
      preservedMissing: preserved,
    );
  }

  Future<void> _runBatch(
    List<Chapter> chapters, {
    required bool pin,
    required int total,
    required int initialCompleted,
    required int initialIncompleteImages,
    required List<Chapter> preservedMissing,
  }) async {
    if (_disposed || value.running) return;
    final job = ++_job;
    _batchJob = job;
    _batchPin = pin;
    _batchTotal = total;
    final writes = switch (cache) {
      ChapterCacheStore store => store.automaticWrites,
      _ => ChapterCacheWrites(),
    };
    final epoch = writes.epoch(book.id);
    Future<void> commit(Future<void> Function() write) =>
        writes.commit(() async {
          if (!_alive(job)) return;
          if (epoch != writes.epoch(book.id)) {
            cancel();
            return;
          }
          await write();
          if (_alive(job) && epoch != writes.epoch(book.id)) cancel();
        });
    var completed = initialCompleted;
    var incompleteImages = initialIncompleteImages;
    final missingText = List<Chapter>.of(preservedMissing);
    final missingIds = {for (final c in missingText) c.itemId};
    _batchCompleted = completed;
    _batchIncompleteImages = incompleteImages;
    _batchMissingText = List.unmodifiable(missingText);
    Chapter? activeChapter;
    value = ChapterDownloadState(
      running: true,
      completed: completed,
      total: total,
      incompleteImages: incompleteImages,
      missingTextChapters: _batchMissingText,
    );
    try {
      await commit(() => cache.saveBook(book));
      if (!_alive(job)) return;

      final store = cache;
      // Reader callbacks need per-chapter publication.
      final batchText = pin && onContentAvailable == null;
      final batchStore = batchText && store is ChapterCacheStore ? store : null;
      final window = batchText ? _downloadWindow : _maxPrefetchedChapters;
      final ready = <int, ChapterContent>{};
      final prefetched = <Future<_ChapterPrefetch>>[];
      var nextPrefetch = 0;
      var fetching = 0;
      var pendingErrors = 0;
      void fillWindow() {
        while (pendingErrors == 0 &&
            _alive(job) &&
            nextPrefetch < chapters.length &&
            fetching < _maxPrefetchedChapters &&
            prefetched.length < window) {
          final slot = nextPrefetch++;
          fetching++;
          final request = _prefetch(job, chapters[slot]);
          prefetched.add(
            request.then((result) {
              fetching--;
              final waiter = _pendingRefresh;
              if (waiter != null) {
                // Transfer the released slot to the ordered cache refresh
                // before refilling the speculative window.
                _pendingRefresh = null;
                fetching++;
                if (!waiter.isCompleted) waiter.complete();
              }
              if (batchText && _alive(job)) {
                if (result.error != null &&
                    result.error is! EmptyChapterException) {
                  pendingErrors++;
                }
                if (result.fetched case final fetched?) {
                  ready[slot] = fetched;
                }
                fillWindow();
              }
              return result;
            }),
          );
        }
      }

      fillWindow();
      for (var index = 0; index < chapters.length; index++) {
        if (!_alive(job)) return;
        final chapter = chapters[index];
        activeChapter = chapter;
        final ahead = await prefetched.first;
        if (!_alive(job)) return;
        // Only group consecutive new downloads already available. Never wait
        // for a slower neighbour or skip a cache hit, refresh or failure.
        if (batchStore != null &&
            ahead.error == null &&
            ahead.cached == null &&
            ready.containsKey(index + 1)) {
          final entries = <({Chapter chapter, String text})>[];
          for (var i = index; i < chapters.length; i++) {
            final content = ready[i];
            if (content == null || content.needsImageRefresh()) break;
            entries.add((chapter: chapters[i], text: content.toCacheText()));
          }
          if (entries.length > 1) {
            var saved = false;
            await commit(() async {
              saved = await batchStore.tryWriteNewDownloads(
                bookId: book.id,
                entries: entries,
                isActive: () => _alive(job),
                isEpochCurrent: () => epoch == writes.epoch(book.id),
              );
            });
            if (!_alive(job)) {
              // A listener on store.changes may cancel right after commit
              // but before this future resumes. Never publish into a new job.
              if (saved && !_disposed && _batchJob == job && !value.running) {
                completed += entries.length;
                _batchCompleted = completed;
                value = ChapterDownloadState(
                  completed: completed,
                  total: total,
                  incompleteImages: incompleteImages,
                  missingTextChapters: _batchMissingText,
                  message: value.message,
                );
              }
              return;
            }
            if (saved) {
              prefetched.removeRange(0, entries.length);
              for (var i = 0; i < entries.length; i++) {
                ready.remove(index + i);
              }
              index += entries.length - 1;
              completed += entries.length;
              _batchCompleted = completed;
              value = ChapterDownloadState(
                running: true,
                completed: completed,
                total: total,
                incompleteImages: incompleteImages,
                missingTextChapters: _batchMissingText,
              );
              fillWindow();
              continue;
            }
          }
        }
        prefetched.removeAt(0);
        ready.remove(index);
        if (batchText &&
            ahead.error != null &&
            ahead.error is! EmptyChapterException) {
          pendingErrors--;
        }

        // Earlier writes may have evicted the cache observed by the prefetch.
        // Re-read at the ordered commit point before publishing anything.
        final cached = await cache.read(
          bookId: book.id,
          chapterId: chapter.itemId,
        );
        if (!_alive(job)) return;
        final prefetchedCache = ahead.cached;
        var previous = prefetchedCache != null && cached == prefetchedCache.text
            ? prefetchedCache.content
            : _readCachedChapter(cached, chapter.title);

        final error = ahead.error;
        if (error != null &&
            (previous == null || previous.needsImageRefresh())) {
          if (error is EmptyChapterException) {
            if (missingIds.add(chapter.itemId)) missingText.add(chapter);
            _batchMissingText = List.unmodifiable(missingText);
            value = ChapterDownloadState(
              running: true,
              completed: completed,
              total: total,
              incompleteImages: incompleteImages,
              missingTextChapters: _batchMissingText,
            );
            if (_alive(job)) fillWindow();
            continue;
          }
          throw error;
        }

        final ChapterContent content;
        final bool shouldWrite;
        if (ahead.fetched case final fetched?) {
          content = fetched.preferCompleteCache(previous);
          shouldWrite = !identical(content, previous);
        } else if (previous == null || previous.needsImageRefresh()) {
          // A prefetched cache hit no longer covers this chapter. Fetch again
          // instead of restoring the stale snapshot that was evicted.
          if (fetching >= _maxPrefetchedChapters) {
            final slot = _pendingRefresh = Completer<void>();
            await slot.future;
            if (!_alive(job)) return;
          } else {
            fetching++;
          }
          final ChapterContent fetched;
          try {
            fetched = await _fetch(chapter);
          } on EmptyChapterException {
            if (!_alive(job)) return;
            if (missingIds.add(chapter.itemId)) missingText.add(chapter);
            _batchMissingText = List.unmodifiable(missingText);
            value = ChapterDownloadState(
              running: true,
              completed: completed,
              total: total,
              incompleteImages: incompleteImages,
              missingTextChapters: _batchMissingText,
            );
            if (_alive(job)) fillWindow();
            continue;
          } finally {
            fetching--;
          }
          if (!_alive(job)) return;
          // A reader refresh may have completed while this fallback fetched.
          final latest = await cache.read(
            bookId: book.id,
            chapterId: chapter.itemId,
          );
          if (!_alive(job)) return;
          previous = _readCachedChapter(latest, chapter.title);
          content = fetched.preferCompleteCache(previous);
          shouldWrite = !identical(content, previous);
        } else {
          content = previous;
          shouldWrite = false;
        }
        if (onContentAvailable != null || shouldWrite || pin) {
          final cachedText = content.toCacheText();
          // Publish before queuing the disk write so older reader requests can
          // no longer queue a stale write behind it.
          onContentAvailable?.call(chapter, cachedText, content);
          if (!_alive(job)) return;
          if (shouldWrite || pin) {
            await commit(
              () => cache.write(
                bookId: book.id,
                chapterId: chapter.itemId,
                title: chapter.title,
                text: cachedText,
                pinned: pin,
              ),
            );
          }
        }
        if (!_alive(job)) return;
        completed++;
        if (content.needsImageRefresh()) incompleteImages++;
        _batchCompleted = completed;
        _batchIncompleteImages = incompleteImages;
        value = ChapterDownloadState(
          running: true,
          completed: completed,
          total: total,
          incompleteImages: incompleteImages,
          missingTextChapters: _batchMissingText,
        );
        if (_alive(job)) fillWindow();
      }
      if (!_alive(job)) return;
      _batchMissingText = List.unmodifiable(missingText);
      value = ChapterDownloadState(
        completed: completed,
        total: total,
        incompleteImages: incompleteImages,
        missingTextChapters: _batchMissingText,
        message: missingText.isNotEmpty
            ? '已保存 $completed/$total 章，其中 ${missingText.length} 章正文为空，可稍后补下载'
            : incompleteImages == 0
            ? '缓存完成，可从书架的离线缓存入口继续阅读'
            : '已保存 $completed/$total 章，其中 $incompleteImages 章插图未更新，联网后可重试',
      );
    } catch (error, stack) {
      if (!_alive(job)) return;
      // Fence already-started prefetches before reporting the ordered failure.
      // Their futures capture errors, so results no longer consumed are inert.
      ++_job;
      final reason = _downloadFailureReason(error);
      AppLog.e(
        'chapter-download',
        '整书缓存中断 book=${book.id} '
            'chapter=${activeChapter?.itemId ?? '-'} '
            'completed=$completed/$total '
            'type=${error.runtimeType} reason=${_oneLineFailure(error.toString())}',
        stack: stack,
      );
      value = ChapterDownloadState(
        completed: completed,
        total: total,
        incompleteImages: incompleteImages,
        missingTextChapters: _batchMissingText,
        failed: true,
        message: '缓存未完成，已保存 $completed/$total 章。原因：$reason',
      );
    }
  }

  /// Stops the running batch. Chapters already written stay on disk.
  void cancel() {
    ++_job;
    _wakePendingRefresh();
    final state = value;
    value = ChapterDownloadState(
      completed: state.completed,
      total: state.total,
      incompleteImages: state.incompleteImages,
      missingTextChapters: state.missingTextChapters,
      message: '已停止缓存，已保存的章节会保留',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    ++_job;
    _wakePendingRefresh();
    super.dispose();
  }

  void _wakePendingRefresh() {
    final waiter = _pendingRefresh;
    _pendingRefresh = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  Future<_ChapterPrefetch> _prefetch(int job, Chapter chapter) async {
    try {
      if (!_alive(job)) return (fetched: null, cached: null, error: null);
      final cached = await cache.read(
        bookId: book.id,
        chapterId: chapter.itemId,
      );
      if (!_alive(job)) return (fetched: null, cached: null, error: null);
      final content = _readCachedChapter(cached, chapter.title);
      final snapshot = cached == null || content == null
          ? null
          : (text: cached, content: content);
      if (content != null && !content.needsImageRefresh()) {
        return (fetched: null, cached: snapshot, error: null);
      }
      final fetched = await _fetch(chapter);
      if (!_alive(job)) return (fetched: null, cached: null, error: null);
      return (fetched: fetched, cached: snapshot, error: null);
    } catch (error) {
      return (fetched: null, cached: null, error: _alive(job) ? error : null);
    }
  }

  Future<ChapterContent> _fetch(Chapter chapter) async {
    final text = await loader(chapter).timeout(const Duration(seconds: 30));
    final fetched = ChapterContent.isStructuredCache(text)
        ? ChapterContent.fromCacheText(text)
        : ChapterContent.fromPlainText(text, illustrationsChecked: false);
    if (fetched.withoutLeadingTitle(chapter.title).isEmpty) {
      throw const EmptyChapterException('章节正文为空');
    }
    return fetched;
  }

  bool _alive(int job) => !_disposed && job == _job;
}

/// The whole-book batch a detail page started.
///
/// The batch outlives the page that asked for it: leaving the detail page must
/// not silently kill a download the user started with one tap. A page that
/// comes back attaches to the same batch instead of starting a second one, so
/// at most one whole-book batch is ever in flight. A finished batch is kept
/// until a page reports it or the next batch replaces it, which is what lets a
/// page that was rebuilt mid-download still show the result.
class WholeBookDownload {
  WholeBookDownload._();

  static ChapterDownload? _active;

  /// The batch in flight, or the one that finished most recently.
  static ChapterDownload? get active => _active;

  static ChapterDownload start({
    required ChapterCache cache,
    required CachedBook book,
    required Future<String> Function(Chapter chapter) loader,
    required int startIndex,
    required int count,
  }) {
    // Only one whole-book batch at a time. The previous one is cancelled, not
    // disposed: a page still listening to it (the stack keeps the book the user
    // just left) has to be told the batch ended, or it would sit on a progress
    // readout that no longer moves. Cancelling reports it through the usual
    // terminal state, and the chapters it already wrote stay on disk.
    _active?.cancel();
    final download = ChapterDownload(cache: cache, book: book, loader: loader);
    _active = download;
    // The batch is fire-and-forget: its page (or the next one) reads progress
    // from the notifier instead of awaiting the future.
    // Pinned: a whole-book download is the user's own copy of the book, so the
    // cache's LRU budget must not truncate it or evict it later.
    unawaited(download.start(startIndex: startIndex, count: count, pin: true));
    return download;
  }

  /// Drops [download] once it is finished so its catalogue can be collected.
  /// A running batch is kept — the user may still come back to it.
  ///
  /// The finished batch is released, never disposed: pages call this from the
  /// notifier's own listener, and disposing a notifier while it is dispatching
  /// is an error. Nothing is left listening to a finished batch anyway.
  static void release(ChapterDownload download) {
    if (identical(_active, download) && !download.value.running) {
      _active = null;
    }
  }
}

ChapterContent? _readCachedChapter(String? text, String title) {
  if (text == null) return null;
  try {
    final content = ChapterContent.fromCacheText(text);
    return content.withoutLeadingTitle(title).isEmpty ? null : content;
  } on FormatException {
    return null;
  }
}
