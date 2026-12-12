import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fanqie_account_service.dart';
import 'package:fqapp/services/fanqie_library_capture_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCollector extends FanqieLibraryCaptureService {
  String? cookieValue;
  bool loggedOut = false;
  int sessionCalls = 0;

  @override
  Future<String?> session() async {
    sessionCalls++;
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
}
