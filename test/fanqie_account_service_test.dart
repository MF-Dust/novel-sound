import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/fanqie_library_capture.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/fanqie_account_service.dart';
import 'package:fqapp/services/fanqie_library_capture_service.dart';
import 'package:fqapp/services/fanqie_library_import_service.dart';

class _FakeCaptureService extends FanqieLibraryCaptureService {
  String? sessionValue;
  String? loginValue;
  String? collectedCookie;
  int logoutCalls = 0;
  int collectCalls = 0;
  FanqieLibraryCapture? capture;

  @override
  Future<String?> session() async => sessionValue;

  @override
  Future<String?> login({bool? dark, bool eink = false}) async => loginValue;

  @override
  Future<void> logout() async {
    logoutCalls++;
  }

  @override
  Future<FanqieLibraryCapture?> collect(
    BackendRequest request,
    void Function(String) progress, {
    bool? dark,
    bool eink = false,
    String? cookie,
    bool persist = true,
  }) async {
    collectCalls++;
    collectedCookie = cookie;
    progress('正在采集书架列表');
    return capture;
  }

  @override
  Future<bool> save(FanqieLibraryCapture capture) async => true;
}

class _FakeImporter extends FanqieLibraryImportService {
  FanqieImportPreview preview = const FanqieImportPreview([], 0, 0, 0);
  int shelf = 0;
  int history = 0;
  int prepareCalls = 0;

  @override
  Future<FanqieImportPreview> prepare(
    FanqieLibraryCapture capture,
    BackendRequest request,
    void Function(String) progress, {
    Future<List<List<Chapter>>> Function(String bookId)? directoryLoader,
  }) async {
    prepareCalls++;
    progress('正在解析小说');
    return preview;
  }

  @override
  Future<({int shelf, int history})> merge(FanqieImportPreview preview) async =>
      (shelf: shelf, history: history);
}

FanqieLibraryCapture _capture() => FanqieLibraryCapture({
  'format': 'fqapp.fanqie-library-capture',
  'version': 2,
  'sources': [
    {
      'resource': 'shelf_list',
      'status': 'received',
      'payload': {'code': 0},
    },
  ],
  'parts': <String>[],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('sync without a persisted session asks for login', () async {
    final service = FanqieAccountService(
      collector: _FakeCaptureService(),
      importer: _FakeImporter(),
      backendStarter: () async {},
    );
    await expectLater(
      service.sync(),
      throwsA(isA<FanqieNotLoggedInException>()),
    );
  });

  test('sync uses the persisted cookie and records the summary', () async {
    final captureService = _FakeCaptureService()
      ..sessionValue = 'sessionid=secret'
      ..capture = _capture();
    final importer = _FakeImporter()
      ..preview = const FanqieImportPreview(
        [
          {'id': '1'},
        ],
        1,
        0,
        0,
        shelfIds: {'1'},
        hasShelfSource: true,
      )
      ..shelf = 1
      ..history = 2;
    final service = FanqieAccountService(
      collector: captureService,
      importer: importer,
      backendStarter: () async {},
    );

    final summary = await service.sync();

    expect(captureService.collectedCookie, 'sessionid=secret');
    expect(captureService.collectCalls, 1);
    expect(importer.prepareCalls, 1);
    expect(summary.shelf, 1);
    expect(summary.history, 2);
    expect(summary.books, 1);
    expect(summary.shelfSourceFailed, isFalse);
    expect(service.lastSync, isNotNull);
    expect(service.loggedIn, isTrue);

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('fanqie_account_last_sync_v1'), isNotNull);
    expect(
      preferences.getString('fanqie_account_last_summary_v1'),
      contains('"shelf":1'),
    );
  });

  test('refreshSession reads the persisted session without a window', () async {
    final captureService = _FakeCaptureService()
      ..sessionValue = 'sessionid=secret';
    final service = FanqieAccountService(
      collector: captureService,
      importer: _FakeImporter(),
      backendStarter: () async {},
    );

    expect(await service.refreshSession(), isTrue);
    expect(service.loggedIn, isTrue);
  });

  test('logout clears the session and the local sync summary', () async {
    final captureService = _FakeCaptureService()
      ..sessionValue = 'sessionid=secret'
      ..capture = _capture();
    final service = FanqieAccountService(
      collector: captureService,
      importer: _FakeImporter(),
      backendStarter: () async {},
    );
    await service.refreshSession();
    await service.sync();
    expect(service.lastSync, isNotNull);

    await service.logout();

    expect(captureService.logoutCalls, 1);
    expect(service.loggedIn, isFalse);
    expect(service.lastSync, isNull);
    expect(service.lastSummary, isNull);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('fanqie_account_last_sync_v1'), isNull);
  });

  test('auto sync pulls once and skips a fresh successful pull', () async {
    final captureService = _FakeCaptureService()
      ..sessionValue = 'sessionid=secret'
      ..capture = _capture();
    final service = FanqieAccountService(
      collector: captureService,
      importer: _FakeImporter(),
      backendStarter: () async {},
    );
    await service.initialize();
    await service.setAutoSync(true);

    await service.autoSyncIfDue();
    expect(captureService.collectCalls, 1);

    // The interval guard skips a second pull while the first is still fresh.
    await service.autoSyncIfDue();
    expect(captureService.collectCalls, 1);
  });
}
