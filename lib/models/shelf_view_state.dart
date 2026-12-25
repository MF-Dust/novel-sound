// 书架视图状态：版式 / 排序 / 筛选 / 分类 / 宫格密度 / 立体书架参数。
//
// Ported from Wenku8_Flutter (revision ebcd7f1):
// - `book_shelf_preferences.dart` -> [BookShelfPreferences]（逐字移植）
// - `book_collection_mode.dart` / `book_grid_density.dart` -> fqapp 已有的
//   `lib/widgets/wenku/book_collection_layout.dart` 里的枚举
//
// Mechanical substitutions:
// - 上游按页（书架页 / 本地页）持有偏好实例；这里集中成一个不可变
//   [ShelfViewState]，由 `ShelfViewStore` 持有并持久化；
// - 新增 [ShelfTabScope]，因为 fqapp 的三个 tab 共用一套版式但各自记住
//   自己的分类（只有书架 tab 持久化，见 decisions #16）。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../widgets/wenku/book_collection_layout.dart';
import 'shelf_categories.dart';

/// 三个 tab 共用一套版式偏好，但分类选择按 tab 分别记忆。
enum ShelfTabScope { shelf, history, collection }

/// 排序。默认最近阅读；同值按加入时间、再按内容键稳定排序。
enum ShelfSort {
  recentRead,
  title,
  author,
  manual;

  String get storageValue => name;

  static ShelfSort? tryParse(Object? value) => switch (value) {
    'recentRead' => recentRead,
    'recentAdded' || 'manual' => manual,
    'author' => author,
    'title' => title,
    _ => null,
  };

  static ShelfSort parseOrDefault(Object? value) =>
      tryParse(value) ?? recentRead;
}

/// 阅读状态筛选。`unread` 只看 readTime 是否存在，`finished` 只看完结标记。
enum ShelfReadingFilter {
  all,
  unread,
  reading,
  finished;

  String get storageValue => name;

  static ShelfReadingFilter? tryParse(Object? value) => switch (value) {
    'all' => all,
    'unread' => unread,
    'reading' => reading,
    'finished' => finished,
    _ => null,
  };

  static ShelfReadingFilter parseOrDefault(Object? value) =>
      tryParse(value) ?? all;
}

/// 来源筛选。旧的 `history` 是死值（历史 tab 不筛来源），读取时视为非法。
enum ShelfSourceFilter {
  all,
  local,
  cached,
  online;

  String get storageValue => name;

  static ShelfSourceFilter? tryParse(Object? value) => switch (value) {
    'all' => all,
    'local' => local,
    'cached' => cached,
    'online' => online,
    _ => null,
  };

  static ShelfSourceFilter parseOrDefault(Object? value) =>
      tryParse(value) ?? all;
}

/// 立体书架的显示本数。数量不限制收藏本身，只决定书架区展示多少本。
@immutable
class BookShelfPreferences {
  const BookShelfPreferences.defaults()
    : minimumBooks = 1,
      maximumBooks = 10,
      repeatFill = true;

  factory BookShelfPreferences({
    int minimumBooks = 1,
    int maximumBooks = 10,
    bool repeatFill = true,
  }) {
    if (!_validCount(minimumBooks) || !_validCount(maximumBooks)) {
      throw const FormatException('立体书架数量须为 1–100 本');
    }
    return BookShelfPreferences._(minimumBooks, maximumBooks, repeatFill);
  }

  const BookShelfPreferences._(
    this.minimumBooks,
    this.maximumBooks,
    this.repeatFill,
  );

  static const int maximum = 100;
  final int minimumBooks;
  final int maximumBooks;
  final bool repeatFill;

  int featuredCount(int available) =>
      available < minimumBooks ? 0 : available.clamp(0, maximumBooks);

  BookShelfPreferences copyWith({
    int? minimumBooks,
    int? maximumBooks,
    bool? repeatFill,
  }) => BookShelfPreferences(
    minimumBooks: minimumBooks ?? this.minimumBooks,
    maximumBooks: maximumBooks ?? this.maximumBooks,
    repeatFill: repeatFill ?? this.repeatFill,
  );

  Map<String, Object> toJson() => {
    'minimumBooks': minimumBooks,
    'maximumBooks': maximumBooks,
    'repeatFill': repeatFill,
  };

  String get record => _encodeRecord(toJson());

  static bool _validCount(Object? value) =>
      value is int && value >= 1 && value <= maximum;

  static BookShelfPreferences? tryParse(Object? value) {
    value = _decodeRecord(value);
    if (value is! Map ||
        !_validCount(value['minimumBooks']) ||
        !_validCount(value['maximumBooks']) ||
        value.containsKey('repeatFill') && value['repeatFill'] is! bool) {
      return null;
    }
    return BookShelfPreferences._(
      value['minimumBooks'] as int,
      value['maximumBooks'] as int,
      value['repeatFill'] as bool? ?? true,
    );
  }

  static BookShelfPreferences parseOrDefault(Object? value) =>
      tryParse(value) ?? const BookShelfPreferences.defaults();

  @override
  bool operator ==(Object other) =>
      other is BookShelfPreferences &&
      minimumBooks == other.minimumBooks &&
      maximumBooks == other.maximumBooks &&
      repeatFill == other.repeatFill;

  @override
  int get hashCode => Object.hash(minimumBooks, maximumBooks, repeatFill);
}

String _encodeRecord(Map<String, Object> value) => jsonEncode(value);

Object? _decodeRecord(Object? value) {
  if (value is! String) return value;
  try {
    return jsonDecode(value);
  } on FormatException {
    return null;
  }
}

/// 一次书架渲染所需的全部视图偏好。
@immutable
class ShelfViewState {
  const ShelfViewState({
    this.mode = BookCollectionMode.shelfList,
    this.sort = ShelfSort.recentRead,
    this.filter = ShelfReadingFilter.all,
    this.source = ShelfSourceFilter.all,
    this.category = ShelfCategory.all,
    this.density = const BookGridDensity.auto(),
    this.shelfPreferences = const BookShelfPreferences.defaults(),
    this.shelf3d = true,
  });

  final BookCollectionMode mode;
  final ShelfSort sort;
  final ShelfReadingFilter filter;
  final ShelfSourceFilter source;

  /// 仅书架 tab 持久化；历史/收藏 tab 由 `ShelfViewStore` 在内存里各自记忆。
  final String category;
  final BookGridDensity density;
  final BookShelfPreferences shelfPreferences;
  final bool shelf3d;

  ShelfViewState copyWith({
    BookCollectionMode? mode,
    ShelfSort? sort,
    ShelfReadingFilter? filter,
    ShelfSourceFilter? source,
    String? category,
    BookGridDensity? density,
    BookShelfPreferences? shelfPreferences,
    bool? shelf3d,
  }) => ShelfViewState(
    mode: mode ?? this.mode,
    sort: sort ?? this.sort,
    filter: filter ?? this.filter,
    source: source ?? this.source,
    category: category ?? this.category,
    density: density ?? this.density,
    shelfPreferences: shelfPreferences ?? this.shelfPreferences,
    shelf3d: shelf3d ?? this.shelf3d,
  );

  @override
  bool operator ==(Object other) =>
      other is ShelfViewState &&
      mode == other.mode &&
      sort == other.sort &&
      filter == other.filter &&
      source == other.source &&
      category == other.category &&
      density == other.density &&
      shelfPreferences == other.shelfPreferences &&
      shelf3d == other.shelf3d;

  @override
  int get hashCode => Object.hash(
    mode,
    sort,
    filter,
    source,
    category,
    density,
    shelfPreferences,
    shelf3d,
  );
}
