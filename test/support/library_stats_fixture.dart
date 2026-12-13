import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/shelf_view_store.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> openTestLibrary() async {
  final dir = await Directory.systemTemp.createTemp('library-stats-');
  Hive.init(dir.path);
  addTearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });
  SharedPreferences.setMockInitialValues({});
  for (final name in ['history', 'read_time', 'watched_episodes']) {
    await Hive.openBox<dynamic>(EncryptedHive.encryptedBoxName(name));
  }
  final store = LibraryStore.instance;
  await store.init();
}

Future<Box<dynamic>> openTestShelf() async {
  await openTestLibrary();
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(ShelfViewStore.layoutKey, 'list');
  await ShelfViewStore.instance.load();
  // Provide an empty, migrated catalogue so the widget doesn't need platform I/O.
  final catalog = await Hive.openBox<dynamic>(
    EncryptedHive.encryptedBoxName('chapter_cache_catalog_v1'),
  );
  await catalog.put('_chapter_index_v2', true);
  final shelf = await Hive.openBox<dynamic>(
    EncryptedHive.encryptedBoxName(ShelfStore.boxName),
  );
  await ShelfStore.instance.init();
  return shelf;
}
