import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../services/audio_floating_routes.dart';
import '../services/linux_platform.dart';
import '../services/system_tts.dart';
import '../widgets/settings/settings_adaptive.dart';
import '../widgets/settings/settings_archive_page.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';

class SystemTtsSettingsPage extends StatefulWidget {
  const SystemTtsSettingsPage({super.key});

  @override
  State<SystemTtsSettingsPage> createState() => _SystemTtsSettingsPageState();
}

class _SystemTtsSettingsPageState extends State<SystemTtsSettingsPage>
    with WidgetsBindingObserver {
  List<SystemTtsEngine> _engines = const [];
  String? _defaultEngine;
  SystemTtsPreferences _prefs = const SystemTtsPreferences();
  bool _loading = true;
  bool _saving = false;
  String? _error;
  int _generation = 0;

  // Official AudioPlaySettingActivity hides the capsule.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_saving) _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final prefs = await SystemTtsPreferences.load();
      final data = await SystemTts.engines();
      if (!mounted || generation != _generation) return;
      setState(() {
        _prefs = prefs;
        _engines = data.engines;
        _defaultEngine = data.defaultEngine;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = SystemTts.errorMessage(e);
      });
    }
  }

  /// Persists [prefs]. Returns whether the write landed: a failed write must
  /// leave `_prefs` (and the controlled dropdown) on the committed value.
  Future<bool> _save(SystemTtsPreferences prefs) async {
    if (_saving) return false;
    setState(() => _saving = true);
    try {
      await prefs.save();
      if (mounted) setState(() => _prefs = prefs);
      return true;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('设置保存失败，请重试')));
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openSettings() async {
    try {
      await SystemTts.openSettings();
    } catch (e) {
      if (mounted) {
        if (isLinuxDesktop && e is PlatformException && e.code == 'TTS_ERROR') {
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('语音配置指引'),
              content: Text(SystemTts.errorMessage(e)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('知道了'),
                ),
              ],
            ),
          );
          return;
        }
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(SystemTts.errorMessage(e))));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedMissing =
        _prefs.engine != null &&
        !_engines.any((e) => e.package == _prefs.engine);
    final defaultLabel = _engines
        .where((e) => e.package == _defaultEngine)
        .firstOrNull
        ?.label;
    return SettingsArchivePage(
      title: '系统朗读',
      code: 'AUDIO / SYSTEM ENGINES',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: featurePadding(context),
                  children: [
                    const SettingsHint(
                      '从小说或本地书阅读页点“听书”即可使用。支持已安装的系统 TTS '
                      '引擎，例如 MultiTTS；音色和联网需求由引擎管理。',
                    ),
                    const SizedBox(height: 16),
                    if (_error case final error?)
                      SettingsNotice(
                        icon: CupertinoIcons.wifi_exclamationmark,
                        title: '无法读取朗读引擎',
                        message: error,
                        actionLabel: '重试',
                        onAction: _load,
                      )
                    else if (_engines.isEmpty)
                      const SettingsNotice(
                        icon: CupertinoIcons.volume_off,
                        title: '没有找到朗读引擎',
                        message: '请先安装并在引擎应用中配置中文语音。',
                      )
                    else ...[
                      SettingsCard(
                        children: [
                          if (selectedMissing)
                            const SettingsHint(
                              '之前选择的引擎已不可用，请重新选择。',
                              emphasis: true,
                            ),
                          _enginePicker(selectedMissing, defaultLabel),
                          _ratePicker(),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const SettingsHint(
                        '引擎和语速修改在关闭当前系统朗读、重新开始后生效。'
                        '部分引擎暂停后会从当前短句重读。',
                      ),
                    ],
                    const SizedBox(height: 20),
                    Center(
                      child: SettingsAction(
                        label: isLinuxDesktop ? '查看语音配置指引' : '打开系统语音设置',
                        onPressed: _openSettings,
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _enginePicker(bool selectedMissing, String? defaultLabel) {
    final missingEngine = selectedMissing ? _prefs.engine : null;
    final options = <String, String>{
      '': '系统默认${defaultLabel == null ? '' : ' · $defaultLabel'}',
      for (final engine in _engines) engine.package: engine.label,
      ?missingEngine: '已不可用 · $missingEngine',
    };
    return GlassSettingMenu<String>(
      icon: CupertinoIcons.waveform,
      label: '朗读引擎',
      value: _prefs.engine ?? '',
      options: options,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
      onChanged: _saving
          ? (_) {}
          : (value) => _save(
              SystemTtsPreferences(
                engine: value.isEmpty ? null : value,
                rate: _prefs.rate,
              ),
            ),
    );
  }

  Widget _ratePicker() {
    final rate = _prefs.rate;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: AppText(
                '语速',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            AppText(
              '${rate.toStringAsFixed(1)}×',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        GlassControls.slider(
          context,
          value: rate,
          min: .5,
          max: 3,
          divisions: 25,
          onChanged: _saving
              ? null
              : (value) => setState(() {
                  _prefs = SystemTtsPreferences(
                    engine: _prefs.engine,
                    rate: value,
                  );
                }),
          onChangeEnd: _saving
              ? null
              : (value) => _save(
                  SystemTtsPreferences(engine: _prefs.engine, rate: value),
                ),
        ),
      ],
    );
  }
}
