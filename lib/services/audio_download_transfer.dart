import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../src/rust/storage_audio_dto.dart';
import 'download_resume_store.dart';
import 'rust_error.dart';

const audioDownloadConnectTimeout = Duration(seconds: 10);
const audioDownloadReadTimeout = Duration(seconds: 20);

String audioDownloadFailureReason(Exception error) =>
    error is TimeoutException ? '下载超时' : error.toString();

bool isRetryableAudioDownloadFailure(String reason) {
  if (reason == '无效的章节或音色' ||
      reason == '取流结果与章节不匹配' ||
      reason == '该章没有可下载的音频地址' ||
      reason == '无效的剧集 ID' ||
      reason == '该集没有可下载的播放地址') {
    return false;
  }
  final match = RegExp(r'HTTP (\d{3})').firstMatch(reason);
  if (match == null) return true;
  final status = int.parse(match.group(1)!);
  return status == HttpStatus.requestTimeout ||
      status == HttpStatus.tooManyRequests ||
      status >= 500;
}

/// Promotes a completed part file and runs the caller's registration step.
///
/// Production ownership paths pass [deletePartOnConflict] false: a racing
/// final file must be reported without deleting the resumable part. The
/// default keeps the historical helper contract for callers that treat an
/// existing final as authoritative.
Future<bool> commitAudioDownload({
  required File partFile,
  required String finalPath,
  required bool Function() isAborted,
  required Future<void> Function() save,
  bool deletePartOnConflict = true,
}) async {
  if (isAborted()) return false;
  try {
    await partFile.rename(finalPath);
  } on FileSystemException {
    if (!deletePartOnConflict) rethrow;
    await partFile.delete();
  }
  if (isAborted()) return false;
  await save();
  return true;
}

enum DownloadRunStage { transferring, committing, cleaning }

class DownloadCancelled implements Exception {}

// Cancellation belongs to this run; resume must never clear it.
class DownloadRun {
  DownloadRun(this.key, this.generation);

  final DownloadKey key;
  final int generation;
  final Completer<void> _terminal = Completer<void>();
  Future<void> get terminal => _terminal.future;
  bool get settled => _terminal.isCompleted;
  DownloadRunStage stage = DownloadRunStage.transferring;
  String? _cancelled;
  bool discardRequested = false;
  Object? cleanupError;
  DownloadFiles? files;
  DownloadResumeEntry? entry;
  bool ownsFinal = false;
  String? nativeRequestId;

  bool pause() {
    if (stage == DownloadRunStage.committing) return false;
    _cancelled ??= 'paused';
    closeClient();
    return true;
  }

  void discard() {
    discardRequested = true;
    if (stage == DownloadRunStage.transferring) {
      _cancelled ??= 'discarded';
      closeClient();
    }
  }

  void check() {
    if (_cancelled != null) throw DownloadCancelled();
  }

  void closeClient() {
    final nativeId = nativeRequestId;
    if (nativeId != null) {
      unawaited(rust.cancel(requestId: nativeId).catchError((_) => false));
    }
  }

  void settle() => _terminal.complete();
}

class DownloadSource {
  const DownloadSource({
    required this.uri,
    required this.containerId,
    required this.keyHex,
    this.rendition = '',
    this.height = 0,
    this.qualityHeight = 0,
  });

  final Uri uri;
  final String containerId;
  final String keyHex;
  final String rendition;

  /// Raw decoded height retained as part of the exact stream identity.
  final int height;

  /// Decoded short edge kept as part of the stream identity.
  final int qualityHeight;

  DownloadIdentity identity(int total, Uri effective, String? tag) =>
      DownloadIdentity(
        containerId: containerId,
        keyHex: keyHex,
        rendition: rendition,
        height: height,
        qualityHeight: qualityHeight,
        total: total,
        requestedDigest: DownloadIdentity.uriDigest(uri),
        effectiveDigest: DownloadIdentity.uriDigest(effective),
        strongETag: tag,
      );
}

