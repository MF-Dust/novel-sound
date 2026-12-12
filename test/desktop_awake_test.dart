import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/desktop_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('macOS reader uses the wakelock plugin rather than Windows FFI', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const channel =
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle';
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMessageHandler(channel, (_) async {
      calls++;
      return const StandardMessageCodec().encodeMessage([null]);
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMessageHandler(channel, null);
    });
    final platform = DesktopPlatform.instance;
    await platform.invoke('fqapp/reader', 'keepScreenOn', {'on': true});
    await platform.invoke('fqapp/reader', 'keepScreenOn', {'on': false});
    expect(calls, 2);
  });
}
