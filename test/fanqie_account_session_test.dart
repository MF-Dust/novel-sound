import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/fanqie_library_capture.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/fanqie_account_service.dart';
import 'package:fqapp/services/fanqie_library_capture_service.dart';
import 'package:fqapp/services/fanqie_library_import_service.dart';
import 'package:fqapp/services/fanqie_login_session.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCollector extends FanqieLibraryCaptureService {
  String? cookieValue;
  bool loggedOut = false;
  int sessionCalls = 0;

  @override
  Future<String?> session() async {
    sessionCalls++;
    if (sessionCalls > 20) throw StateError('session polled in a loop');
    return cookieValue;
  }

  @override
  Future<void> logout() async {
    loggedOut = true;
    cookieValue = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('remote ids exclude local and non-numeric books', () {
    expect(
      FanqieAccountService.remoteBookIds([
        '123',
        'local_1_abcdef',
        'abc',
        '',
        '00456',
      ]),
      ['123', '00456'],
    );
  });

  test('session refresh clears stale identity when cookie changes', () async {
    SharedPreferences.setMockInitialValues({});
    final collector = _FakeCollector()..cookieValue = 'cookie-a';
    final service = FanqieAccountService(
      collector: collector,
      availableOverride: true,
    );
    await service.refreshSession();
    collector.cookieValue = 'cookie-b';
    await service.refreshSession();
    expect(collector.sessionCalls, 2);
    expect(service.loggedIn, isTrue);
    expect(service.identity, isNull);
    await service.logout();
    expect(collector.loggedOut, isTrue);
    expect(service.loggedIn, isFalse);
  });

  test('shelf push without a session stops and keeps the change', () async {
    SharedPreferences.setMockInitialValues({});
    final collector = _FakeCollector();
    final service = FanqieAccountService(
      collector: collector,
      availableOverride: true,
    );

    final result = await service.pushShelf(add: ['123'], remove: ['456']);

    expect(result.added, 0);
    expect(collector.sessionCalls, 1);
    final preferences = await SharedPreferences.getInstance();
    expect(
      jsonDecode(preferences.getString('fanqie_account_pending_shelf_v1')!),
      {
        'add': ['123'],
        'remove': ['456'],
      },
    );
  });

  test('computeRemoteDeletions never deletes local or pending adds', () {
    expect(
      FanqieAccountService.computeRemoteDeletions(
        previousRemoteIds: {'100', '200', 'audio:300', 'local_1_abc'},
        currentRemoteIds: {'100'},
        pendingLocalAddIds: {'300'},
      ),
      {'200'},
    );
  });

  test('FanqieSyncSummary round-trips removed count', () {
    final now = DateTime.utc(2026, 12, 19, 10, 0);
    final summary = FanqieSyncSummary(
      shelf: 12,
      removed: 2,
      groups: 1,
      groupAssignments: 3,
      history: 5,
      books: 14,
      matched: 9,
      unresolved: 1,
      shelfSourceFailed: false,
      finishedAt: now,
    );
    final decoded = FanqieSyncSummary.decode(
      '{"shelf":${summary.shelf},"removed":${summary.removed},'
      '"groups":${summary.groups},"groupAssignments":${summary.groupAssignments},'
      '"history":${summary.history},"books":${summary.books},'
      '"matched":${summary.matched},"unresolved":${summary.unresolved},'
      '"shelfSourceFailed":false,"finishedAt":"${now.toIso8601String()}"}',
    );
    expect(decoded?.removed, 2);
    expect(decoded?.shelf, 12);
  });

  test('deviceIdFromPayload accepts device_id and _fqapp_device_id', () {
    expect(
      FanqieAccountService.deviceIdFromPayload({'device_id': '12345'}),
      '12345',
    );
    expect(
      FanqieAccountService.deviceIdFromPayload({'_fqapp_device_id': '67890'}),
      '67890',
    );
    expect(
      FanqieAccountService.deviceIdFromPayload({
        'device_id': '',
        '_fqapp_device_id': '67890',
      }),
      '67890',
    );
    expect(FanqieAccountService.deviceIdFromPayload({'device_id': '  '}), null);
  });

  test(
    'prepare treats raw String errors from chapter resolution as unresolved',
    () async {
      final capture = FanqieLibraryCapture({
        'format': 'fqapp.fanqie-library-capture',
        'version': 2,
        'parts': <String>[],
        'sources': [
          {
            'resource': 'progress_batch',
            'status': 'received',
            'payload': {
              'code': 0,
              'data': [
                {
                  'book_id': '1001',
                  'book_type': 0,
                  'item_id': '777',
                  'read_timestamp_ms': 2000,
                },
              ],
            },
          },
        ],
      });
      final preview = await FanqieLibraryImportService().prepare(
        capture,
        BackendRequest(),
        (_) {},
        directoryLoader: (_) async => throw 'simulated FRB String error',
      );
      expect(preview.matched, 0);
      expect(preview.unresolved, 1);
    },
  );

  test(
    'refreshSession preserves direct SMS session and persisted summary',
    () async {
      final now = DateTime.utc(2026, 12, 20, 10, 0);
      SharedPreferences.setMockInitialValues({
        'fanqie_account_last_sync_v1': now.toIso8601String(),
        'fanqie_account_last_summary_v1':
            '{"shelf":5,"removed":0,"groups":0,"groupAssignments":0,'
            '"history":2,"books":5,"matched":3,"unresolved":0,'
            '"shelfSourceFailed":false,"finishedAt":"${now.toIso8601String()}"}',
      });
      final loginSession = FanqieLoginSession.withStorage(
        InMemorySecureKeyStorage(),
      );
      await loginSession.write('sessionid=sms-cookie');
      await loginSession.writeDeviceId('998877');
      await loginSession.writeToken('tok-abc');
      final collector = _FakeCollector()..cookieValue = null;
      final service = FanqieAccountService(
        collector: collector,
        loginSession: loginSession,
        availableOverride: true,
      );
      await service.initialize();
      final loggedIn = await service.refreshSession();
      expect(loggedIn, isTrue);
      expect(service.loggedIn, isTrue);
      expect(service.lastSummary?.shelf, 5);
      expect(service.lastSync, now);
      expect(collector.sessionCalls, 0);
    },
  );

  test(
    'refreshSession preserves persisted metadata on WebView cold start',
    () async {
      final now = DateTime.utc(2026, 12, 20, 11, 0);
      SharedPreferences.setMockInitialValues({
        'fanqie_account_last_sync_v1': now.toIso8601String(),
        'fanqie_account_last_summary_v1':
            '{"shelf":8,"removed":1,"groups":0,"groupAssignments":0,'
            '"history":3,"books":8,"matched":4,"unresolved":0,'
            '"shelfSourceFailed":false,"finishedAt":"${now.toIso8601String()}"}',
      });
      final loginSession = FanqieLoginSession.withStorage(
        InMemorySecureKeyStorage(),
      );
      final collector = _FakeCollector()..cookieValue = 'sessionid=webview';
      final service = FanqieAccountService(
        collector: collector,
        loginSession: loginSession,
        availableOverride: true,
      );
      await service.initialize();
      final loggedIn = await service.refreshSession();
      expect(loggedIn, isTrue);
      expect(service.lastSummary?.shelf, 8);
      expect(service.lastSync, now);
    },
  );
}