class DownloadTransferFailure implements Exception {
  const DownloadTransferFailure(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

typedef AudioTransferFn =
    Future<int> Function({
      required DownloadRun run,
      required DownloadResumeStore journal,
      required DownloadSource source,
      required DownloadRecord record,
      required Duration connectTimeout,
      required Duration readTimeout,
      required void Function(int received, int? total) progress,
    });

Future<int> transferDownload({
  required DownloadRun run,
  required DownloadResumeStore journal,
  required DownloadSource source,
  required DownloadRecord record,
  required Duration connectTimeout,
  required Duration readTimeout,
  required void Function(int received, int? total) progress,
}) async {
  run.check();
  if (source.containerId.isEmpty ||
      source.height < 0 ||
      source.qualityHeight < 0 ||
      source.keyHex.length > 128 ||
      DownloadRecord.fromMap(record.toMap()) == null) {
    throw const DownloadTransferFailure('下载来源或记录无效');
  }
  if (!RustLib.instance.initialized) {
    throw StateError('RustLib must be initialized before audio transfer.');
  }
  final files = run.files!;
  final oldLength = await files.length(files.part) ?? 0;
  run.check();
  final old = run.entry?.identity;
  final verified =
      old != null &&
      old.containerId == source.containerId &&
      old.keyHex == source.keyHex &&
      old.rendition == source.rendition &&
      old.height == source.height &&
      old.qualityHeight == source.qualityHeight &&
      oldLength <= old.total;
  return _transferDownloadNative(
    run: run,
    journal: journal,
    source: source,
    record: record,
    old: verified ? old : null,
    connectTimeout: connectTimeout,
    readTimeout: readTimeout,
    progress: progress,
  );
}

String _unwrapRustTransferError(Object error) => unwrapRustError(error);

Future<int> _transferDownloadNative({
  required DownloadRun run,
  required DownloadResumeStore journal,
  required DownloadSource source,
  required DownloadRecord record,
  required DownloadIdentity? old,
  required Duration connectTimeout,
  required Duration readTimeout,
  required void Function(int received, int? total) progress,
}) async {
  final files = run.files!;
  final requestId =
      'audio-${run.key.itemId}-${run.key.toneId}-${run.generation}-${DateTime.now().microsecondsSinceEpoch}';
  run.nativeRequestId = requestId;
  AudioTransferResultDto? finalResult;
  try {
    final stream = rust.audioTransferDownloadNative(
      requestId: requestId,
      params: AudioTransferParamsDto(
        itemId: run.key.itemId,
        toneId: run.key.toneId,
        url: source.uri.toString(),
        containerId: source.containerId,
        keyHex: source.keyHex,
        rendition: source.rendition,
        height: source.height,
        qualityHeight: source.qualityHeight,
        offlineDir: files.part.parent.path,
        storedIdentityJson: old == null ? null : jsonEncode(old.toMap()),
        connectTimeoutMs: BigInt.from(connectTimeout.inMilliseconds),
        readTimeoutMs: BigInt.from(readTimeout.inMilliseconds),
        promote: false,
      ),
    );
    await for (final event in stream) {
      run.check();
      progress(event.received.toInt(), event.total?.toInt());
      if (event.result != null) {
        finalResult = event.result;
      }
    }
    run.check();
    final done = finalResult;
    if (done == null) {
      throw const DownloadTransferFailure('下载未返回完整结果');
    }
    final total = done.bytes.toInt();
    final identity = DownloadIdentity(
      containerId: source.containerId,
      keyHex: source.keyHex,
      rendition: source.rendition,
      height: source.height,
      qualityHeight: source.qualityHeight,
      total: total,
      requestedDigest: done.requestedDigest,
      effectiveDigest: done.effectiveDigest,
      strongETag: done.strongEtag,
    );
    final nextEntry = DownloadResumeEntry(
      run.key,
      DownloadResumeStage.receiving,
      identity: identity,
      record: record,
    );
    await journal.write(nextEntry);
    run.entry = nextEntry;
    run.check();
    return total;
  } on DownloadCancelled {
    rethrow;
  } catch (error) {
    run.check();
    final message = _unwrapRustTransferError(error);
    if (message == 'cancelled' || message.contains('cancelled')) {
      throw DownloadCancelled();
    }
    if (message == 'stale-url' || message.contains('stale-url')) {
      throw const DownloadTransferFailure('stale-url');
    }
    if (message == '下载超时' || message.contains('下载超时')) {
      throw TimeoutException('read');
    }
    throw DownloadTransferFailure(message);
  } finally {
    if (run.nativeRequestId == requestId) {
      run.nativeRequestId = null;
    }
  }
}
