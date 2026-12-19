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

  /// 解析落盘行：形态是 `[级别] ISO 标签: 消息`。消息可以多行，匹配不上的行
  /// 按「上一条的续行」处理，多行异常栈回读后仍是同一条。
  static List<LogEntry> parseLines(
    List<String> lines, {
    bool unzonedTimestampsAreUtc = false,
  }) {
    final result = <LogEntry>[];
    LogLevel? level;
    DateTime? time;
    String? tag;
    final message = StringBuffer();

    void flushEntry() {
      final l = level;
      final t = time;
      final g = tag;
      if (l == null || t == null || g == null) return;
      result.add(
        LogEntry(
          time: t,
          level: l,
          tag: sanitizeText(g),
          message: sanitizeText(message.toString()),
        ),
      );
    }

    for (final line in lines) {
      final match = _entryPattern.firstMatch(line);
      if (match == null) {
        // 续行接到上一条；文件开头的无主续行直接忽略。
        if (level != null) {
          if (message.isNotEmpty) message.write('\n');
          message.write(line);
        }
        continue;
      }
      flushEntry();
      level = _levelFromToken(match.group(1)!);
      time = _parseTimestamp(
        match.group(2)!,
        unzonedTimestampsAreUtc: unzonedTimestampsAreUtc,
      );
      tag = match.group(3)!;
      message
        ..clear()
        ..write(match.group(4)!);
    }
    flushEntry();
    return result;
  }

  static final RegExp _entryPattern = RegExp(
    r'^\[([DIWE])\] (\S+) ([^:]*): (.*)$',
  );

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

  /// A file's final newline is not a continuation of its last entry.
  static List<LogEntry> parseText(
    String text, {
    bool unzonedTimestampsAreUtc = false,
  }) {
    final lines = text.split(RegExp(r'\r\n|\n|\r'));
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    return parseLines(lines, unzonedTimestampsAreUtc: unzonedTimestampsAreUtc);
  }
}

/// Formats the complete snapshot, or its latest [maxLines] entries.
/// Redaction is repeated at this output boundary for caller-created entries.
String formatLogLines(List<LogEntry> entries, {int? maxLines}) {
  if (maxLines != null && maxLines < 0) {
    throw ArgumentError.value(maxLines, 'maxLines', 'must not be negative');
  }
  final omitted = maxLines != null && entries.length > maxLines
      ? entries.length - maxLines
      : 0;
  final lines = entries
      .skip(omitted)
      .map((entry) => LogCodec.sanitizeText(entry.format()));
  final text = lines.join('\n');
  return omitted == 0 ? text : '... 省略 $omitted 条 ...\n$text';
}
