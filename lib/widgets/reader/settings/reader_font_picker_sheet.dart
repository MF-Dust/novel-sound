import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../services/online_font_store.dart';
import '../../../services/reader_device.dart';
import '../../../services/reader_preferences.dart';
import '../reader_theme.dart';
import 'reader_settings_widgets.dart';

/// 字体选择结果。内置宋体不是导入文件，因此由 [builtinSerif] 明确区分，
/// 避免用空路径或显示名称猜测字体来源。
typedef ReaderFontSelection = ({String path, String name, bool builtinSerif});

/// 小号字体选择器：系统字体 / 内置宋体 / 导入字体。
Future<ReaderFontSelection?> showReaderFontPicker({
  required BuildContext context,
  required ReaderThemePreset preset,
  required String currentPath,
  required String currentName,
  required Future<ReaderFont?> Function() onPickFont,
  required bool currentBuiltinSerif,
}) {
  return showModalBottomSheet<ReaderFontSelection>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => _ReaderFontPickerSheet(
      preset: preset,
      currentPath: currentPath,
      currentName: currentName,
      onPickFont: onPickFont,
      currentBuiltinSerif: currentBuiltinSerif,
    ),
  );
}

class _ReaderFontPickerSheet extends StatefulWidget {
  const _ReaderFontPickerSheet({
    required this.preset,
    required this.currentPath,
    required this.currentName,
    required this.onPickFont,
    required this.currentBuiltinSerif,
  });

  final ReaderThemePreset preset;
  final String currentPath;
  final String currentName;
  final Future<ReaderFont?> Function() onPickFont;
  final bool currentBuiltinSerif;

  @override
  State<_ReaderFontPickerSheet> createState() => _ReaderFontPickerSheetState();
}

class _ReaderFontPickerSheetState extends State<_ReaderFontPickerSheet> {
  bool _importing = false;
  String? _error;

  /// 官方字体包（`/api/v1/fonts`）。null 表示还没加载完。
  List<OnlineFont>? _onlineFonts;
  bool _onlineFailed = false;
  /// 正在下载的字体 id，用于按钮态与防止重复点击。
  int? _downloadingId;

  @override
  void initState() {
    super.initState();
    _loadOnlineFonts();
  }

  Future<void> _loadOnlineFonts() async {
    final fonts = await OnlineFontStore.instance.loadCatalog();
    if (!mounted) return;
    setState(() {
      _onlineFonts = fonts;
      _onlineFailed = fonts.isEmpty;
    });
  }

  /// 下载（或复用已缓存的）官方字体，然后把本地路径交给调用方。
  Future<void> _pickOnline(OnlineFont font) async {
    if (_downloadingId != null) return;
    setState(() {
      _downloadingId = font.id;
      _error = null;
    });
    try {
      final path = await OnlineFontStore.instance.ensure(font);
      if (!mounted) return;
      Navigator.pop(context, (
        path: path,
        name: font.title,
        builtinSerif: false,
      ));
    } on OnlineFontException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) {
        setState(() => _error = '字体下载失败，请检查网络后重试');
      }
    } finally {
      if (mounted) setState(() => _downloadingId = null);
    }
  }

  Future<void> _import() async {
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      final font = await widget.onPickFont();
      if (!mounted || font == null) return;
      Navigator.pop(context, (
        path: font.path,
        name: font.name,
        builtinSerif: false,
      ));
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _error = error is PlatformException
            ? error.message ?? '字体导入失败，请重新选择'
            : '无法载入字体，请选择有效的 TTF、OTF 或 TTC 文件',
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preset = widget.preset;
    final hasCustom = widget.currentPath.isNotEmpty;
    final builtinSelected = widget.currentBuiltinSerif && !hasCustom;
    return ReaderSettingsSheetFrame(
      preset: widget.preset,
      title: '字体',
      closeTooltip: '关闭字体设置',
      scrollKey: const ValueKey('reader-font-scroll'),
      maxHeightFactor: 0.5,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ReaderSettingsChip(
                key: const ValueKey('reader-font-system'),
                label: '系统字体',
                selected: !hasCustom && !builtinSelected,
                onTap: () => Navigator.pop(context, (
                  path: '',
                  name: '',
                  builtinSerif: false,
                )),
              ),
              ReaderSettingsChip(
                key: const ValueKey('reader-font-serif'),
                label: '宋体',
                selected: builtinSelected,
                onTap: () => Navigator.pop(context, (
                  path: '',
                  name: '宋体',
                  builtinSerif: true,
                )),
              ),
              ReaderSettingsChip(
                key: const ValueKey('reader-font-import'),
                label: '导入字体',
                selected: hasCustom,
                onTap: _importing ? null : _import,
              ),
            ],
          ),
        ),
        // 官方字体包：`/api/v1/fonts` 拉的列表，选中时先下载解压到本地再把
        // 路径交回去。加载失败不报错，只保留内置三项。
        if (_onlineFonts != null && _onlineFonts!.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
            child: Text(
              '官方字体',
              style: TextStyle(
                color: preset.mutedTextColor,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final font in _onlineFonts!)
                  ReaderSettingsChip(
                    key: ValueKey('reader-font-online-${font.id}'),
                    label: font.title,
                    selected:
                        hasCustom && widget.currentName == font.title,
                    onTap: _downloadingId == null
                        ? () => _pickOnline(font)
                        : null,
                  ),
              ],
            ),
          ),
        ] else if (_onlineFailed)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              '官方字体暂时不可用，可继续使用内置字体或导入本地文件',
              style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
            ),
          ),
        if (_downloadingId != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '正在下载字体…',
              style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
            ),
          ),
        if (hasCustom)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              '当前字体：${widget.currentName}',
              style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              _error!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 12,
              ),
            ),
          ),
      ],
    );
  }
}
