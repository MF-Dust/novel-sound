import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/search_page.dart';
import 'package:fqapp/services/search_history_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemorySearchHistory implements SearchHistoryRepository {
  final _items = <String>[];

  @override
  Future<List<String>> add(String query) async {
    _items.remove(query);
    _items.insert(0, query);
    return List.of(_items);
  }

  @override
  Future<void> clear() async => _items.clear();

  @override
  Future<List<String>> load() async => List.of(_items);

  @override
  Future<List<String>> remove(String query) async {
    _items.remove(query);
    return List.of(_items);
  }
}

MediaItem _book(String id, String title, {String author = '其他作者'}) => MediaItem(
  id: id,
  title: title,
  cover: '',
  author: author,
  badge: '',
  ep: '',
  kind: 'book',
);

MediaItem _author(String id, String name, {String featured = ''}) => MediaItem(
  id: id,
  title: name,
  cover: '',
  author: featured,
  badge: '',
  ep: '',
  kind: 'author',
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Finder segment(String label) => find.descendant(
    of: find.byKey(const Key('search-category-tabs')),
    matching: find.text(label),
  );

  testWidgets('novel search reuses only the exact author from general', (
    tester,
  ) async {
    const title = '剧透铠甲：传奇抗压王李昊天';
    final requests = <(int, int)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SearchPage(
          initialQuery: '菜鸟卫',
          initialCategory: SearchCategory.book,
          historyStore: _MemorySearchHistory(),
          searchLoader: (query, {required tabType, int offset = 0}) async {
            requests.add((tabType, offset));
            if (tabType == 3) {
              return [
                SearchTab(title: '书籍', items: [_book('other', '其他小说')]),
              ];
            }
            return [
              SearchTab(
                title: '综合',
                items: [
                  _book('other-tab', '综合结果'),
                  _author('wrong', '菜鸟卫队'),
                  _author('author', '菜鸟卫', featured: title),
                ],
              ),
            ];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('菜鸟卫'), findsWidgets);
    expect(find.textContaining(title), findsOneWidget);
    expect(find.text('菜鸟卫队'), findsNothing);
    expect(find.text('综合结果'), findsNothing);
    expect(find.text('其他小说'), findsOneWidget);
    await tester.tap(segment('综合'));
    await tester.pumpAndSettle();
    expect(find.text('菜鸟卫队'), findsOneWidget);
    await tester.tap(segment('小说'));
    await tester.pumpAndSettle();
    expect(requests, [(3, 0), (1, 0)]);
  });

  testWidgets('clearing a category filter looks up an exact author once', (
    tester,
  ) async {
    final requests = <(int, int)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SearchPage(
          initialQuery: '菜鸟卫',
          initialTag: '玄幻',
          initialCategory: SearchCategory.book,
          historyStore: _MemorySearchHistory(),
          searchLoader: (query, {required tabType, int offset = 0}) async {
            requests.add((tabType, offset));
            if (tabType == 3) {
              return [
                SearchTab(title: '书籍', items: [_book('other', '其他小说')]),
              ];
            }
            return [
              SearchTab(
                title: '综合',
                items: [_author('author', '菜鸟卫', featured: '代表作')],
              ),
            ];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(requests, [(3, 0)]);
    await tester.tap(find.text('清除筛选').first);
    await tester.pumpAndSettle();
    expect(requests, [(3, 0), (1, 0)]);
    expect(find.textContaining('代表作'), findsOneWidget);
  });

  testWidgets('late author lookup cannot leak into the next novel query', (
    tester,
  ) async {
    final pending = Completer<List<SearchTab>>();
    final requests = <(String, int)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SearchPage(
          initialQuery: '菜鸟卫',
          initialCategory: SearchCategory.book,
          historyStore: _MemorySearchHistory(),
          searchLoader: (query, {required tabType, int offset = 0}) async {
            requests.add((query, tabType));
            if (tabType == 1) return pending.future;
            return [
              SearchTab(
                title: '书籍',
                items: [_book('1', query == '菜鸟卫' ? '其他小说' : query)],
              ),
            ];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('其他小说'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('search-input')), '新书名');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    pending.complete([
      SearchTab(
        title: '综合',
        items: [_author('stale', '新书名', featured: '旧结果')],
      ),
    ]);
    await tester.pumpAndSettle();
    expect(requests, [('菜鸟卫', 3), ('菜鸟卫', 1), ('新书名', 3)]);
    expect(find.textContaining('旧结果'), findsNothing);
  });

  testWidgets(
    'failed background lookup leaves general tab retryable and keeps novel paging',
    (tester) async {
      final calls = <(int, int)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: SearchPage(
            initialQuery: '菜鸟卫',
            initialCategory: SearchCategory.book,
            historyStore: _MemorySearchHistory(),
            searchLoader: (query, {required tabType, int offset = 0}) async {
              calls.add((tabType, offset));
              if (tabType == 1) {
                if (calls.where((c) => c.$1 == 1).length == 1) {
                  throw Exception('lookup unavailable');
                }
                return [
                  SearchTab(
                    title: '综合',
                    items: [_author('a', query, featured: '重试后的代表作')],
                  ),
                ];
              }
              return [
                SearchTab(
                  title: '书籍',
                  items: [_book('$offset', '小说 $offset')],
                  hasMore: offset == 0,
                  nextOffset: 14,
                ),
              ];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, [(3, 0), (1, 0), (3, 14)]);
      expect(find.text('小说 0'), findsOneWidget);
      expect(find.text('小说 14'), findsOneWidget);
      await tester.tap(segment('综合'));
      await tester.pumpAndSettle();
      expect(calls.last, (1, 0));
      expect(find.textContaining('重试后的代表作'), findsOneWidget);
    },
  );
}
