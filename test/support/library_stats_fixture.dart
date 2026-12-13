import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/encrypted_hive.dart';
import 'package:fqapp/services/library_store.dart';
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
