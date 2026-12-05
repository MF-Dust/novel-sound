import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/widgets/mine/mine_top_book_common.dart';

/// 排行条目只需要这三个字段：媒介、进度下标、最近打开时间。
Map<String, dynamic> _entry(String kind, {int? episode, int time = 0}) => {
  'kind': kind,
  'episode': ?episode,
  'time': time,
};

void main() {
  test('reads the progress unit of the entry media', () {
    final time = DateTime(2026, 3, 4).millisecondsSinceEpoch;
    String meta(String kind, int episode) =>
        mineTopBookMeta(_entry(kind, episode: episode, time: time));

    // 听书是「集」、漫画是「话」；短剧 / 漫剧沿用「集」，小说是「章」。
    expect(meta('audio', 4), '听书 · 听到第5集 · 最近 3月4日');
    expect(meta('manga', 2), '漫画 · 看到第3话 · 最近 3月4日');
    expect(meta('video', 0), '短剧 · 看到第1集 · 最近 3月4日');
    expect(meta('manju', 1), '漫剧 · 看到第2集 · 最近 3月4日');
    expect(meta('book', 7), '小说 · 读到第8章 · 最近 3月4日');
  });

  test('omits the progress and date when the entry has none', () {
    expect(mineTopBookMeta(_entry('book')), '小说');
    expect(mineTopBookMeta(const {}), '小说');
  });
}
