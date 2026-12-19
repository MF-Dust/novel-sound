import 'dart:convert';
import 'dart:typed_data';

import '../services/rust_error.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import 'library_backup.dart';

/// Only the confirmed read-history fields are carried into local storage.
/// Parsing and validation execute in Rust (`fqapi-sync::import`).
class FanqieHistoryPage {
  final List<Map<String, dynamic>> records;
  final bool hasMore;
  final int nextOffset;
  final int oldestTimestamp;
  final int sourceCount;
  final int skipped;

  const FanqieHistoryPage(
    this.records,
    this.hasMore,
    this.nextOffset,
    this.oldestTimestamp,
    this.sourceCount, {
    this.skipped = 0,
  });

  static Future<FanqieHistoryPage> parseAsync(
    Map<String, dynamic> envelope,
  ) async {
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法解析番茄历史');
    }
    try {
      final dto = await rust.fanqieParseHistoryPageNative(
        envelopeJson: jsonEncode(envelope),
      );
      final rawList = jsonDecode(dto.recordsJson) as List<dynamic>;
      return FanqieHistoryPage(
        [for (final row in rawList) Map<String, dynamic>.from(row as Map)],
        dto.hasMore,
        dto.nextOffset.toInt(),
        dto.oldestTimestamp.toInt(),
        dto.sourceCount,
        skipped: dto.skipped,
      );
    } catch (error) {
      throw FormatException(unwrapRustError(error));
    }
  }
}

class FanqieHistoryPreview {
  final LibraryBackup validated;
  final int sourceCount;
  final int duplicateCount;
  final int skipped;

  const FanqieHistoryPreview._(
    this.validated,
    this.sourceCount,
    this.duplicateCount, {
    this.skipped = 0,
  });

  factory FanqieHistoryPreview.fromRecords(
    List<Map<String, dynamic>> records,
    int sourceCount, {
    int skipped = 0,
  }) {
    final unique = <String, Map<String, dynamic>>{};
    for (final record in records) {
      final id = record['id'] as String;
      final previous = unique[id];
      if (previous == null ||
          (record['time'] as int) > (previous['time'] as int)) {
        unique[id] = record;
      }
    }
    return FanqieHistoryPreview._(
      LibraryBackup.capture(
        shelf: [],
        history: unique.values.toList(),
      ),
      sourceCount,
      records.length - unique.length,
      skipped: skipped,
    );
  }

  static Future<FanqieHistoryPreview> fromBytesAsync(Uint8List bytes) async {
    if (!RustLib.instance.initialized) {
      throw StateError('Rust 核心尚未初始化，无法解析历史文件');
    }
    try {
      final dto = await rust.fanqieParseHistoryPreviewNative(bytes: bytes);
      final rawList = jsonDecode(dto.recordsJson) as List<dynamic>;
      final records = [
        for (final row in rawList) Map<String, dynamic>.from(row as Map),
      ];
      return FanqieHistoryPreview._(
        LibraryBackup.capture(shelf: [], history: records),
        dto.sourceCount,
        dto.duplicateCount,
        skipped: dto.skipped,
      );
    } catch (error) {
      throw FormatException(unwrapRustError(error));
    }
  }
}
