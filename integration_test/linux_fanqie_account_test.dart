import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// Linux uses a native WebKitGTK login window instead of a Flutter plugin.
/// This exercises the channel without requiring a real account: `session`
/// must answer without a window, and `login` must open and cancel cleanly.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('fqapp/fanqie_account');

  testWidgets('Linux account channel reads and cancels a login', (tester) async {
    final session = await channel.invokeMethod<String>('session');
    expect(session == null || session.isNotEmpty, isTrue);

    final pending = channel.invokeMethod<String>('login');
    // Give WebKitGTK a moment to create the view and start loading the page.
    await tester.pump(const Duration(seconds: 3));
    await channel.invokeMethod<void>('cancelLogin');
    expect(await pending, isNull);

    await channel.invokeMethod<void>('clearSession');
  });
}
