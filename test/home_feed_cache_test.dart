import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/home_cell.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/home_feed_cache.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';
import 'package:hive_ce/hive.dart';

class _Commit {
  _Commit(this.storeName, this.table, this.entries);

  final String storeName;
  final String table;
  final List<StoreKvEntryDto> entries;
}

class _FakeKvStore {
  final Map<String, Map<String, Uint8List>> tables =
      <String, Map<String, Uint8List>>{};
  final Set<String> migratedStores = <String>{};
  final List<String> probes = <String>[];
  final List<_Commit> commits = <_Commit>[];

  void install() {
    RustStorageBridge.debugReadyOverride = true;
    RustStorageBridge.isMigratedNative = ({required String storeName}) async {
      probes.add(storeName);
      return migratedStores.contains(storeName);
    };
    RustStorageBridge.commitMigrationNative =
        ({
          required String storeName,
          required String table,
          required List<StoreKvEntryDto> entries,
        }) async {
          commits.add(_Commit(storeName, table, entries));
          final target = tables.putIfAbsent(table, () => <String, Uint8List>{});
          for (final entry in entries) {
            target[entry.key] = Uint8List.fromList(entry.value);
          }
          migratedStores.add(storeName);
          return entries.length;
        };
    RustStorageBridge.getKvNative =
        ({required String table, required String key}) async {
          final value = tables[table]?[key];
          return value == null ? null : Uint8List.fromList(value);
        };
    RustStorageBridge.putKvNative =
        ({
          required String table,
          required String key,
          required List<int> value,
        }) async {
          tables.putIfAbsent(table, () => <String, Uint8List>{})[key] =
              Uint8List.fromList(value);
        };
    RustStorageBridge.deleteKvNative =
        ({required String table, required String key}) async =>
            tables[table]?.remove(key) != null;
    RustStorageBridge.listPrefixNative =
        ({required String table, required String prefix}) async {
          final source = tables[table];
          if (source == null) return const <StoreKvEntryDto>[];
          return [
            for (final entry in source.entries)
              if (entry.key.startsWith(prefix))
                StoreKvEntryDto(
                  key: entry.key,
                  value: Uint8List.fromList(entry.value),
                ),
          ];
        };
  }

  void putJson(String table, String key, Object value) {
    tables.putIfAbsent(table, () => <String, Uint8List>{})[key] =
        Uint8List.fromList(utf8.encode(jsonEncode(value)));
  }
}

MediaItem _item(String id, {String title = '测试书籍', String kind = 'book'}) =>
    MediaItem(
      id: id,
      title: title,
      cover: 'https://example.com/$id.jpg',
      author: '作者',
      badge: '',
      ep: '',
      kind: kind,
    );

Map<String, dynamic> _record({
  int version = 3,
  int? savedAt,
  bool hasMore = true,
  List<MediaItem>? items,
  List<Map<String, dynamic>>? cells,
  int? streamLayout,
}) => {
  'v': version,
  'savedAt': savedAt ?? DateTime.now().millisecondsSinceEpoch,
  'hasMore': hasMore,
  'items': [for (final item in items ?? [_item('b1')]) item.toJson()],
  'cells': ?cells,
  'streamLayout': ?streamLayout,
};

