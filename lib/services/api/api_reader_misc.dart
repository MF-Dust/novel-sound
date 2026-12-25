part of '../api_client.dart';

extension ApiReaderMisc on ApiClient {
  /// 官方字体包列表（阅读设置里的「更多字体」）。
  ///
  /// 返回体原样透传：`data[]` 的每一项带 `readerFontId`/`fontTitle`/
  /// `fontFamily`/`fileUrl`/`fontPic`/`fontVipType`/`fileSize`。失败时返回空
  /// 列表，阅读设置继续只用内置字体。
  Future<List<Map<String, dynamic>>> readerFontTypes({
    String fontOrderKey = '',
    bool requireVariableFonts = true,
  }) async {
    try {
      final r = await _get(
        _url('/api/v1/fonts', {
          if (fontOrderKey.isNotEmpty) 'font_order_key': fontOrderKey,
          'require_variable_fonts': requireVariableFonts ? 'true' : 'false',
        }),
      );
      final payload = await _decodeAsync(r);
      final data = payload['data'];
      if (data is! List) return const [];
      return data
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    } on Exception {
      return const [];
    }
  }
}
