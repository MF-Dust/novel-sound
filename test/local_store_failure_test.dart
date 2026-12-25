import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_toggle.dart';
import 'package:material_ui/material_ui.dart';

final _item = MediaItem(
  id: '1',
  kind: 'book',
  title: '作品',
  cover: '',
  author: '',
  badge: '',
  ep: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final originalDelete = ReaderBookmarkStore.deleteNative;

  setUp(() {
    RustStorageBridge.resetForTest();
    RustStorageBridge.debugReadyOverride = true;
    RustStorageBridge.isMigratedNative = ({required String storeName}) async =>
        true;
    RustStorageBridge.listPrefixNative =
        ({required String table, required String prefix}) async => const [];
  });
  tearDown(() {
    ReaderBookmarkStore.deleteNative = originalDelete;
    ShelfStore.instance.resetForTest();
    RustStorageBridge.resetForTest();
  });

  test('书签删除失败会抛给调用方，不当作已删除', () async {
    ReaderBookmarkStore.deleteNative =
        ({
          required String bookId,
          required String chapterId,
          required int sourceOffset,
        }) async => throw StateError('disk full');
    final store = ReaderBookmarkStore.instance;
    final before = store.changes.value;

    await expectLater(store.remove('["b","c",12]'), throwsStateError);
    expect(store.changes.value, before);
  });

  testWidgets('书架写入失败时提示重试，不假装成功', (tester) async {
    RustStorageBridge.putKvNative =
        ({
          required String table,
          required String key,
          required List<int> value,
        }) async => throw StateError('disk full');
    final store = ShelfStore.instance..resetForTest();
    await store.init();
    expect(store.isReady, isTrue);

    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (value) {
          context = value;
          return const SizedBox();
        },
      ),
    );
    final messages = <String>[];
    await toggleShelf(context, _item, onMessage: messages.add);

    expect(messages, ['书架保存失败，请重试']);
    expect(inShelf(_item), isFalse);
  });
}
