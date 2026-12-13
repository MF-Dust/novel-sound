// 书架条目的稳定身份键。
//
// 身份格式来自本仓库既有的 `ShelfStore.keyFor`（`shelf_v1:<kind>:<id>`）：
//
//   contentKey = kind:<id>
//   storageKey = 'shelf_v1:' + contentKey
//
// 番茄是唯一数据来源，来源前缀已随书旗移除；本地导入书用 `local_` 开头的
// id 区分（见 `ImportedBookStore`）。
//
// Ported concept from Wenku8_Flutter (revision ebcd7f1) `book_identity.dart`
// and `local_library_preferences.dart`; no upstream UI or storage constant is
// copied.
library;

import 'media_item.dart';

/// Parses and formats the durable identity of one shelf entry.
abstract final class ShelfIdentity {
  /// Kinds the shelf stores. Mirrors the `MediaItem.kind` values the app emits.
  static const Set<String> kinds = {'book', 'audio', 'manga', 'video', 'manju'};

  /// Content ids allowed through a backup round-trip. Runtime ids are not
  /// restricted by this (a malformed id still opens from its storage key), but
  /// restored ids must be printable and bounded.
  static final RegExp contentIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  /// Local imported-book ids created by `ImportedBookStore`
  /// (`local_<millis>_<hex>`). Mirrored here so the models layer does not have
  /// to import the file-import service just to answer "is this local?".
  static final RegExp localContentIdPattern = RegExp(
    r'^local_[0-9]+_[a-f0-9]+$',
  );

  static const String storagePrefix = 'shelf_v1:';

  static bool isValidContentId(String id) => contentIdPattern.hasMatch(id);

  /// `kind:<id>`.
  static String contentKeyFor(String kind, String contentId) =>
      '$kind:$contentId';

  static String contentKeyOf(MediaItem item) =>
      contentKeyFor(item.kind, item.id);

  /// `shelf_v1:` + [contentKeyFor].
  static String storageKeyFor(String kind, String contentId) =>
      '$storagePrefix${contentKeyFor(kind, contentId)}';

  static String storageKeyOf(MediaItem item) =>
      '$storagePrefix${contentKeyOf(item)}';

  /// Parses `kind:<contentId>`. Returns null for malformed keys.
  static ({String kind, String contentId})? parseContentKey(String key) {
    final colon = key.indexOf(':');
    if (colon <= 0) return null;
    final kind = key.substring(0, colon);
    final contentId = key.substring(colon + 1);
    if (!kinds.contains(kind) || !isValidContentId(contentId)) return null;
    return (kind: kind, contentId: contentId);
  }

  /// Whether a content key refers to a locally imported book. Malformed keys
  /// are treated as local so a backup never exports data it cannot account for.
  static bool isLocalContentKey(String key) {
    final parsed = parseContentKey(key);
    if (parsed == null) return true;
    return localContentIdPattern.hasMatch(parsed.contentId);
  }
}

/// Convenience wrappers for widget code, which must not depend on services.
String shelfContentKeyOf(MediaItem item) => ShelfIdentity.contentKeyOf(item);
