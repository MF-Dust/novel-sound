import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/search_page.dart';
import 'package:fqapp/services/search_history_store.dart';

import 'support/search_finders.dart';

/// 分类分页与范围条横向滚动。
void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({'search_list_view': false}),
  );

  testWidgets(
    'a short category loads its own pages and preserves other cursors',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final requests = <(int, int)>[];
      await tester.pumpWidget(
        _app((query, {required int tabType, required int offset}) async {
          requests.add((tabType, offset));
          if (tabType == 1) {
            return [
              SearchTab(
                title: '综合',
                items: offset == 0
                    ? [for (var i = 0; i < 30; i++) _item('b$i', '小说 $i')]
                    : [_item('b30', '末页小说')],
                hasMore: offset == 0,
                nextOffset: offset == 0 ? 14 : 0,
              ),
              SearchTab(
                title: '听书',
                items: [_item('old', '综合里的听书', kind: 'audio')],
                hasMore: false,
              ),
            ];
          }
          return [
            SearchTab(
              title: '听书',
              items: [_item('m$offset', '听书 $offset', kind: 'audio')],
              hasMore: offset == 0,
              nextOffset: offset == 0 ? 23 : 0,
            ),
          ];
        }),
      );
      await tester.pumpAndSettle();
      expect(requests, [(1, 0)]);

      await tester.ensureVisible(searchSegment('听书'));
      await tester.pumpAndSettle();
      await tester.tap(searchSegment('听书'));
      await tester.pumpAndSettle();
      expect(requests, [(1, 0), (2, 0), (2, 23)]);
      expect(find.text('听书 23'), findsOneWidget);
      expect(find.text('综合里的听书'), findsNothing);

      // 滚回范围条起点，「综合」才会重新进入可见区域并被构建。
      await tester.drag(
        find.byKey(const Key('search-category-tabs')),
        const Offset(300, 0),
      );
      await tester.pumpAndSettle();
      await tester.tap(searchSegment('综合'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(3));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(requests.last, (1, 14));
      expect(find.text('末页小说'), findsOneWidget);
      expect(_visibleKinds(tester).toSet(), {'book'});
    },
  );
}

Widget _app(SearchPageLoader loader) => MaterialApp(
  home: SearchPage(
    initialQuery: '测试',
    searchLoader: loader,
    historyStore: _History(),
  ),
);

List<String> _visibleKinds(WidgetTester tester) => searchVisibleKinds(tester);

MediaItem _item(String id, String title, {String kind = 'book'}) => MediaItem(
  id: id,
  title: title,
  cover: '',
  author: '',
  badge: '',
  ep: '',
  kind: kind,
);

class _History implements SearchHistoryRepository {
  List<String> items = [];

  @override
  Future<List<String>> load() async => items;

  @override
  Future<List<String>> add(String query) async =>
      items = mergeSearchHistory(items, query);

  @override
  Future<List<String>> remove(String query) async =>
      items = items.where((item) => item != query).toList();

  @override
  Future<void> clear() async => items = [];
}
