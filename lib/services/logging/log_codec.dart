import 'log_models.dart';

/// Shared text contract for capture, restored history, Rust polling and export.
class LogCodec {
  LogCodec._();

  /// Redacts secrets from one log line before it is buffered or written.
  ///
  /// Capture-layer filter: every path into the application logger — errors,
  /// the debugPrint passthrough, business logs — funnels through [sanitizeText],
  /// so a stray URL or token in an exception or a debug print cannot land
  /// in the buffer, the log file, or an export. Deliberately narrow so
  /// the log viewer stays useful: only the per-launch loopback capability
  /// path, bearer/authorization/cookie credentials, and values of
  /// known-secret keys are replaced; routes, ids, timings and ordinary
  /// text pass through untouched.
  ///
  /// A `Cookie:` header value is redacted to end of line: the whole header
  /// is credential material (`a=b; c=d`), and splitting it would leak the
  /// tail. Standalone long hex/base64 blobs are *not* redacted — without
  /// a sensitive key around them they are indistinguishable from ids.
  static final _authHint = RegExp('auth', caseSensitive: false);
  static final _bearerHint = RegExp(r'bearer\s', caseSensitive: false);
  static final _cookieHint = RegExp('cookie', caseSensitive: false);

  /// Fast zero-allocation prefilter returning false only when none of the
  /// six redaction regexes can possibly match [input].
  static bool _mightContainSecret(String input) {
    final len = input.length;
    if (len < 4) return false;
    for (var i = 0; i < len; i++) {
      final c = input.codeUnitAt(i);
      if (c >= 0x80) {
        // Conservatively fall back to regex if non-ASCII whitespace could adjoin keys.
        continue;
      }
      if (c == 0x2F /* / */ &&
          i + 10 <= len &&
          input.codeUnitAt(i + 1) == 0x5F /* _ */ &&
          input.startsWith('_session/', i + 1)) {
        return true;
      }
      if ((c == 0x62 /* b */ || c == 0x42 /* B */) &&
          i + 7 <= len &&
          _matchesAsciiLower(input, i + 1, 'earer')) {
        final next = input.codeUnitAt(i + 6);
        if (next <= 0x20 || next >= 0x80) return true;
      }
      if (c == 0x3D /* = */ || c == 0x3A /* : */) {
        var j = i - 1;
        while (j >= 0) {
          final prev = input.codeUnitAt(j);
          if (prev == 0x20 ||
              prev == 0x09 ||
              prev == 0x0A ||
              prev == 0x0D ||
              prev == 0x22 ||
              prev == 0x27) {
            j--;
            continue;
          }
          if (prev >= 0x80) return true;
          break;
        }
        if (j < 2) continue;
        final c1 = input.codeUnitAt(j) | 0x20;
        final c2 = input.codeUnitAt(j - 1) | 0x20;
        final c0 = input.codeUnitAt(j - 2) | 0x20;
        // Two- or three-char suffixes across every sensitive key and header name:
        // en (token), on (authorization/session), th (auth), et (secret),
        // ey (key), ex (hex), ty (capability), ie (cookie), gn (sign),
        // re (signature), al/ls (credential/s), _a (spade_a),
        // plus ord/swd/pwd/nid/n_id for password/passwd/pwd/sessionid/session_id.
        if ((c2 == 0x65 && c1 == 0x6E) || // en
            (c2 == 0x6F && c1 == 0x6E) || // on
            (c2 == 0x74 && c1 == 0x68) || // th
            (c2 == 0x65 && c1 == 0x74) || // et
            (c2 == 0x65 && c1 == 0x79) || // ey
            (c2 == 0x65 && c1 == 0x78) || // ex
            (c2 == 0x74 && c1 == 0x79) || // ty
            (c2 == 0x69 && c1 == 0x65) || // ie
            (c2 == 0x67 && c1 == 0x6E) || // gn
            (c2 == 0x72 && c1 == 0x65) || // re
            (c2 == 0x61 && c1 == 0x6C) || // al
            (c2 == 0x6C && c1 == 0x73) || // ls
            (input.codeUnitAt(j - 1) == 0x5F && c1 == 0x61) || // _a
            (c1 == 0x64 &&
                ((c2 == 0x72 && c0 == 0x6F) || // ord
                    (c2 == 0x77 && (c0 == 0x73 || c0 == 0x70)) || // swd/pwd
                    (c2 == 0x69 && c0 == 0x6E) || // nid
                    (j >= 3 &&
                        c2 == 0x69 &&
                        input.codeUnitAt(j - 2) == 0x5F &&
                        (input.codeUnitAt(j - 3) | 0x20) == 0x6E)))) {
          return true;
        }
      }
    }
    return false;
  }

