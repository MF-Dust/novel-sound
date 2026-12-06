import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'api_client.dart';
import 'app_log.dart';

/// 官方字体包列表里的一项。
///
/// 字段名沿用上游 `ReaderFontTypeData`（下划线形式）：`reader_font_id`、
/// `font_title`、`file_url`、`regular_file_name`、`font_pic` 等。上游给的是
/// **ZIP**，里面装着 `regular_file_name` 指向的那个 TTF/OTF。
@immutable
class OnlineFont {
  const OnlineFont({
    required this.id,
    required this.title,
    required this.fileUrl,
    required this.fileName,
    required this.family,
    this.previewUrl,
    this.sizeLabel,
    this.vipOnly = false,
  });

  final int id;
  final String title;

  /// ZIP 下载地址。
  final String fileUrl;

  /// ZIP 里字体文件的名字（`regular_file_name`）。
  final String fileName;

  /// 上游声明的字族名，仅作展示；真正注册时用 Flutter 分配的临时 family。
  final String family;

  /// 字体预览图（官方在字体列表里展示的那张）。
  final String? previewUrl;

  /// 官方给的人类可读大小，例如 "3MB"。
  final String? sizeLabel;

  /// `font_vip_type != 0` 表示会员字体。
  final bool vipOnly;

  bool get isUsable => id > 0 && title.isNotEmpty && fileUrl.isNotEmpty;

  static OnlineFont? fromJson(Map<String, dynamic> json) {
    final id = int.tryParse('${json['reader_font_id'] ?? ''}');
    final title = '${json['font_title'] ?? ''}'.trim();
    final url = '${json['file_url'] ?? ''}'.trim();
    final fileName = '${json['regular_file_name'] ?? ''}'.trim();
    if (id == null || id <= 0 || title.isEmpty || url.isEmpty) return null;
    final preview = '${json['font_pic'] ?? ''}'.trim();
    final size = '${json['file_size'] ?? ''}'.trim();
    return OnlineFont(
      id: id,
      title: title,
      fileUrl: url,
      fileName: fileName.isEmpty ? '$id.ttf' : fileName,
      family: '${json['font_family'] ?? ''}'.trim(),
      previewUrl: preview.isEmpty ? null : preview,
      sizeLabel: size.isEmpty ? null : size,
      vipOnly: (int.tryParse('${json['font_vip_type'] ?? '0'}') ?? 0) != 0,
    );
  }

  static List<OnlineFont> listFromPayload(Map<String, dynamic> payload) {
    final data = payload['data'];
    if (data is! List) return const [];
    return data
        .whereType<Map>()
        .map((e) => OnlineFont.fromJson(e.cast<String, dynamic>()))
        .whereType<OnlineFont>()
        .where((font) => font.isUsable)
        .toList(growable: false);
  }
}

/// 下载官方字体包并解出可注册的字体文件。
///
/// 字体选择器要用的是**本地文件路径**（`ReaderFonts.load(path)`），所以线上
/// 字体必须先落地。目录按 `reader_font_id` 固定，同一字体只下一次；已经解压
/// 过的文件直接复用，不重复下载。
class OnlineFontStore {
  OnlineFontStore({http.Client? client, Future<Directory> Function()? root})
    : _client = client ?? http.Client(),
      _rootOverride = root;

  static final OnlineFontStore instance = OnlineFontStore();

  final Future<Directory> Function()? _rootOverride;

  /// 字体包在 CDN 上（`fqnovelstatic.com` / `pstatp.com`），不属于本地核心的
  /// `/api/v1` 路由，所以直连下载，和 `webdav_client` 一样自带客户端。
  final http.Client _client;

  final Map<int, Future<String>> _inflight = {};

