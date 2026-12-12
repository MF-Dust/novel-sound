part of 'audio_downloader.dart';

extension _AudioDownloadTransfer on AudioDownloader {
  void _check(String key, _AudioRun run) {
    run.check();
    if (!identical(_runs[key], run) ||
        !identical(_tasks[key], run.task) ||
        run.task!.generation != run.generation) {
      throw DownloadCancelled();
    }
  }

  Future<void> _run(String key, _AudioRun run) async {
    final task = run.task!;
    var recoveryCleanupFailed = false;
    try {
      final directory = await _store.directory();
      _check(key, run);
      run.files = await DownloadFiles.inDirectory(directory, run.key);
      _check(key, run);
      run.entry = await _journal.read(run.key);
      _check(key, run);
      if (run.entry?.stage == DownloadResumeStage.discarding) {
        try {
          await _cleanup(run);
        } catch (error) {
          recoveryCleanupFailed = true;
          run.cleanupError = error;
          rethrow;
        }
        run.stage = DownloadRunStage.transferring;
        _check(key, run);
        await _store.ensureBook(task.catalogue);
        _check(key, run);
      }
      if (!await _recover(key, run)) {
        var attempt = 0;
        var refreshed = false;
        while (true) {
          _check(key, run);
          try {
            final source = await _resolve(
              task.snapshot.bookId,
              run.key.itemId,
              run.key.toneId,
            );
            _check(key, run);
            if (source.itemId != run.key.itemId ||
                source.toneId != run.key.toneId) {
              throw const DownloadTransferFailure('取流结果与章节不匹配');
            }
            final uri = Uri.tryParse(source.url);
            if (uri == null ||
                (uri.scheme != 'https' && uri.scheme != 'http') ||
                uri.host.isEmpty) {
              throw const DownloadTransferFailure('该章没有可下载的音频地址');
            }
            await transferDownload(
              run: run,
              journal: _journal,
              source: DownloadSource(
                uri: uri,
                containerId: task.snapshot.bookId,
                keyHex: source.keyHex,
              ),
              record: _record(run, durationMs: source.duration?.inMilliseconds),
              clientFactory: _clientFactory,
              connectTimeout: connectTimeout,
              readTimeout: readTimeout,
              progress: (received, total) {
                if (identical(_tasks[key], task) &&
                    task.generation == run.generation) {
                  _recordTaskProgress(key, task, received, total);
                }
              },
            );
            _check(key, run);
            await _commit(key, run);
            break;
          } on DownloadCancelled {
            rethrow;
          } catch (error) {
            if (run.stage == DownloadRunStage.committing ||
                run.cleanupError != null) {
              rethrow;
            }
            _check(key, run);
            final reason = error is Exception
                ? audioDownloadFailureReason(error)
                : '$error';
            if (reason == 'stale-url' && !refreshed) {
              refreshed = true;
              continue;
            }
            if (++attempt >= AudioDownloader._maxAttempts ||
                !isRetryableAudioDownloadFailure(reason)) {
              throw DownloadTransferFailure(reason);
            }
            await Future<void>.delayed(Duration(milliseconds: 900 * attempt));
            _check(key, run);
          }
        }
      }
      if (run.stage == DownloadRunStage.transferring) _check(key, run);
      if (!run.discardRequested &&
          identical(_tasks[key], task) &&
          task.generation == run.generation) {
        task.snapshot = task.snapshot.copyWith(
          status: AudioDownloadStatus.completed,
          received: run.completedBytes,
          total: run.completedBytes,
          clearError: true,
        );
        task.publishTask();
      }
    } on DownloadCancelled {
      // The next intent owns the UI; this run still owns its IO and cleanup.
    } catch (error) {
      if (identical(_tasks[key], task) && task.generation == run.generation) {
        task.snapshot = task.snapshot.copyWith(
          status: AudioDownloadStatus.failed,
          error: '$error',
        );
        task.publishTask();
      }
      debugPrint('[audio-download] ${task.snapshot.title}: $error');
    } finally {
      try {
        await run.closeIO();
        if (!recoveryCleanupFailed) run.cleanupError = null;
        if (run.discardRequested) {
          await _cleanup(run);
          run.cleanupError = null;
        }
      } catch (error) {
        run.cleanupError = error;
        _markCleanupBlocked(key, error);
      }
      _finish(key, run);
    }
  }

  void _finish(String key, _AudioRun run) {
    if (identical(_active[key], run)) _active.remove(key);
    if (run.cleanupError == null && identical(_runs[key], run)) {
      _runs.remove(key);
      _enqueueReady(key);
    }
    if (run.cleanupError != null) _markCleanupBlocked(key, run.cleanupError!);
    run.settle();
    _publishStructural();
    if (_tasks[key]?.snapshot.status == AudioDownloadStatus.completed &&
        !_runs.containsKey(key)) {
      unawaited(_forgetRemovedDownloads(onlyKey: key));
    }
    unawaited(_pump());
  }

  DownloadRecord _record(_AudioRun run, {int? durationMs}) => DownloadRecord(
    title: run.task!.snapshot.title,
    index: run.task!.snapshot.index,
    cachedAt: DateTime.now().millisecondsSinceEpoch,
    durationMs: durationMs,
  );