void main() {
  late _FakeKvStore kv;
  late Directory dir;
  late HomeFeedCache cache;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fqapp-home-feed-cache-');
    Hive.init(dir.path);
    kv = _FakeKvStore();
    RustStorageBridge.resetForTest();
    kv.install();
    HomeFeedCache.hiveReady = true;
    cache = HomeFeedCache();
  });

  tearDown(() async {
    await cache.close();
    HomeFeedCache.hiveReady = false;
    RustStorageBridge.resetForTest();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('warmUp hydrates ui_caches home_feed entries for sync load', () async {
    final cell = HomeCell(
      showType: kHomeCellMixedFeedShowType,
      name: '猜你喜欢',
      id: 'cell-1',
      style: const {'layout': 'grid'},
      items: [_item('b1', title: '第一本')],
      children: const [],
    );
    kv.putJson(
      'ui_caches',
      'home_feed:0',
      _record(
        hasMore: false,
        items: [_item('b1', title: '第一本')],
        cells: [cell.toMap()],
        streamLayout: 1,
      ),
    );
    // Non-matching prefix and non-canonical tab keys must be ignored.
    kv.putJson('ui_caches', 'other:0', _record(items: [_item('other')]));
    kv.putJson('ui_caches', 'home_feed:abc', _record(items: [_item('bad')]));
    kv.putJson('ui_caches', 'home_feed:01', _record(items: [_item('padded')]));
    kv.migratedStores.add('home_feed_cache_v1');

    expect(cache.load(0), isNull);

    await cache.warmUp();

    final snapshot = cache.load(0);
    expect(snapshot, isNotNull);
    expect(snapshot!.hasMore, isFalse);
    expect(snapshot.items.map((item) => item.id), ['b1']);
    expect(snapshot.items.single.title, '第一本');
    expect(snapshot.cells, hasLength(1));
    expect(snapshot.cells.single.id, 'cell-1');
    expect(cache.load(1), isNull);
  });

  test('save persists to ui_caches and updates sync load cache', () async {
    kv.migratedStores.add('home_feed_cache_v1');
    await cache.warmUp();

    await cache.save(2, const [], hasMore: true);
    expect(kv.tables['ui_caches'], isNull);

    await cache.save(
      2,
      [_item('b2', title: '第二本')],
      hasMore: false,
      cells: [
        HomeCell(
          showType: kHomeCellMixedFeedShowType,
          name: '推荐',
          id: 'c2',
          style: const {},
          items: [_item('b2', title: '第二本')],
          children: const [],
        ),
      ],
    );

    final loaded = cache.load(2);
    expect(loaded, isNotNull);
    expect(loaded!.hasMore, isFalse);
    expect(loaded.items.single.id, 'b2');
    expect(loaded.cells.single.id, 'c2');

    final stored = kv.tables['ui_caches']?['home_feed:2'];
    expect(stored, isNotNull);
    final decoded = jsonDecode(utf8.decode(stored!)) as Map<String, dynamic>;
    expect(decoded['v'], 3);
    expect(decoded['hasMore'], isFalse);
    expect(decoded['streamLayout'], 1);

    await cache.close();
    expect(cache.load(2), isNull);
  });

  test('load rejects mismatched record version and expired or future TTL', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    kv.migratedStores.add('home_feed_cache_v1');
    kv.putJson('ui_caches', 'home_feed:0', _record(version: 2));
    kv.putJson(
      'ui_caches',
      'home_feed:1',
      _record(savedAt: now - HomeFeedCache.ttl.inMilliseconds - 1000),
    );
    kv.putJson('ui_caches', 'home_feed:2', _record(savedAt: now + 60000));
    kv.putJson('ui_caches', 'home_feed:3', _record(savedAt: now));

    await cache.warmUp();

    expect(cache.load(0), isNull);
    expect(cache.load(1), isNull);
    expect(cache.load(2), isNull);
    expect(cache.load(3)?.items.single.id, 'b1');
  });

  test('warmUp skips invalid UTF-8, corrupt JSON, and non-map payloads', () async {
    kv.migratedStores.add('home_feed_cache_v1');
    final table = kv.tables.putIfAbsent('ui_caches', () => <String, Uint8List>{});
    table['home_feed:0'] = Uint8List.fromList([0xff, 0xfe, 0xfd]);
    table['home_feed:1'] = Uint8List.fromList(utf8.encode('{not-json'));
    kv.putJson('ui_caches', 'home_feed:2', ['not', 'a', 'map']);
    kv.putJson('ui_caches', 'home_feed:3', _record(items: [_item('ok')]));

    await cache.warmUp();

    expect(cache.load(0), isNull);
    expect(cache.load(1), isNull);
    expect(cache.load(2), isNull);
    expect(cache.load(3)?.items.single.id, 'ok');
  });

  test('migrates readable legacy entries and skips unencodable ones', () async {
    final legacy = await Hive.openBox<dynamic>('home_feed_cache_v1');
    await legacy.put('0', <dynamic, dynamic>{
      'v': 3,
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'hasMore': true,
      'items': <dynamic>[
        <dynamic, dynamic>{
          'id': 'legacy-1',
          'title': '旧缓存书',
          'cover': '',
          'author': '作者',
          'badge': '',
          'ep': '',
          'kind': 'book',
        },
      ],
    });
    // Single non-JSON-encodable entry must be skipped without aborting others.
    await legacy.put('1', <String, dynamic>{
      'v': 3,
      'savedAt': DateTime.now().millisecondsSinceEpoch,
      'hasMore': true,
      'bad': double.nan,
      'items': <dynamic>[],
    });
    await legacy.put('meta', <String, dynamic>{'v': 3});

    await cache.warmUp();

    expect(kv.commits, hasLength(1));
    expect(kv.commits.single.storeName, 'home_feed_cache_v1');
    expect(kv.commits.single.table, 'ui_caches');
    expect(kv.commits.single.entries.map((entry) => entry.key), ['home_feed:0']);
    expect(cache.load(0)?.items.single.id, 'legacy-1');
    expect(cache.load(1), isNull);

    // Subsequent warmUp is idempotent: no second migration probe or commit.
    await cache.warmUp();
    expect(kv.probes, ['home_feed_cache_v1']);
    expect(kv.commits, hasLength(1));
    expect(cache.load(0)?.items.single.id, 'legacy-1');
  });

  test('unreadable legacy encrypted box fails without marking migrated', () async {
    final encFile = File(
      '${dir.path}${Platform.pathSeparator}home_feed_cache_v1_enc.hive',
    )..createSync();

    await expectLater(cache.warmUp(), throwsA(isA<StateError>()));
    expect(kv.commits, isEmpty);
    expect(kv.probes, ['home_feed_cache_v1']);
    expect(cache.load(0), isNull);

    // Retries while unreadable.
    await expectLater(cache.warmUp(), throwsA(isA<StateError>()));
    expect(kv.commits, isEmpty);
    expect(kv.probes, ['home_feed_cache_v1', 'home_feed_cache_v1']);

    // Once the unreadable box is gone, the retry commits and succeeds.
    encFile.deleteSync();
    final legacy = await Hive.openBox<dynamic>('home_feed_cache_v1');
    await legacy.put('0', _record(items: [_item('recovered')]));

    await cache.warmUp();
    expect(kv.commits, hasLength(1));
    expect(kv.probes, [
      'home_feed_cache_v1',
      'home_feed_cache_v1',
      'home_feed_cache_v1',
    ]);
    expect(cache.load(0)?.items.single.id, 'recovered');
  });
}