  Future<Directory> _root() async {
    final base = await (_rootOverride?.call() ?? getApplicationSupportDirectory());
    final dir = Directory('${base.path}/reader_fonts');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 已经下载并解出的字体文件路径；没有则 null。
  Future<String?> cachedPath(OnlineFont font) async {
    try {
      final dir = await _root();
      final path = '${dir.path}/${font.id}/${font.fileName}';
      return await File(path).exists() ? path : null;
    } catch (_) {
      return null;
    }
  }

  /// 确保字体已就绪，返回本地文件路径。
  ///
  /// 同一个字体的并发请求共享一次下载。失败抛出，由调用方显示错误——字体
  /// 下载失败必须让用户看见，不能静默退回系统字体。
  Future<String> ensure(OnlineFont font) {
    final pending = _inflight[font.id];
    if (pending != null) return pending;
    final request = _download(font);
    _inflight[font.id] = request;
    return request.whenComplete(() => _inflight.remove(font.id));
  }

  Future<String> _download(OnlineFont font) async {
    final dir = await _root();
    final targetDir = Directory('${dir.path}/${font.id}');
    final target = File('${targetDir.path}/${font.fileName}');
    if (await target.exists() && await target.length() > 0) {
      return target.path;
    }

    final bytes = await _fetch(font.fileUrl);
    if (bytes.isEmpty) {
      throw const OnlineFontException('字体包下载为空，请稍后重试');
    }
    if (!await targetDir.exists()) await targetDir.create(recursive: true);

    // 上游给的是 ZIP；个别字体直接给 TTF，按魔数判断而不是按扩展名猜。
    if (_looksLikeZip(bytes)) {
      final archive = ZipDecoder().decodeBytes(bytes);
      final wanted = font.fileName.toLowerCase();
      ArchiveFile? match;
      for (final file in archive.files) {
        if (!file.isFile) continue;
        final name = file.name.toLowerCase();
        if (!name.endsWith('.ttf') &&
            !name.endsWith('.otf') &&
            !name.endsWith('.ttc')) {
          continue;
        }
        // 优先精确匹配上游声明的文件名；否则取第一个字体文件。
        if (name.split('/').last == wanted) {
          match = file;
          break;
        }
        match ??= file;
      }
      if (match == null) {
        throw const OnlineFontException('字体包里没有字体文件');
      }
      await target.writeAsBytes(match.content as List<int>, flush: true);
    } else {
      await target.writeAsBytes(bytes, flush: true);
    }
    AppLog.d('reader_font', '字体已就绪 ${font.title} -> ${target.path}');
    return target.path;
  }

  static bool _looksLikeZip(List<int> bytes) =>
      bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;

  /// 下载一个字体包。CDN 对普通 UA 正常响应；超时给足，字体最大 19MB。
  Future<List<int>> _fetch(String url) async {
    final response = await _client
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      throw OnlineFontException('字体包下载失败（HTTP ${response.statusCode}）');
    }
    return response.bodyBytes;
  }

  /// 清掉某个字体的本地文件（重新下载时用）。
  Future<void> evict(OnlineFont font) async {
    try {
      final dir = await _root();
      final target = Directory('${dir.path}/${font.id}');
      if (await target.exists()) await target.delete(recursive: true);
    } catch (error, stack) {
      AppLog.w('reader_font', '清理字体缓存失败', error: error, stack: stack);
    }
  }

  /// 读取字体列表；失败返回空表，阅读设置继续用内置字体。
  Future<List<OnlineFont>> loadCatalog() async {
    try {
      final raw = await ApiClient.instance.readerFontTypes();
      final fonts = OnlineFont.listFromPayload({'data': raw});
      // 会员字体在未登录时下载会失败，列表里仍展示但由 UI 标注。
      return fonts;
    } catch (error, stack) {
      AppLog.w('reader_font', '读取官方字体列表失败', error: error, stack: stack);
      return const [];
    }
  }
}

class OnlineFontException implements Exception {
  const OnlineFontException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 调试用：把字体列表写成一行 JSON，便于排查。
@visibleForTesting
String describeOnlineFonts(List<OnlineFont> fonts) =>
    jsonEncode(fonts.map((f) => {'id': f.id, 'title': f.title}).toList());