  Future<bool> _recover(String key, _AudioRun run) async {
    final files = run.files!;
    final entry = run.entry;
    final cached = await _store.chapter(run.key.itemId, toneId: run.key.toneId);
    _check(key, run);
    final partLength = await files.length(files.part);
    _check(key, run);
    final finalLength = await files.length(files.finalFile);
    _check(key, run);
    if (entry == null) {
      if (cached != null) {
        if (cached.filePath != files.finalFile.path ||
            finalLength != cached.bytes ||
            cached.bytes <= 0 ||
            partLength != null) {
          throw const DownloadTransferFailure('已下载记录与文件冲突');
        }
        run.completedBytes = cached.bytes;
        run.stage = DownloadRunStage.committing;
        await _journal.remove(run.key);
        return true;
      }
      if (finalLength != null) {
        throw const DownloadTransferFailure('未登记的终稿文件冲突');
      }
      return false;
    }
    final identity = entry.identity!;
    if (identity.containerId != run.task!.snapshot.bookId) {
      throw const DownloadTransferFailure('断点记录与目录不匹配');
    }
    final full = entry.stage != DownloadResumeStage.receiving;
    if (!full) {
      if (cached != null || finalLength != null) {
        throw const DownloadTransferFailure('断点记录与已下载文件冲突');
      }
      return false;
    }
    if ((partLength == null) == (finalLength == null) ||
        (partLength ?? finalLength) != identity.total ||
        (cached != null && !entry.matchesAudio(cached, files.finalFile.path))) {
      throw const DownloadTransferFailure('断点恢复文件或记录冲突');
    }
    run.ownsFinal = finalLength != null;
    if (cached != null && finalLength != null) {
      _check(key, run);
      run.stage = DownloadRunStage.committing;
      run.completedBytes = identity.total;

      await _journal.remove(run.key);
      return true;
    }
    if (cached != null) throw const DownloadTransferFailure('已登记记录缺少终稿');
    await _commit(key, run);
    return true;
  }

  Future<void> _commit(String key, _AudioRun run) async {
    _check(key, run);
    // Linearization: pause after this point cannot hide a submitted commit.
    run.stage = DownloadRunStage.committing;
    final files = run.files!;
    final oldRecord = run.entry!.record;
    final ready = run.entry!.at(
      DownloadResumeStage.ready,
      record: oldRecord ?? _record(run),
    );
    await _journal.write(ready);
    run.entry = ready;
    if (!run.ownsFinal) {
      final total = ready.identity!.total;
      if (await files.length(files.finalFile) != null) {
        throw const DownloadTransferFailure('提交终稿文件冲突');
      }
      if (await files.length(files.part) != total) {
        throw const DownloadTransferFailure('提交半成品文件长度冲突');
      }
      await commitAudioDownload(
        partFile: files.part,
        finalPath: files.finalFile.path,
        isAborted: () => false,
        save: () async {},
        deletePartOnConflict: false,
      );
      run.ownsFinal = true;
    }
    if (await files.length(files.finalFile) != ready.identity!.total) {
      throw const DownloadTransferFailure('提交终稿文件长度冲突');
    }
    final promoted = ready.at(DownloadResumeStage.promoted);
    await _journal.write(promoted);
    run.entry = promoted;
    final existing = await _store.chapter(
      run.key.itemId,
      toneId: run.key.toneId,
    );
    if (existing != null &&
        !promoted.matchesAudio(existing, files.finalFile.path)) {
      throw const DownloadTransferFailure('提交遇到其他下载记录，已保留');
    }
    await _store.saveChapter(promoted.audioChapter(files.finalFile.path));

    run.completedBytes = promoted.identity!.total;
    if (!run.discardRequested) await _journal.remove(run.key);
  }

  Future<void> _cleanup(_AudioRun run) async {
    run.stage = DownloadRunStage.cleaning;
    run.entry ??= await _journal.read(run.key);
    var entry =
        run.entry ??
        DownloadResumeEntry(run.key, DownloadResumeStage.discarding);
    var marker = entry.at(
      DownloadResumeStage.discarding,
      finalOwned:
          run.ownsFinal ||
          entry.finalOwned ||
          entry.stage == DownloadResumeStage.ready,
    );
    // Record deletion intent before path probes too: even a permission/IO
    // failure must leave recovery in discarding, not resume the old transfer.
    await _journal.write(marker);
    run.entry = marker;
    run.files ??= await DownloadFiles.inDirectory(
      await _store.directory(),
      run.key,
    );
    final files = run.files!;
    final cached = await _store.chapter(run.key.itemId, toneId: run.key.toneId);
    final partLength = await files.length(files.part);
    final finalLength = await files.length(files.finalFile);
    final finalOwned = marker.finalOwned;
    if (marker.record != null &&
        cached != null &&
        !marker.matchesAudio(cached, files.finalFile.path)) {
      throw const DownloadTransferFailure('放弃清理遇到其他下载记录，已保留');
    }
    if ((finalOwned &&
            finalLength != null &&
            finalLength != marker.identity?.total) ||
        (partLength != null &&
            finalLength != null &&
            marker.identity != null)) {
      throw const DownloadTransferFailure('放弃清理遇到冲突文件，已保留');
    }
    if (!finalOwned && finalLength != null && marker.identity != null) {
      throw const DownloadTransferFailure('放弃清理遇到不属于本轮的终稿，已保留');
    }
    if (marker.record != null || cached == null) {
      await _store.removeChapter(run.key.itemId, toneId: run.key.toneId);
      final remaining = await _store.chapter(
        run.key.itemId,
        toneId: run.key.toneId,
      );
      if (remaining != null) throw const DownloadTransferFailure('下载记录未清除');
    }
    if (finalOwned) await files.delete(files.finalFile);
    await files.delete(files.part);
    await _journal.remove(run.key);
    run.entry = null;
    run.ownsFinal = false;
  }
}
