import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fanqie_account_service.dart';
import 'package:fqapp/services/fanqie_login_session.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/widgets/mine/fanqie_sms_login_form.dart';
import 'package:fqapp/widgets/wenku/wenku_ui.dart';
import 'package:material_ui/material_ui.dart';

void main() {

Finder glassButton(String label) => find.ancestor(
  of: find.text(label),
  matching: find.byType(GlassTextButton),
);

  group('FanqieLoginSession', () {
    test('round-trips a cookie and clears it', () async {
      final storage = InMemorySecureKeyStorage();
      final session = FanqieLoginSession.withStorage(storage);
      expect(await session.read(), isNull);

      await session.write(' sessionid=abc; sid_tt=xyz ');
      expect(await session.read(), 'sessionid=abc; sid_tt=xyz');

      await session.clear();
      expect(await session.read(), isNull);
    });

    test('blank values never count as a session', () async {
      final storage = InMemorySecureKeyStorage();
      final session = FanqieLoginSession.withStorage(storage);
      await session.write('   ');
      expect(await session.read(), isNull);
    });

    test('persists and clears x-tt-token and pinned device_id', () async {
      final storage = InMemorySecureKeyStorage();
      final session = FanqieLoginSession.withStorage(storage);
      await session.write('sessionid=abc');
      await session.writeToken('tt-tok-123');
      await session.writeDeviceId('123456789');
      expect(await session.readToken(), 'tt-tok-123');
      expect(await session.readDeviceId(), '123456789');

      await session.clear();
      expect(await session.read(), isNull);
      expect(await session.readToken(), isNull);
      expect(await session.readDeviceId(), isNull);
    });
  });

  group('FanqieSmsLoginForm', () {
    Future<void> pump(
      WidgetTester tester, {
      required Future<FanqieLoginResult> Function(String mobile) onSendCode,
      required Future<FanqieLoginResult> Function(String mobile, String code)
      onLogin,
      required Future<void> Function() onLoggedIn,
    }) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FanqieSmsLoginForm(
              onSendCode: onSendCode,
              onLogin: onLogin,
              onLoggedIn: onLoggedIn,
            ),
          ),
        ),
      ),
    );

    testWidgets('send code needs a phone number and starts a countdown', (
      tester,
    ) async {
      final sent = <String>[];
      await pump(
        tester,
        onSendCode: (mobile) async {
          sent.add(mobile);
          return const FanqieLoginResult.success();
        },
        onLogin: (_, _) async => const FanqieLoginResult.success(),
        onLoggedIn: () async {},
      );

      await tester.tap(glassButton('获取验证码'));
      await tester.pump();
      expect(sent, isEmpty, reason: '没有手机号时不应该发请求');

      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-mobile')),
        '13800138000',
      );
      await tester.pump();
      await tester.tap(glassButton('获取验证码'));
      await tester.pump();
      expect(sent, ['13800138000']);
      expect(find.textContaining('验证码已发送'), findsOneWidget);
      expect(find.textContaining('60 秒后重发'), findsOneWidget);

      // 冷却期间不会再发一次。
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('59 秒后重发'), findsOneWidget);

      // 取消挂起的定时器，避免测试结束时留下 pending timer。
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('four-digit code submits and reports success', (tester) async {
      String? submittedMobile;
      String? submittedCode;
      var loggedIn = 0;
      await pump(
        tester,
        onSendCode: (_) async => const FanqieLoginResult.success(),
        onLogin: (mobile, code) async {
          submittedMobile = mobile;
          submittedCode = code;
          return const FanqieLoginResult.success();
        },
        onLoggedIn: () async => loggedIn++,
      );

      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-mobile')),
        '13800138000',
      );
      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-code')),
        '1234',
      );
      await tester.pump();
      await tester.tap(glassButton('登录'));
      await tester.pump();
      await tester.pump();

      expect(submittedMobile, '13800138000');
      expect(submittedCode, '1234');
      expect(loggedIn, 1);
    });

    testWidgets('a rejected code surfaces the upstream reason', (tester) async {
      await pump(
        tester,
        onSendCode: (_) async => const FanqieLoginResult.success(),
        onLogin: (_, _) async =>
            const FanqieLoginResult.failure('验证码错误或已过期'),
        onLoggedIn: () async {},
      );

      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-mobile')),
        '13800138000',
      );
      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-code')),
        '9999',
      );
      await tester.pump();
      await tester.tap(glassButton('登录'));
      await tester.pump();
      await tester.pump();

      expect(find.text('验证码错误或已过期'), findsOneWidget);
    });

    testWidgets('login stays disabled until both fields are usable', (
      tester,
    ) async {
      await pump(
        tester,
        onSendCode: (_) async => const FanqieLoginResult.success(),
        onLogin: (_, _) async => const FanqieLoginResult.success(),
        onLoggedIn: () async {},
      );

      GlassButtonProbe probe() => GlassButtonProbe(tester, glassButton('登录'));

      expect(probe().enabled, isFalse);
      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-mobile')),
        '13800138000',
      );
      await tester.pump();
      expect(probe().enabled, isFalse, reason: '还缺验证码');
      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-code')),
        '1234',
      );
      await tester.pump();
      expect(probe().enabled, isTrue);
    });

    testWidgets('shows captcha field on 1101 and forwards loginOnly option', (
      tester,
    ) async {
      String? sentCaptcha;
      String? loginCaptcha;
      bool? loginRegister;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FanqieSmsLoginForm(
                onSendCode: (_) async => const FanqieLoginResult.success(),
                onSendCodeWithCaptcha: (_, captcha) async {
                  sentCaptcha = captcha;
                  if (captcha.isEmpty) {
                    return const FanqieLoginResult.failure(
                      '请输入图形验证码',
                      errorCode: 1101,
                    );
                  }
                  return const FanqieLoginResult.success();
                },
                onLogin: (_, _) async => const FanqieLoginResult.success(),
                onLoginWithOptions: (
                  _,
                  _, {
                  String captcha = '',
                  bool? register,
                }) async {
                  loginCaptcha = captcha;
                  loginRegister = register;
                  return const FanqieLoginResult.success();
                },
                onLoggedIn: () async {},
              ),
            ),
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-mobile')),
        '13800138000',
      );
      await tester.pump();
      await tester.tap(glassButton('获取验证码'));
      await tester.pump();
      expect(sentCaptcha, '');
      expect(find.byKey(const ValueKey('fanqie-sms-captcha')), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-captcha')),
        'ab12',
      );
      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-code')),
        '1234',
      );
      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(glassButton('登录'));
      await tester.pump();
      await tester.pump();

      expect(loginCaptcha, 'ab12');
      expect(loginRegister, isFalse);
    });

    testWidgets('shows web login CTA when 2046 secondary verify is required', (
      tester,
    ) async {
      var openedWeb = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FanqieSmsLoginForm(
                onSendCode: (_) async => const FanqieLoginResult.failure(
                  '需要二次验证',
                  errorCode: 2046,
                  verifyConf: '{"scene":"sms"}',
                ),
                onLogin: (_, _) async => const FanqieLoginResult.success(),
                onOpenWebLogin: () => openedWeb++,
                onLoggedIn: () async {},
              ),
            ),
          ),
        ),
      );

      await tester.enterText(
        find.byKey(const ValueKey('fanqie-sms-mobile')),
        '13800138000',
      );
      await tester.pump();
      await tester.tap(glassButton('获取验证码'));
      await tester.pump();

      final cta = find.byKey(const ValueKey('fanqie-sms-open-web-login'));
      expect(cta, findsOneWidget);
      await tester.tap(cta);
      expect(openedWeb, 1);
    });
  });
}

/// Reads whether [button] can be pressed.
class GlassButtonProbe {
  GlassButtonProbe(WidgetTester tester, Finder button)
    : _enabled = _resolve(tester, button);

  final bool _enabled;

  bool get enabled => _enabled;

  static bool _resolve(WidgetTester tester, Finder button) {
    if (button.evaluate().isEmpty) return false;
    final widget = tester.widget<GlassTextButton>(button.first);
    return widget.onPressed != null;
  }
}
