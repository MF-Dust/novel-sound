import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/rust_storage_bridge.dart';
import 'package:fqapp/src/rust/storage_audio_dto.dart';

class _Commit {
  _Commit(this.storeName, this.table, this.entries);

  final String storeName;
  final String table;
  final List<StoreKvEntryDto> entries;
}

/// Migration bookkeeping of [RustStorageBridge] without the FRB runtime.
void main() {
  final commits = <_Commit>[];
  final probes = <String>[];
  late bool migrated;

  setUp(() {
    commits.clear();
    probes.clear();
    migrated = false;
    RustStorageBridge.resetForTest();
    RustStorageBridge.debugReadyOverride = true;
    RustStorageBridge.isMigratedNative = ({required String storeName}) async {
      probes.add(storeName);
      return migrated;
    };
    RustStorageBridge.commitMigrationNative =
        ({
          required String storeName,
          required String table,
          required List<StoreKvEntryDto> entries,
        }) async {
          commits.add(_Commit(storeName, table, entries));
          return entries.length;
        };
  });

  tearDown(RustStorageBridge.resetForTest);

  test('runCustomMigration commits the marker onto a business table', () async {
    var steps = 0;
    await RustStorageBridge.runCustomMigration(
      'chapter_cache_v1',
      () async => steps++,
      table: 'chapter_cache_meta',
    );

    expect(steps, 1);
    expect(commits, hasLength(1));
    expect(commits.single.storeName, 'chapter_cache_v1');
    // Rust `commit_migration_batch` rejects `meta`, so the empty marker batch
    // has to name the store's own business table.
    expect(commits.single.table, 'chapter_cache_meta');
    expect(commits.single.entries, isEmpty);

    // The marker is remembered in-process: no second probe, step or commit.
    await RustStorageBridge.runCustomMigration(
      'chapter_cache_v1',
      () async => steps++,
      table: 'chapter_cache_meta',
    );
    expect(steps, 1);
    expect(commits, hasLength(1));
    expect(probes, ['chapter_cache_v1']);
  });

  test('runCustomMigration refuses meta as the marker table', () async {
    var steps = 0;
    await expectLater(
      RustStorageBridge.runCustomMigration(
        'reader_underlines_v1',
        () async => steps++,
        table: 'meta',
      ),
      throwsArgumentError,
    );

    // Rejected before the migration steps run, and nothing reaches Rust.
    expect(steps, 0);
    expect(commits, isEmpty);
    expect(probes, isEmpty);
  });

  test('an unreadable legacy store stays unmigrated and is retried', () async {
    var attempts = 0;
    Future<List<StoreKvEntryDto>> collect() async {
      attempts++;
      if (attempts == 1) throw StateError('legacy box unreadable');
      return <StoreKvEntryDto>[
        StoreKvEntryDto(
          key: 'b1\x00c1\x00p\x007',
          value: Uint8List.fromList([1, 2, 3]),
        ),
      ];
    }

    await expectLater(
      RustStorageBridge.ensureStoreMigrated(
        'reader_underlines_v1',
        collect,
        table: 'reader_underlines',
      ),
      throwsA(isA<StateError>()),
    );
    expect(
      commits,
      isEmpty,
      reason: 'no marker while the legacy rows are unread',
    );
    expect(probes, ['reader_underlines_v1']);

    await RustStorageBridge.ensureStoreMigrated(
      'reader_underlines_v1',
      collect,
      table: 'reader_underlines',
    );
    expect(attempts, 2);
    expect(commits, hasLength(1));
    expect(commits.single.table, 'reader_underlines');
    expect(commits.single.entries.single.key, 'b1\x00c1\x00p\x007');
    expect(probes, ['reader_underlines_v1', 'reader_underlines_v1']);

    // Committed: later calls neither re-probe nor re-collect.
    await RustStorageBridge.ensureStoreMigrated(
      'reader_underlines_v1',
      collect,
      table: 'reader_underlines',
    );
    expect(attempts, 2);
    expect(commits, hasLength(1));
  });

  test(
    'a failed marker commit leaves the custom migration retryable',
    () async {
      var steps = 0;
      var failCommit = true;
      RustStorageBridge.commitMigrationNative =
          ({
            required String storeName,
            required String table,
            required List<StoreKvEntryDto> entries,
          }) async {
            if (failCommit) throw StateError('redb write failed');
            commits.add(_Commit(storeName, table, entries));
            return entries.length;
          };

      await expectLater(
        RustStorageBridge.runCustomMigration(
          'chapter_cache_v1',
          () async => steps++,
          table: 'chapter_cache_meta',
        ),
        throwsA(isA<StateError>()),
      );
      expect(commits, isEmpty);

      failCommit = false;
      await RustStorageBridge.runCustomMigration(
        'chapter_cache_v1',
        () async => steps++,
        table: 'chapter_cache_meta',
      );
      expect(steps, 2);
      expect(commits, hasLength(1));
    },
  );

  test('a store Rust already migrated skips collection', () async {
    migrated = true;
    var collected = 0;
    await RustStorageBridge.ensureStoreMigrated(
      'reader_bookmarks_v1',
      () async {
        collected++;
        return const <StoreKvEntryDto>[];
      },
      table: 'reader_bookmarks',
    );

    expect(collected, 0);
    expect(commits, isEmpty);
    expect(probes, ['reader_bookmarks_v1']);
  });

  test('concurrent migration calls share one commit', () async {
    var steps = 0;
    Future<void> migrate() async {
      steps++;
      await Future<void>.delayed(Duration.zero);
    }

    await Future.wait<void>([
      RustStorageBridge.runCustomMigration(
        'reader_underlines_v1',
        migrate,
        table: 'reader_underlines',
      ),
      RustStorageBridge.runCustomMigration(
        'reader_underlines_v1',
        migrate,
        table: 'reader_underlines',
      ),
    ]);

    expect(steps, 1);
    expect(commits, hasLength(1));
  });
}
