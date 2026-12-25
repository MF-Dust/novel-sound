import '../../src/rust/api.dart' as rust;
import '../../src/rust/frb_generated.dart';
import 'log_models.dart';

/// Shared text contract for capture, restored history, Rust polling and export.
class LogCodec {
  LogCodec._();

  /// Redacts secrets from one log line via Rust (`fqapi-reader::log_redact`).
  /// Before the Rust runtime initializes, returns [input] unchanged to avoid
  /// throwing inside early logging.
  static String sanitizeText(String input) {
    if (RustLib.instance.initialized) {
      return rust.sanitizeLogTextSync(input: input);
    }
    return input;
  }

  /// Parses persisted `[level] ISO tag: message` text in Rust
  /// (`fqapi-reader::log_parse`), off the UI isolate. Entries come back redacted;
  /// [maxEntries] keeps only the newest ones.
  static Future<List<LogEntry>> parseText(
    String text, {
    bool unzonedTimestampsAreUtc = false,
    int? maxEntries,
  }) async => [
    for (final record in await rust.parseLogTextNative(
      text: text,
      maxEntries: maxEntries,
    ))
      LogEntry(
        time: _parseTimestamp(
          record.timestamp,
          unzonedTimestampsAreUtc: unzonedTimestampsAreUtc,
        ),
        level: _levelFromToken(record.level),
        tag: record.tag,
        message: record.message,
      ),
  ];

  static DateTime _parseTimestamp(
    String stamp, {
    required bool unzonedTimestampsAreUtc,
  }) {
    final parsed = DateTime.tryParse(stamp);
    if (parsed == null) return DateTime.now();
    if (!unzonedTimestampsAreUtc || parsed.isUtc) return parsed;
    // Preserve wall-clock components, not the host's interpretation of them.
    // Legacy Rust core_log writes UTC without Z; application logs stay local.
    return DateTime.utc(
      parsed.year,
      parsed.month,
      parsed.day,
      parsed.hour,
      parsed.minute,
      parsed.second,
      parsed.millisecond,
      parsed.microsecond,
    );
  }

  static LogLevel _levelFromToken(String token) => switch (token) {
    'E' => LogLevel.error,
    'W' => LogLevel.warn,
    'I' => LogLevel.info,
    _ => LogLevel.debug,
  };
}

/// Formats the complete snapshot, or its latest [maxLines] entries.
/// Redaction is repeated at this output boundary for caller-created entries.
Future<String> formatLogLines(List<LogEntry> entries, {int? maxLines}) async {
  if (maxLines != null && maxLines < 0) {
    throw ArgumentError.value(maxLines, 'maxLines', 'must not be negative');
  }
  final omitted = maxLines != null && entries.length > maxLines
      ? entries.length - maxLines
      : 0;
  final lines = [for (final entry in entries.skip(omitted)) entry.format()];
  final text = RustLib.instance.initialized
      ? await rust.joinRedactedLogsNative(entries: lines)
      : lines.join('\n');
  return omitted == 0 ? text : '... 省略 $omitted 条 ...\n$text';
}
