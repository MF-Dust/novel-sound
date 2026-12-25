import 'dart:convert';
import 'dart:typed_data';

import '../services/rust_error.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import 'library_backup.dart';

class FanqieHistoryPreview {
  final LibraryBackup validated;
  final int sourceCount;
  final int duplicateCount;

  const FanqieHistoryPreview._(
    this.validated,
    this.sourceCount,
    this.duplicateCount,
  );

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
      );
    } catch (error) {
      throw FormatException(unwrapRustError(error));
    }
  }
}
