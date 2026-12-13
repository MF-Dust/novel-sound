import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/linux_platform.dart' show isLinuxDesktop;
import '../services/reader_device.dart';
import '../services/reader_preferences.dart';
import '../widgets/home/home_design.dart';
import '../widgets/reader/reader_tap_zone_sheet.dart';
import '../widgets/reader/reader_theme.dart';
import '../widgets/reader/reader_value_slider.dart';
import '../widgets/reader/settings/reader_font_picker_sheet.dart';
import '../widgets/reader/settings/reader_settings_widgets.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

part 'reader_preferences_controls.dart';

class ReaderPreferencesPage extends StatefulWidget {
  const ReaderPreferencesPage({super.key});

  @override
  State<ReaderPreferencesPage> createState() => _ReaderPreferencesPageState();
}

class _ReaderPreferencesPageState extends State<ReaderPreferencesPage>
    with WidgetsBindingObserver {
  ReaderPreferences _value = const ReaderPreferences();
  final ReaderDevice _device = ReaderDevice();
  final _brightnessListenable = ValueNotifier<ReaderDeviceStatus?>(null);
  bool _deviceAvailable = false;
  StreamSubscription<ReaderDeviceStatus>? _deviceSubscription;
  int _deviceGeneration = 0;
  bool _appActive = true;
  Timer? _saveTimer;
  bool _loading = true;
  bool _loadFailed = false;
  bool _dirty = false;
  bool _saveFailed = false;
  String? _fontFamily;
  int _fontGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final value = await ReaderPreferences.load();
      String? fontFamily;
      if (value.fontPath.isNotEmpty) {
        try {
          fontFamily = await ReaderFonts.load(value.fontPath);
        } catch (_) {
          // A missing or stale imported font must not block the settings page.
          // The preview falls back to the app font until another font is picked.
        }
      }
      if (!mounted) return;
      setState(() {
        _value = value;
        _fontFamily = fontFamily;
        _loadFailed = false;
      });
      await _startDevice();
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _startDevice() async {
    if (!_appActive) return;
    final generation = ++_deviceGeneration;
    final status = await _device.start(
      followSystem: _value.followSystemBrightness,
      brightness: _value.brightness,
    );
    if (!mounted || !_appActive || generation != _deviceGeneration) return;
    setState(() => _deviceAvailable = status != null && !isLinuxDesktop);
    _brightnessListenable.value = status;
    if (status != null) {
      _deviceSubscription ??= _device.changes.listen((status) {
        if (mounted && _appActive) _brightnessListenable.value = status;
      }, onError: (Object _) {});
    }
    await _device.keepScreenOn(_value.keepScreenOn);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appActive = state == AppLifecycleState.resumed;
    if (_appActive) {
      if (!_loading && !_loadFailed) unawaited(_startDevice());
    } else {
      ++_deviceGeneration;
      unawaited(_save());
      unawaited(_device.keepScreenOn(false));
      unawaited(_device.suspend());
    }
  }

  void _apply(ReaderPreferences Function(ReaderPreferences) change) {
    if (!mounted || _loading || _loadFailed) return;
    final previous = _value;
    final next = change(_value).normalized();
    setState(() => _value = next);
    _dirty = true;
    _saveFailed = false;
    if (previous.brightness != next.brightness ||
        previous.followSystemBrightness != next.followSystemBrightness) {
      unawaited(
        _device
            .setBrightness(
              followSystem: next.followSystemBrightness,
              brightness: next.brightness,
            )
            .then((applied) {
              if (!applied && mounted && !isLinuxDesktop) {
                _showMessage('暂时无法调整亮度，请重新进入本页');
              }
            }),
      );
    }
    if (previous.keepScreenOn != next.keepScreenOn) {
      unawaited(_device.keepScreenOn(next.keepScreenOn));
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 220), _save);
  }

  Future<void> _save() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!_dirty) return;
    final snapshot = _value;
    _dirty = false;
    try {
      await snapshot.save();
    } catch (_) {
      _dirty = true;
      if (mounted && !_saveFailed) {
        _saveFailed = true;
        _showMessage('阅读设置保存失败，请稍后再修改一次');
      }
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickFont() async {
    final selection = await showReaderFontPicker(
      context: context,
      preset: _value.themePreset,
      currentPath: _value.fontPath,
      currentName: _value.fontName,
      onPickFont: _device.pickFont,
      currentBuiltinSerif: _value.builtinSerifFont,
    );
    if (selection == null || !mounted) return;
    final generation = ++_fontGeneration;
    if (selection.builtinSerif) {
      setState(() => _fontFamily = null);
      _apply(
        (value) =>
            value.copyWith(fontPath: '', fontName: '', builtinSerifFont: true),
      );
      return;
    }
    if (selection.path.isNotEmpty) {
      try {
        final family = await ReaderFonts.load(selection.path);
        if (!mounted || generation != _fontGeneration) return;
        setState(() => _fontFamily = family);
      } on ReaderFontLimitException {
        _showMessage('已导入字体过多，重启应用后可继续更换字体');
        return;
      } catch (_) {
        _showMessage('字体无法读取，请选择有效的 TTF、OTF 或 TTC 文件');
        return;
      }
    } else {
      setState(() => _fontFamily = null);
    }
    _apply(
      (value) => value.copyWith(
        fontPath: selection.path,
        fontName: selection.name,
        builtinSerifFont: false,
      ),
    );
  }

  Future<void> _editTapZones() async {
    final zones = await showReaderTapZoneEditor(
      context: context,
      initialZones: _value.tapZones,
      preset: _value.themePreset,
    );
    if (zones != null && mounted) {
      _apply((value) => value.copyWith(tapZones: zones));
    }
  }

  Future<void> _editCustomBackground() async {
    if (_backgroundLocked) return;
    var hex = _paperHex;
    final formKey = GlobalKey<FormState>();
    final result = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('自定义纸色'),
        scrollable: true,
        content: Form(
          key: formKey,
          child: TextFormField(
            initialValue: hex,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[#0-9a-fA-F]')),
              LengthLimitingTextInputFormatter(7),
            ],
            onChanged: (value) => hex = value,
            validator: (value) =>
                RegExp(r'^#?[0-9a-fA-F]{6}$').hasMatch(value ?? '')
                ? null
                : '请输入 6 位颜色值，例如 #F3E4C2',
            decoration: const InputDecoration(
              labelText: 'HEX',
              hintText: '#F3E4C2',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState?.validate() != true) return;
              final raw = hex.replaceFirst('#', '');
              Navigator.pop(context, int.parse('FF$raw', radix: 16));
            },
            child: const Text('使用'),
          ),
        ],
      ),
    );
    if (result != null && mounted) {
      _apply(
        (preferences) => preferences.copyWith(customBackgroundColor: result),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ++_fontGeneration;
    ++_deviceGeneration;
    _saveTimer?.cancel();
    unawaited(_save());
    unawaited(_deviceSubscription?.cancel());
    unawaited(_device.keepScreenOn(false));
    unawaited(_device.close());
    _brightnessListenable.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ArchiveFeaturePage(
      title: '小说阅读器',
      code: 'READING / APPEARANCE',
      child: ReaderSettingsTheme(
        preset: _settingsPreset,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _loadFailed
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('阅读设置读取失败'),
                    TextButton(
                      onPressed: () {
                        setState(() => _loading = true);
                        unawaited(_load());
                      },
                      child: const Text('重试'),
                    ),
                  ],
                ),
              )
            : _buildPage(context),
      ),
    );
  }

  Widget _buildPage(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          key: const PageStorageKey('reader-preferences-page'),
          padding: featurePadding(context),
          children: [
            _card([
              _heading('阅读外观', '纸色、翻页与字体', icon: LucideIcons.book_open),
              _choiceRow(
                label: '外观',
                choices: [
                  for (final mode in ReaderAppearanceMode.values)
                    _Choice(mode.label, _value.appearanceMode == mode),
                ],
                onSelected: (i) => _apply(
                  (value) => value.copyWith(
                    appearanceMode: ReaderAppearanceMode.values[i],
                  ),
                ),
              ),
              _themeChoices(),
              _readingPreview(),
              if (_backgroundLocked)
                const ReaderSettingsSectionHeader(title: '全局显示模式已接管阅读纸色'),
              if (_value.customBackgroundColor != null)
                _navRow(
                  label: '恢复预设纸色',
                  onTap: () => _apply(
                    (value) => value.copyWith(clearCustomBackground: true),
                  ),
                ),
              _choiceRow(
                label: '阅读方式',
                choices: [
                  _Choice('垂直滚动', _value.pageMode == ReaderPageMode.scroll),
                  _Choice('左右翻页', _value.pageMode == ReaderPageMode.paged),
                ],
                onSelected: (index) => _apply(
                  (value) => value.copyWith(
                    pageMode: index == 0
                        ? ReaderPageMode.scroll
                        : ReaderPageMode.paged,
                  ),
                ),
              ),
              _navRow(
                label: '自定义纸色',
                value: _paperHex,
                leading: _paperSwatch,
                enabled: !_backgroundLocked,
                onTap: _editCustomBackground,
              ),
              if (_value.pageMode == ReaderPageMode.paged)
                _choiceRow(
                  label: '翻页动画',
                  choices: [
                    _Choice(
                      '滑动',
                      _value.pageTurnStyle == ReaderPageTurnStyle.slide,
                    ),
                    _Choice(
                      '覆盖',
                      _value.pageTurnStyle == ReaderPageTurnStyle.cover,
                    ),
                    _Choice(
                      '卷页',
                      _value.pageTurnStyle == ReaderPageTurnStyle.curl,
                    ),
                    _Choice(
                      '无动画',
                      _value.pageTurnStyle == ReaderPageTurnStyle.none,
                    ),
                    _Choice(
                      '快速淡入淡出',
                      _value.pageTurnStyle == ReaderPageTurnStyle.fastFade,
                    ),
                  ],
                  onSelected: (index) => _apply(
                    (value) => value.copyWith(
                      pageTurnStyle: ReaderPageTurnStyle.values.firstWhere(
                        (style) => switch (index) {
                          0 => style == ReaderPageTurnStyle.slide,
                          1 => style == ReaderPageTurnStyle.cover,
                          2 => style == ReaderPageTurnStyle.curl,
                          4 => style == ReaderPageTurnStyle.fastFade,
                          _ => style == ReaderPageTurnStyle.none,
                        },
                      ),
                      instantSwipeTurn: false,
                    ),
                  ),
                ),
              if (_value.pageMode == ReaderPageMode.paged)
                _choiceRow(
                  label: '页面分栏',
                  choices: [
                    _Choice('自动', _value.columnMode == ReaderColumnMode.auto),
                    _Choice('单栏', _value.columnMode == ReaderColumnMode.single),
                    _Choice('双栏', _value.columnMode == ReaderColumnMode.dual),
                  ],
                  onSelected: (index) => _apply(
                    (value) => value.copyWith(
                      columnMode: ReaderColumnMode.values[index],
                    ),
                  ),
                ),
              _navRow(label: '字体', value: _fontLabel, onTap: _pickFont),
              _switchRow(
                '段首缩进',
                _value.firstLineIndent,
                (enabled) =>
                    _apply((value) => value.copyWith(firstLineIndent: enabled)),
              ),
              _switchRow(
                '两端对齐',
                _value.justifyText,
                (enabled) =>
                    _apply((value) => value.copyWith(justifyText: enabled)),
              ),
              if (_value.pageMode == ReaderPageMode.scroll)
                _choiceRow(
                  label: '滚动跨章',
                  choices: [
                    _Choice(
                      '分割线拼接',
                      _value.scrollChapterMode ==
                          ReaderScrollChapterMode.joined,
                    ),
                    _Choice(
                      '直接切换',
                      _value.scrollChapterMode ==
                          ReaderScrollChapterMode.replace,
                    ),
                  ],
                  onSelected: (index) => _apply(
                    (value) => value.copyWith(
                      scrollChapterMode: index == 0
                          ? ReaderScrollChapterMode.joined
                          : ReaderScrollChapterMode.replace,
                    ),
                  ),
                ),
              _switchRow(
                '连续阅读',
                _value.continuousReading,
                (enabled) => _apply(
                  (value) => value.copyWith(continuousReading: enabled),
                ),
              ),
            ]),
            const SizedBox(height: 14),
            _card([
              _heading('本机显示', '只保存在这台设备上', icon: LucideIcons.smartphone),
              ValueListenableBuilder<ReaderDeviceStatus?>(
                valueListenable: _brightnessListenable,
                builder: (context, status, _) => Column(
                  children: [
                    _sliderRow(
                      label: '阅读亮度',
                      value: _value.followSystemBrightness
                          ? status?.systemBrightness ?? _value.brightness
                          : _value.brightness,
                      min: 0.02,
                      max: 1,
                      divisions: 49,
                      format: (value) => '${(value * 100).round()}%',
                      onChanged: _deviceAvailable
                          ? (value) => _apply(
                              (preferences) => preferences.copyWith(
                                brightness: value,
                                followSystemBrightness: false,
                              ),
                            )
                          : null,
                    ),
                    if (!_loading && !_deviceAvailable)
                      const ReaderSettingsRow(
                        label: '设备亮度',
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            '当前平台不可用',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              _switchRow(
                '跟随系统亮度',
                _value.followSystemBrightness,
                _deviceAvailable
                    ? (enabled) => _apply(
                        (value) =>
                            value.copyWith(followSystemBrightness: enabled),
                      )
                    : null,
              ),
              _switchRow(
                '阅读时保持屏幕常亮',
                _value.keepScreenOn,
                (enabled) =>
                    _apply((value) => value.copyWith(keepScreenOn: enabled)),
              ),
              _switchRow(
                '系统状态栏',
                _value.showSystemStatusBar,
                (enabled) => _apply(
                  (value) => value.copyWith(showSystemStatusBar: enabled),
                ),
              ),
              _switchRow(
                '底部导航栏',
                _value.showSystemNavigationBar,
                (enabled) => _apply(
                  (value) => value.copyWith(showSystemNavigationBar: enabled),
                ),
              ),
            ]),
            const SizedBox(height: 14),
            _card([
              _heading(
                '版面与操作',
                '字号、间距和翻页手势',
                icon: LucideIcons.sliders_horizontal,
              ),
              _sliderRow(
                label: '字号',
                // 官方滑条走档位表下标（每格一档），存盘仍是字号本身。
                value: _value.fontStep.toDouble(),
                min: 0,
                max: (ReaderPreferences.fontSizes.length - 1).toDouble(),
                divisions: ReaderPreferences.fontSizes.length - 1,
                format: (value) => '${_value.sizeAt(value.round()).round()}',
                onChanged: (value) => _apply(
                  (preferences) => preferences.copyWith(
                    fontSize: _value.sizeAt(value.round()),
                  ),
                ),
              ),
              _choiceRow(
                label: '字重',
                choices: [
                  for (final entry in const {
                    300: '细',
                    400: '常规',
                    500: '中等',
                    600: '粗',
                    700: '加粗',
                  }.entries)
                    _Choice(entry.value, _value.fontWeight == entry.key),
                ],
                onSelected: (index) => _apply(
                  (value) => value.copyWith(
                    fontWeight: const [300, 400, 500, 600, 700][index],
                  ),
                ),
              ),
              _switchRow(
                '自动中文行高',
                _value.autoLineHeightCurve,
                (enabled) =>
                    _apply((v) => v.copyWith(autoLineHeightCurve: enabled)),
              ),
              _switchRow(
                '经典底栏',
                _value.useClassicBottomBar,
                (enabled) =>
                    _apply((v) => v.copyWith(useClassicBottomBar: enabled)),
              ),
              _sliderRow(
                label: '行间距',
                value: _value.effectiveLineHeight,
                min: 1.2,
                max: 2.4,
                divisions: 12,
                format: (value) => value.toStringAsFixed(1),
                onChanged: (value) => _apply(
                  (preferences) => preferences.copyWith(lineHeight: value),
                ),
              ),
              _sliderRow(
                label: '段距',
                value: _value.paragraphSpacing,
                min: 0,
                max: 32,
                divisions: 16,
                format: (value) => value.round().toString(),
                onChanged: (value) => _apply(
                  (preferences) =>
                      preferences.copyWith(paragraphSpacing: value),
                ),
              ),
              _sliderRow(
                label: '字距',
                value: _value.letterSpacing,
                min: -0.5,
                max: 3,
                divisions: 35,
                format: (value) => value.toStringAsFixed(1),
                onChanged: (value) => _apply(
                  (preferences) => preferences.copyWith(letterSpacing: value),
                ),
              ),
              _sliderRow(
                label: '左右边距',
                value: _value.horizontalPadding,
                min: 8,
                max: 48,
                divisions: 20,
                format: (value) => value.round().toString(),
                onChanged: (value) => _apply(
                  (preferences) =>
                      preferences.copyWith(horizontalPadding: value),
                ),
              ),
              _sliderRow(
                label: '上下边距',
                value: _value.verticalPadding,
                min: 0,
                max: 64,
                divisions: 16,
                format: (value) => value.round().toString(),
                onChanged: (value) => _apply(
                  (preferences) => preferences.copyWith(verticalPadding: value),
                ),
              ),
              _stepperRow(
                label: '标题字号',
                value: _value.titleSize.round(),
                min: ReaderPreferences.minTitleSize.round(),
                max: ReaderPreferences.maxTitleSize.round(),
                onChanged: (value) => _apply(
                  (preferences) =>
                      preferences.copyWith(titleSize: value.toDouble()),
                ),
              ),
              _choiceRow(
                label: '章名对齐',
                choices: [
                  _Choice(
                    '靠左',
                    _value.titleAlignment == ReaderTitleAlignment.start,
                  ),
                  _Choice(
                    '居中',
                    _value.titleAlignment == ReaderTitleAlignment.center,
                  ),
                ],
                onSelected: (index) => _apply(
                  (value) => value.copyWith(
                    titleAlignment: index == 0
                        ? ReaderTitleAlignment.start
                        : ReaderTitleAlignment.center,
                  ),
                ),
              ),
              _stepperRow(
                label: '自动翻页间隔',
                value: _value.autoTurnSeconds,
                suffix: '秒',
                min: 3,
                max: 60,
                onChanged: (value) => _apply(
                  (preferences) => preferences.copyWith(autoTurnSeconds: value),
                ),
              ),
              _switchRow(
                '音量键翻页',
                _value.volumeKeyTurn,
                (enabled) =>
                    _apply((value) => value.copyWith(volumeKeyTurn: enabled)),
              ),
              _choiceRow(
                label: '阅读信息',
                choices: [
                  _Choice(
                    '隐藏',
                    _value.readingInfoMode == ReaderInfoMode.hidden,
                  ),
                  _Choice(
                    '简洁',
                    _value.readingInfoMode == ReaderInfoMode.compact,
                  ),
                  _Choice(
                    '详细',
                    _value.readingInfoMode == ReaderInfoMode.detailed,
                  ),
                ],
                onSelected: (index) => _apply(
                  (value) => value.copyWith(
                    readingInfoMode: ReaderInfoMode.values[index],
                  ),
                ),
              ),
              _switchRow(
                '显示段评',
                _value.showParagraphBubbles,
                (enabled) => _apply(
                  (value) => value.copyWith(showParagraphBubbles: enabled),
                ),
              ),
              _navRow(label: '点击区域', onTap: _editTapZones),
            ]),
          ],
        ),
      ),
    );
  }

  String get _fontLabel {
    if (_value.builtinSerifFont) return '宋体';
    if (_value.fontName.isNotEmpty) return _value.fontName;
    return '系统字体';
  }

  String get _paperHex {
    final color = _backgroundLocked
        ? _selectedPreset.backgroundColor.toARGB32()
        : _value.customBackgroundColor ??
              _value.themePreset.backgroundColor.toARGB32();
    return '#${color.toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  Widget get _paperSwatch => Container(
    width: 20,
    height: 20,
    decoration: BoxDecoration(
      color: _backgroundLocked
          ? _selectedPreset.backgroundColor
          : _value.effectiveBackgroundColor,
      borderRadius: BorderRadius.circular(4),
      border: Border.all(color: _settingsPreset.borderColor),
    ),
  );

  ReaderThemePreset get _settingsPreset {
    final palette = HomePalette.of(context);
    if (palette.eink) return ReaderThemePreset.eink;
    return palette.dark ? ReaderThemePreset.dark : ReaderThemePreset.light;
  }

  bool get _backgroundLocked {
    final palette = HomePalette.of(context);
    return palette.eink || (palette.dark && palette.oled);
  }

  ReaderThemePreset get _selectedPreset =>
      _backgroundLocked ? _settingsPreset : _value.themePreset;
}

class _Choice {
  const _Choice(this.label, this.selected);

  final String label;
  final bool selected;
}
