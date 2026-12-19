import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../src/rust/storage_audio_dto.dart';
import 'secure_key_provider.dart';

/// "Was [storeName] migrated already?" probe behind [RustStorageBridge].
typedef StorageIsMigrated = Future<bool> Function({required String storeName});

/// Atomic migration commit behind [RustStorageBridge].
typedef StorageCommitMigration =
    Future<int> Function({
      required String storeName,
      required String table,
      required List<StoreKvEntryDto> entries,
    });

typedef StorageKvGet =
    Future<Uint8List?> Function({required String table, required String key});
typedef StorageKvPut =
    Future<void> Function({
      required String table,
      required String key,
      required List<int> value,
    });
typedef StorageKvDelete =
    Future<bool> Function({required String table, required String key});
typedef StorageKvListPrefix =
    Future<List<StoreKvEntryDto>> Function({
      required String table,
      required String prefix,
    });
typedef StorageKvApplyBatch =
    Future<void> Function({
      required String table,
      required List<StoreKvEntryDto> puts,
      required List<String> deletes,
    });
typedef StorageKvClear = Future<void> Function({required String table});
typedef StorageKvApplyMultiBatch =
    Future<void> Function({required List<StoreTableBatchDto> ops});

/// Lifecycle & migration coordinator for the Rust `fqapi-storage` (`redb` +
/// AES-256-GCM) store.
///
/// Kept separate from Hive boxes and disabled automatically when the native FRB
/// runtime isn't loaded (for example inside Dart unit/widget tests).
class RustStorageBridge {
  RustStorageBridge._();

  /// `TableId::Meta`'s on-disk name. Rust `commit_migration_batch` refuses it
  /// as a migration target, so a marker-only commit has to name a business
  /// table instead.
  static const String _metaTable = 'meta';

  static bool _ready = false;
  static Future<bool>? _pending;
  static final Set<String> _migratedStores = <String>{};
  static final Map<String, Future<void>> _pendingMigrations =
      <String, Future<void>>{};

  /// Test seam: when set, [isReady] and [isRuntimeLoaded] report this instead
  /// of probing the FRB runtime, so migration bookkeeping is testable without
  /// loading the native library.
  @visibleForTesting
  static bool? debugReadyOverride;

  /// Test seam for `rust.storeIsMigratedNative`.
  @visibleForTesting
  static StorageIsMigrated isMigratedNative = rust.storeIsMigratedNative;

  /// Test seam for `rust.storeCommitMigrationNative`.
  @visibleForTesting
  static StorageCommitMigration commitMigrationNative =
      rust.storeCommitMigrationNative;

  /// Test seams for generic `redb` KV operations.
  @visibleForTesting
  static StorageKvGet getKvNative = rust.storeKvGetNative;

  @visibleForTesting
  static StorageKvPut putKvNative = rust.storeKvPutNative;

  @visibleForTesting
  static StorageKvDelete deleteKvNative = rust.storeKvDeleteNative;

  @visibleForTesting
  static StorageKvListPrefix listPrefixNative = rust.storeKvListPrefixNative;

  @visibleForTesting
  static StorageKvApplyBatch applyBatchNative = rust.storeKvApplyBatchNative;

  @visibleForTesting
  static StorageKvClear clearTableNative = rust.storeKvClearNative;

  @visibleForTesting
  static StorageKvApplyMultiBatch applyMultiBatchNative =
      rust.storeKvApplyMultiBatchNative;

  static Future<Uint8List?> getKv({
    required String table,
    required String key,
  }) => getKvNative(table: table, key: key);

  static Future<void> putKv({
    required String table,
    required String key,
    required List<int> value,
  }) => putKvNative(table: table, key: key, value: value);

  static Future<bool> deleteKv({
    required String table,
    required String key,
  }) => deleteKvNative(table: table, key: key);

  static Future<List<StoreKvEntryDto>> listPrefix({
    required String table,
    required String prefix,
  }) => listPrefixNative(table: table, prefix: prefix);

  static Future<void> applyBatch({
    required String table,
    required List<StoreKvEntryDto> puts,
    required List<String> deletes,
  }) => applyBatchNative(table: table, puts: puts, deletes: deletes);

  static Future<void> clearTable({required String table}) =>
      clearTableNative(table: table);

  static Future<void> applyMultiBatch({
    required List<StoreTableBatchDto> ops,
  }) => applyMultiBatchNative(ops: ops);

  /// Whether the FRB runtime is loaded. Unlike [isReady] the encrypted store
  /// itself may not be open yet.
  static bool get isRuntimeLoaded =>
      debugReadyOverride ?? RustLib.instance.initialized;

  /// Whether the Rust encrypted store has been opened and can serve requests.
  static bool get isReady =>
      debugReadyOverride ?? (_ready && RustLib.instance.initialized);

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
          if (await isMigratedNative(storeName: storeName)) {
            _migratedStores.add(storeName);
            return;
          }
          // Throws when the legacy box exists but cannot be read: without this
          // the empty batch would record the store as migrated and drop its
          // records for good. Leaving `_migratedStores` untouched keeps the
          // next call retryable.
          final entries = await collectEntries();
          await commitMigrationNative(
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
  ///
  /// [table] names the business table the marker is committed with: Rust
  /// `commit_migration_batch` rejects `meta` as a migration target, so the
  /// marker cannot ride along in an empty `meta` batch.
  static Future<void> runCustomMigration(
    String storeName,
    Future<void> Function() migrate, {
    required String table,
  }) async {
    if (table == _metaTable) {
      throw ArgumentError.value(table, 'table', 'Rust 拒绝把迁移标记写入 meta 表，请改传业务表');
    }
    if (!isReady || _migratedStores.contains(storeName)) return;
    final inflight = _pendingMigrations[storeName];
    if (inflight != null) return inflight;
    final future =
        () async {
          if (await isMigratedNative(storeName: storeName)) {
            _migratedStores.add(storeName);
            return;
          }
          await migrate();
          await commitMigrationNative(
            storeName: storeName,
            table: table,
            entries: const <StoreKvEntryDto>[],
          );
          _migratedStores.add(storeName);
        }().whenComplete(() {
          _pendingMigrations.remove(storeName);
        });
    _pendingMigrations[storeName] = future;
    return future;
  }

  /// Clears the migration bookkeeping and restores the native calls.
  @visibleForTesting
  static void resetForTest() {
    _ready = false;
    _migratedStores.clear();
    _pendingMigrations.clear();
    debugReadyOverride = null;
    isMigratedNative = rust.storeIsMigratedNative;
    commitMigrationNative = rust.storeCommitMigrationNative;
    getKvNative = rust.storeKvGetNative;
    putKvNative = rust.storeKvPutNative;
    deleteKvNative = rust.storeKvDeleteNative;
    listPrefixNative = rust.storeKvListPrefixNative;
    applyBatchNative = rust.storeKvApplyBatchNative;
    clearTableNative = rust.storeKvClearNative;
    applyMultiBatchNative = rust.storeKvApplyMultiBatchNative;
  }
}