  static bool _matchesAsciiLower(String input, int start, String lowerSuffix) {
    for (var k = 0; k < lowerSuffix.length; k++) {
      if ((input.codeUnitAt(start + k) | 0x20) != lowerSuffix.codeUnitAt(k)) {
        return false;
      }
    }
    return true;
  }

  static String sanitizeText(String input) {
    if (!_mightContainSecret(input)) {
      return input;
    }
    var out = input;
    if (out.contains('/_session/')) {
      out = out.replaceAllMapped(
        _sessionPathPattern,
        (_) => '/_session/<redacted>',
      );
    }
    if (_authHint.hasMatch(out)) {
      out = out.replaceAllMapped(_authorizationPattern, (match) {
        final bearer = match.group(2);
        return bearer == null
            ? '${match.group(1)}<redacted>'
            : '${match.group(1)}Bearer <redacted>';
      });
    }
    if (_bearerHint.hasMatch(out)) {
      out = out.replaceAllMapped(
        _bareBearerPattern,
        (match) => '${match.group(1)}<redacted>',
      );
    }
    if (_cookieHint.hasMatch(out)) {
      out = out.replaceAllMapped(
        _cookiePattern,
        (match) => '${match.group(1)}<redacted>',
      );
    }
    if (out.contains('=')) {
      out = out.replaceAllMapped(
        _sensitiveQueryPattern,
        (match) => '${match.group(1)}<redacted>',
      );
    }
    if (out.contains('=') || out.contains(':')) {
      out = out.replaceAllMapped(
        _sensitiveAssignmentPattern,
        (match) => '${match.group(1)}<redacted>',
      );
    }
    return out;
  }

  /// `/_session/<capability>/…` — the per-launch loopback capability.
  static final _sessionPathPattern = RegExp(r'''/_session/[^/\s?#'"<>]+''');

  /// `Authorization: [Bearer ]<credential>` (case-insensitive).
  static final _authorizationPattern = RegExp(
    r'''([Aa]uthorization\s*[:=]\s*["']?)(Bearer\s+)?[^\s"'\n,;]+''',
  );

  /// Bare `Bearer <credential>` without an `Authorization:` prefix.
  static final _bareBearerPattern = RegExp(r'''([Bb]earer\s+)[^\s"'\n,;]+''');

  /// `Cookie: <whole header value>` — redacted to end of line.
  static final _cookiePattern = RegExp(r'([Cc]ookie\s*[:=]\s*)[^\n]*');

  /// Keys whose values are secret material (query `?key=value` and
  /// free-text/JSON `key: value` / `key=value` share this set).
  static const _sensitiveKeys =
      'token|access_token|refresh_token|id_token|auth|authorization|'
      'password|passwd|pwd|secret|client_secret|api_key|apikey|key|'
      'key_hex|secret_key|access_key|capability|session|session_id|'
      'sessionid|cookie|sign|signature|credential|credentials|'
      'private_key|spade_a|device_token';

  static final _sensitiveQueryPattern = RegExp(
    '([?&](?:$_sensitiveKeys)=)[^&\\s"\'#]*',
    caseSensitive: false,
  );

  static final _sensitiveAssignmentPattern = RegExp(
    '((?:^|[\\s{"\'\\(,\\[])(?:$_sensitiveKeys)\\s*["\']?\\s*[:=]\\s*["\']?)'
    // 不吃 `Bearer …`：`Authorization: Bearer <token>` 由上面的
    // Authorization/Bearer 轮次处理，这里再匹配会把 `Bearer` 一词
    // 当成值、留下裸 token（或把已脱敏的占位符再包一层）。
    '(?!Bearer\\s)[^"\'\\s,}\\]]+',
    caseSensitive: false,
  );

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
