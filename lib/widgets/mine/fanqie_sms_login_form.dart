import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/fanqie_account_service.dart';
import '../wenku/wenku_ui.dart';

/// 手机号 + 短信验证码登录（官方 `passport/mobile/*`）。
///
/// 验证码默认 4 位数字（支持 4–8 位），60 秒冷却后才允许重发；支持上游返回的
/// 图形验证码（error_code 1101）和 `sms_login_only`（仅登录已有账号）选项。
class FanqieSmsLoginForm extends StatefulWidget {
  const FanqieSmsLoginForm({
    super.key,
    required this.onSendCode,
    required this.onLogin,
    required this.onLoggedIn,
    this.onSendCodeWithCaptcha,
    this.onLoginWithOptions,
    this.onOpenWebLogin,
    this.enabled = true,
  });

  /// 请求验证码（基础回调）。
  final Future<FanqieLoginResult> Function(String mobile) onSendCode;

  /// 请求验证码（带图形验证码）。
  final Future<FanqieLoginResult> Function(String mobile, String captcha)?
  onSendCodeWithCaptcha;

  /// 手机号 + 验证码登录（基础回调）。
  final Future<FanqieLoginResult> Function(String mobile, String code) onLogin;

  /// 手机号 + 验证码登录（带图形验证码与是否自动注册选项）。
  final Future<FanqieLoginResult> Function(
    String mobile,
    String code, {
    String captcha,
    bool? register,
  })?
  onLoginWithOptions;

  /// 登录成功后的收尾（同步书架等）。
  final Future<void> Function() onLoggedIn;

  /// 当触发 2046 二次验证时，直接引导用户打开官方网页登录完成验证。
  final VoidCallback? onOpenWebLogin;

  final bool enabled;

  @override
  State<FanqieSmsLoginForm> createState() => _FanqieSmsLoginFormState();
}

class _FanqieSmsLoginFormState extends State<FanqieSmsLoginForm> {
  static const _codeLength = 4;
  static const _cooldown = 60;
  static const _rateLimitCooldown = 15;

  final TextEditingController _mobile = TextEditingController();
  final TextEditingController _code = TextEditingController();
  final TextEditingController _captcha = TextEditingController();
  Timer? _timer;
  int _remaining = 0;
  bool _sending = false;
  bool _logging = false;
  bool _loginOnly = false;
  Uint8List? _captchaImage;
  bool _needsCaptcha = false;
  bool _needsSecondaryVerify = false;
  bool _rateLimited = false;
  String? _error;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _mobile.addListener(_onChanged);
    _code.addListener(_onChanged);
    _captcha.addListener(_onChanged);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _mobile.dispose();
    _code.dispose();
    _captcha.dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {
    _error = null;
    _needsSecondaryVerify = false;
    _rateLimited = false;
  });

  bool get _mobileReady => _mobile.text.trim().length >= 6;
  bool get _codeReady => _code.text.trim().length >= _codeLength;
  bool get _busy => _sending || _logging || !widget.enabled;

  void _handleCaptchaChallenge(FanqieLoginResult result) {
    if (!result.needsCaptcha) return;
    _needsCaptcha = true;
    final raw = result.captcha;
    if (raw != null && raw.isNotEmpty) {
      try {
        _captchaImage = base64Decode(raw);
      } catch (_) {
        _captchaImage = null;
      }
    }
  }

  static bool _isRateLimited(FanqieLoginResult result) =>
      result.error?.contains('频繁') ?? false;

  void _startCooldown([int seconds = _cooldown]) {
    _timer?.cancel();
    setState(() => _remaining = seconds);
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
      _rateLimited = false;
    });
    final mobile = _mobile.text.trim();
    final captcha = _captcha.text.trim();
    final result = widget.onSendCodeWithCaptcha != null
        ? await widget.onSendCodeWithCaptcha!(mobile, captcha)
        : await widget.onSendCode(mobile);
    if (!mounted) return;
    final rateLimited = !result.ok && _isRateLimited(result);
    setState(() {
      _sending = false;
      if (result.ok) {
        _needsCaptcha = false;
        _needsSecondaryVerify = false;
        _rateLimited = false;
        _captchaImage = null;
        _captcha.clear();
        _notice = '验证码已发送，请查看手机短信（$_codeLength 位数字）';
      } else {
        _handleCaptchaChallenge(result);
        _needsSecondaryVerify = result.needsSecondaryVerify;
        _rateLimited = rateLimited;
        _error = result.needsSecondaryVerify
            ? '触发安全二次验证，请改用官方网页登录完成验证。'
            : result.error;
      }
    });
    if (result.ok) {
      _startCooldown();
    } else if (rateLimited) {
      _startCooldown(_rateLimitCooldown);
    }
  }

  Future<void> _login() async {
    if (!_mobileReady || !_codeReady || _busy) return;
    setState(() {
      _logging = true;
      _error = null;
      _notice = null;
      _rateLimited = false;
    });
    final mobile = _mobile.text.trim();
    final code = _code.text.trim();
    final captcha = _captcha.text.trim();
    final result = widget.onLoginWithOptions != null
        ? await widget.onLoginWithOptions!(
            mobile,
            code,
            captcha: captcha,
            register: _loginOnly ? false : null,
          )
        : await widget.onLogin(mobile, code);
    if (!mounted) return;
    setState(() => _logging = false);
    if (!result.ok) {
      setState(() {
        _handleCaptchaChallenge(result);
        _needsSecondaryVerify = result.needsSecondaryVerify;
        _rateLimited = _isRateLimited(result);
        _error = result.accountCancelling
            ? '该账号处于注销冷静期，请在官方 App/网页恢复后再登录。'
            : result.needsSecondaryVerify
            ? '触发安全二次验证，请改用官方网页登录完成验证。'
            : result.error;
      });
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
        AppText('不用打开网页：手机号收短信验证码即可登录，会话与 Token 同样存在本机安全存储。', style: hint),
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
        if (_needsCaptcha) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              if (_captchaImage case final bytes?) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.memory(
                    bytes,
                    height: 44,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: TextField(
                  key: const ValueKey('fanqie-sms-captcha'),
                  controller: _captcha,
                  enabled: !_busy,
                  textInputAction: TextInputAction.done,
                  maxLength: 64,
                  decoration: const InputDecoration(
                    labelText: '图形验证码',
                    hintText: '按图片输入字符',
                    counterText: '',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
            ],
          ),
        ],
        if (widget.onLoginWithOptions != null) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Checkbox(
                value: _loginOnly,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _loginOnly = value ?? false),
              ),
              Expanded(
                child: AppText('仅登录已有账号（不自动注册新账号）', style: hint),
              ),
            ],
          ),
        ],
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
          if ((_needsSecondaryVerify || _rateLimited) &&
              widget.onOpenWebLogin != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: GlassTextButton(
                key: const ValueKey('fanqie-sms-open-web-login'),
                onPressed: _busy ? null : widget.onOpenWebLogin,
                child: AppText(
                  _needsSecondaryVerify ? '打开官方网页完成验证' : '改用官方网页登录',
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }
}
