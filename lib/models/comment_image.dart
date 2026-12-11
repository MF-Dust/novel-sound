/// Legacy reviews carry URL strings; the comment service carries `image_data`
/// maps with `web_url` / `expand_web_url` / `web_uri` / `url`.
List<String> parseCommentImageUrls(dynamic images) {
  final Iterable<dynamic> entries;
  if (images is List) {
    entries = images;
  } else if (images is Map) {
    final nested = images['image_data'];
    entries = nested is List ? nested : [images];
  } else if (images is String) {
    entries = [images];
  } else {
    return const [];
  }

  final seen = <String>{};
  final urls = <String>[];
  for (final image in entries) {
    final dynamic value;
    if (image is Map) {
      value =
          image['web_url'] ??
          image['expand_web_url'] ??
          image['web_uri'] ??
          image['url'];
    } else {
      value = image;
    }
    if (value is! String) continue;
    final url = value.trim();
    if (url.isEmpty || seen.contains(url)) continue;
    final uri = Uri.tryParse(url);
    if (uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty) {
      seen.add(url);
      urls.add(url);
    }
  }
  return List.unmodifiable(urls);
}
