import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/fanqie_library_capture.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/fanqie_account_page.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/fanqie_account_service.dart';
import 'package:fqapp/services/fanqie_library_capture_service.dart';
import 'package:fqapp/services/fanqie_library_import_service.dart';
import 'support/app_ui_host.dart';

class _FakeCaptureService extends FanqieLibraryCaptureService {
  String? sessionValue;
  String? loginValue;
  int collectCalls = 0;
  FanqieLibraryCapture? capture;

  @override
  Future<String?> session() async => sessionValue;

  @override
  Future<String?> login({bool? dark, bool eink = false}) async => loginValue;

  @override
  Future<void> logout() async {}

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

  @override
  Future<FanqieImportPreview> prepare(
    FanqieLibraryCapture capture,
    BackendRequest request,
    void Function(String) progress, {
    Future<List<List<Chapter>>> Function(String bookId)? directoryLoader,
  }) async => preview;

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

Future<void> _pump(
  WidgetTester tester,
  FanqieAccountService service, {
  AppThemeStyle style = AppThemeStyle.archive,
}) async {
  tester.view.physicalSize = const Size(500, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final store = AppThemeStyleStore()..value = style;
  addTearDown(store.dispose);
  await tester.pumpWidget(
    AppUiHost(
      store: store,
      home: FanqieAccountPage(service: service),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('未登录时只显示登录入口', (tester) async {
    final service = FanqieAccountService(
      collector: _FakeCaptureService(),
      importer: _FakeImporter(),
      backendStarter: () async {},
    );
    await _pump(tester, service);

    expect(find.text('未登录番茄账号'), findsOneWidget);
    expect(find.text('登录番茄账号'), findsOneWidget);
    expect(find.text('立即同步书架与进度'), findsNothing);
    expect(find.text('自动同步'), findsNothing);
  });

  testWidgets('已登录时可执行一次同步并显示结果', (tester) async {
    final capture = _FakeCaptureService()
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
      collector: capture,
      importer: importer,
      backendStarter: () async {},
    );
    await _pump(tester, service);

    expect(find.text('已登录番茄账号'), findsOneWidget);
    expect(find.text('立即同步书架与进度'), findsOneWidget);
    expect(find.text('自动同步'), findsOneWidget);

    await tester.tap(find.text('立即同步书架与进度'));
    await tester.pumpAndSettle();

    expect(capture.collectCalls, 1);
    expect(find.textContaining('同步完成'), findsOneWidget);
  });

  testWidgets('经典样式同样显示账号状态与同步入口', (tester) async {
    final capture = _FakeCaptureService()..sessionValue = 'sessionid=secret';
    final service = FanqieAccountService(
      collector: capture,
      importer: _FakeImporter(),
      backendStarter: () async {},
    );
    await _pump(tester, service, style: AppThemeStyle.classic);

    expect(find.text('已登录番茄账号'), findsOneWidget);
    expect(find.text('立即同步书架与进度'), findsOneWidget);
  });
}
