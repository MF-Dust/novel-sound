import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../src/rust/storage_audio_dto.dart';
import 'secure_key_provider.dart';

/// Lifecycle & migration coordinator for the Rust `fqapi-storage` (`redb` +
/// AES-256-GCM) store.
///
/// Kept separate from Hive boxes and disabled automatically when the native FRB
/// runtime isn't loaded (for example inside Dart unit/widget tests).
class RustStorageBridge {
  RustStorageBridge._();

  static bool _ready = false;
  static Future<bool>? _pending;
  static final Set<String> _migratedStores = <String>{};
  static final Map<String, Future<void>> _pendingMigrations =
      <String, Future<void>>{};

  /// Whether the Rust encrypted store has been opened and can serve requests.
  static bool get isReady => _ready && RustLib.instance.initialized;

  /// Opens `<appSupportDir>/fqapp_store_v1.redb` using a dedicated 256-bit key
  /// from [SecureKeyProvider]. Safe to call multiple times concurrently.
  static Future<bool> ensureInitialized() {
    if (isReady) return Future<bool>.value(true);
    if (!RustLib.instance.initialized) return Future<bool>.value(false);
    return _pending ??= _open().whenComplete(() {
      _pending = null;
    });
  }

  static Future<bool> _open() async {
    try {
      final key = await SecureKeyProvider.instance.rustStoreKey();
      if (key == null) {
        if (defaultTargetPlatform == TargetPlatform.linux) {
          throw StateError('Linux 加密存储密钥不可用');
        }
        return false;
      }
      final dir = await getApplicationSupportDirectory();
      await dir.create(recursive: true);
      final dbPath = '${dir.path}${Platform.pathSeparator}fqapp_store_v1.redb';
      await rust.initEncryptedStoreNative(
        dbPath: dbPath,
        key: key,
        allowQuarantine: defaultTargetPlatform != TargetPlatform.linux,
      );
      _ready = true;
      return true;
    } catch (error) {
      if (defaultTargetPlatform == TargetPlatform.linux) rethrow;
      debugPrint('[rust-storage] init skipped: $error');
      return false;
    }
  }

  /// Ensures one legacy Hive store is migrated at most once into Rust `redb`.
  static Future<void> ensureStoreMigrated(
    String storeName,
    Future<List<StoreKvEntryDto>> Function() collectEntries, {
    required String table,
  }) async {
    if (!isReady || _migratedStores.contains(storeName)) return;
    final inflight = _pendingMigrations[storeName];
    if (inflight != null) return inflight;
    final future =
        () async {
          if (await rust.storeIsMigratedNative(storeName: storeName)) {
            _migratedStores.add(storeName);
            return;
          }
          final entries = await collectEntries();
          await rust.storeCommitMigrationNative(
            storeName: storeName,
            table: table,
            entries: entries,
          );
          _migratedStores.add(storeName);
        }().whenComplete(() {
          _pendingMigrations.remove(storeName);
        });
    _pendingMigrations[storeName] = future;
    return future;
  }

  /// Marks a multi-table store migrated once its custom migration steps finish.
  static Future<void> runCustomMigration(
    String storeName,
    Future<void> Function() migrate,
  ) async {
    if (!isReady || _migratedStores.contains(storeName)) return;
    final inflight = _pendingMigrations[storeName];
    if (inflight != null) return inflight;
    final future =
        () async {
          if (await rust.storeIsMigratedNative(storeName: storeName)) {
            _migratedStores.add(storeName);
            return;
          }
          await migrate();
          await rust.storeCommitMigrationNative(
            storeName: storeName,
            table: 'meta',
            entries: const <StoreKvEntryDto>[],
          );
          _migratedStores.add(storeName);
        }().whenComplete(() {
          _pendingMigrations.remove(storeName);
        });
    _pendingMigrations[storeName] = future;
    return future;
  }
}
