import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/rank.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/rank_cache.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

void main() {
  test(
    'catalogue preserves board capacity and rejects invalid timestamps',
    () async {
      final dir = await Directory.systemTemp.createTemp('rank-cache-');
      Hive.init(dir.path);
      RankCache.hiveReady = true;
      addTearDown(() async {
        RankCache.hiveReady = false;
        await Hive.close();
        await dir.delete(recursive: true);
      });
      final box = await Hive.openBox<dynamic>(
        EncryptedHive.encryptedBoxName('rank_cache_v1'),
      );
      final cache = RankCache();
      await Future.wait([cache.warmUp(), cache.warmUp()]);
      final now = DateTime.now().millisecondsSinceEpoch;
      const board = RankBoard(entries: [RankEntry(position: 1, id: 'book')]);
      await box.putAll({
        for (var i = 0; i < RankCache.maxBoards; i++)
          'r|$i|0': {...board.toJson(), 'savedAt': now - i * 1000},
      });
      const catalog = RankCatalog(
        rankId: 'r',
        tabs: [RankTab(name: '榜单', algo: 0)],
      );
      await cache.saveCatalog(catalog);
      expect(box.length, RankCache.maxBoards + 1);
      await cache.warmUp();
      expect(RankCache.isFresh(cache.loadCatalog()!.savedAt), isTrue);
      await cache.saveBoard(
        rankId: 'r',
        algo: 100,
        categoryId: 0,
        board: board,
      );
      expect(box.containsKey('r|${RankCache.maxBoards - 1}|0'), isFalse);
      expect(box.length, RankCache.maxBoards + 1);

      for (final timestamp in [
        now - RankCache.staleTtl.inMilliseconds - 1,
        9223372036854775807,
        'bad',
      ]) {
        await box.put('catalog', {...catalog.toJson(), 'savedAt': timestamp});
        expect(cache.loadCatalog(), isNull);
      }
      await box.put('catalog', {
        ...catalog.toJson(),
        'savedAt': now - RankCache.freshTtl.inMilliseconds,
      });
      expect(RankCache.isFresh(cache.loadCatalog()!.savedAt), isFalse);
    },
  );
}
