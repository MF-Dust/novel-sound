import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/fanqie_account_service.dart';
import '../wenku/wenku_ui.dart';

/// 手机号 + 短信验证码登录（官方 `passport/mobile/*`）。
///
/// 验证码是 4 位数字，60 秒冷却后才允许重发：上游对同一号码的发码频率有风控，
/// 界面不重复点就不会撞上去。手机号与验证码只在 POST 体里出现，日志里不出现。
class FanqieSmsLoginForm extends StatefulWidget {
  const FanqieSmsLoginForm({
    super.key,
    required this.onSendCode,
    required this.onLogin,
    required this.onLoggedIn,
    this.enabled = true,
  });

  /// 请求验证码。
  final Future<FanqieLoginResult> Function(String mobile) onSendCode;

  /// 手机号 + 验证码登录。
  final Future<FanqieLoginResult> Function(String mobile, String code) onLogin;

  /// 登录成功后的收尾（同步书架等）。
  final Future<void> Function() onLoggedIn;

  final bool enabled;

  @override
  State<FanqieSmsLoginForm> createState() => _FanqieSmsLoginFormState();
}

class _FanqieSmsLoginFormState extends State<FanqieSmsLoginForm> {
  static const _codeLength = 4;
  static const _cooldown = 60;

  final TextEditingController _mobile = TextEditingController();
  final TextEditingController _code = TextEditingController();
  Timer? _timer;
  int _remaining = 0;
  bool _sending = false;
  bool _logging = false;
  String? _error;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _mobile.addListener(_onChanged);
    _code.addListener(_onChanged);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _mobile.dispose();
    _code.dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {
    _error = null;
  });

  bool get _mobileReady => _mobile.text.trim().length >= 6;
  bool get _codeReady => _code.text.trim().length >= _codeLength;
  bool get _busy => _sending || _logging || !widget.enabled;

  void _startCooldown() {
    _timer?.cancel();
    setState(() => _remaining = _cooldown);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _remaining--;
        if (_remaining <= 0) timer.cancel();
      });
    });
  }

  Future<void> _sendCode() async {
    if (!_mobileReady || _busy || _remaining > 0) return;
    setState(() {
      _sending = true;
      _error = null;
      _notice = null;
    });
    final result = await widget.onSendCode(_mobile.text.trim());
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (result.ok) {
        _notice = '验证码已发送，请查看手机短信（$_codeLength 位数字）';
      } else {
        _error = result.error;
      }
    });
    if (result.ok) _startCooldown();
  }

  Future<void> _login() async {
    if (!_mobileReady || !_codeReady || _busy) return;
    setState(() {
      _logging = true;
      _error = null;
      _notice = null;
    });
    final result = await widget.onLogin(
      _mobile.text.trim(),
      _code.text.trim(),
    );
    if (!mounted) return;
    setState(() => _logging = false);
    if (!result.ok) {
      setState(() => _error = result.error);
      return;
    }
    await widget.onLoggedIn();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hint = TextStyle(fontSize: 12, height: 1.6, color: scheme.onSurfaceVariant);
    return Column(
      key: const ValueKey('fanqie-sms-login'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 6),
        AppText('手机号验证码登录', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: scheme.onSurface)),
        const SizedBox(height: 2),
        AppText('不用打开网页：手机号收 4 位短信验证码即可登录，会话同样存在本机。', style: hint),
        const SizedBox(height: 12),
        TextField(
          key: const ValueKey('fanqie-sms-mobile'),
          controller: _mobile,
          enabled: !_busy,
          keyboardType: TextInputType.phone,
          textInputAction: TextInputAction.next,
          maxLength: 15,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: '手机号',
            hintText: '不带 +86',
            counterText: '',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('fanqie-sms-code'),
                controller: _code,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                maxLength: 8,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onSubmitted: (_) => unawaited(_login()),
                decoration: const InputDecoration(
                  labelText: '验证码',
                  hintText: '4 位数字',
                  counterText: '',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 10),
            GlassTextButton(
              onPressed: _busy || !_mobileReady || _remaining > 0
                  ? null
                  : () => unawaited(_sendCode()),
              child: AppText(
                _sending
                    ? '发送中…'
                    : _remaining > 0
                    ? '$_remaining 秒后重发'
                    : '获取验证码',
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: GlassTextButton(
            onPressed: _busy || !_mobileReady || !_codeReady
                ? null
                : () => unawaited(_login()),
            child: AppText(_logging ? '登录中…' : '登录'),
          ),
        ),
        if (_notice case final notice?) ...[
          const SizedBox(height: 10),
          AppText(notice, style: hint),
        ],
        if (_error case final error?) ...[
          const SizedBox(height: 10),
          AppText(error, style: TextStyle(fontSize: 12, height: 1.6, color: scheme.error)),
        ],
      ],
    );
  }
}
