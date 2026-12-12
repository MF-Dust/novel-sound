part of 'reader_preferences_page.dart';

extension _ReaderPreferencesControls on _ReaderPreferencesPageState {
  Widget _card(List<Widget> children) => SurfacePanel(
    ink: true,
    padding: const EdgeInsets.symmetric(vertical: 6),
    radius: 16,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

  Widget _heading(String title, String subtitle, {required IconData icon}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
        child: Row(
          children: [
            Icon(icon, size: 19, color: _settingsPreset.accentColor),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _themeChoices() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
    child: LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 8.0;
        final scale = MediaQuery.textScalerOf(context).scale(11) / 11;
        final columns = (6 / scale).floor().clamp(2, 6);
        final width =
            (constraints.maxWidth - spacing * (columns - 1)) / columns;
        return Wrap(
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final preset in ReaderThemePreset.values)
              Semantics(
                button: !_backgroundLocked,
                enabled: !_backgroundLocked,
                selected:
                    (_backgroundLocked ||
                        _value.customBackgroundColor == null) &&
                    _selectedPreset == preset,
                label: '${preset.label}阅读背景',
                child: InkWell(
                  onTap: _backgroundLocked
                      ? null
                      : () => _apply(
                          (value) => value.copyWith(
                            themePreset: preset,
                            clearCustomBackground: true,
                          ),
                        ),
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    width: width,
                    height: 44,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: preset.backgroundColor,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color:
                              (_backgroundLocked ||
                                      _value.customBackgroundColor == null) &&
                                  _selectedPreset == preset
                              ? preset.accentColor
                              : preset.borderColor,
                          width:
                              (_backgroundLocked ||
                                      _value.customBackgroundColor == null) &&
                                  _selectedPreset == preset
                              ? 1.5
                              : 0.8,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          preset.label,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: preset.textColor,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );

  Widget _readingPreview() {
    final preset = _backgroundLocked ? _settingsPreset : _value.themePreset;
    final background = _backgroundLocked
        ? preset.backgroundColor
        : _value.effectiveBackgroundColor;
    final text = _backgroundLocked
        ? preset.textColor
        : _value.effectiveTextColor;
    final fontFamily = _value.builtinSerifFont ? 'Home Serif' : _fontFamily;
    final fontName = _value.builtinSerifFont
        ? '宋体'
        : _value.fontName.isNotEmpty
        ? _value.fontName
        : '系统字体';
    final titleAlign = _value.titleAlignment == ReaderTitleAlignment.center
        ? TextAlign.center
        : TextAlign.start;
    final bodyAlign = _value.justifyText ? TextAlign.justify : TextAlign.start;
    final indent = _value.firstLineIndent ? '\u3000\u3000' : '';
    final fontWeight = FontWeight.values[_value.fontWeight ~/ 100 - 1];
    final backgroundName =
        _value.customBackgroundColor != null &&
            !_backgroundLocked &&
            !preset.isEink &&
            !preset.isOled
        ? '自定义背景'
        : '${preset.label}背景';
    final semantics = [
      '阅读效果预览',
      backgroundName,
      fontName,
      '${_value.fontSize.round()}号字',
      _value.firstLineIndent ? '段首缩进' : '无段首缩进',
      _value.justifyText ? '两端对齐' : '左对齐',
    ].join('，');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Semantics(
        container: true,
        label: semantics,
        child: ExcludeSemantics(
          child: Container(
            key: const ValueKey('reader-preview-paper'),
            constraints: const BoxConstraints(minHeight: 132),
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: text.withValues(alpha: 0.14)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '效果预览',
                        style: TextStyle(
                          color: text.withValues(alpha: 0.64),
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ),
                    Icon(
                      LucideIcons.eye,
                      size: 13,
                      color: text.withValues(alpha: 0.5),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  '第一章 风从纸页间来',
                  key: const ValueKey('reader-preview-title'),
                  textAlign: titleAlign,
                  style: TextStyle(
                    color: text,
                    fontFamily: fontFamily,
                    fontSize: _value.titleSize,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '$indent山雨初歇，窗外的光落在书页上。',
                  key: const ValueKey('reader-preview-body'),
                  textAlign: bodyAlign,
                  style: TextStyle(
                    color: text,
                    fontFamily: fontFamily,
                    fontSize: _value.fontSize,
                    fontWeight: fontWeight,
                    height: _value.lineHeight,
                    letterSpacing: _value.letterSpacing,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _choiceRow({
    required String label,
    required List<_Choice> choices,
    required ValueChanged<int> onSelected,
  }) => ReaderSettingsRow(
    label: label,
    child: ReaderSettingsChipRow(
      children: [
        for (var index = 0; index < choices.length; index++)
          ReaderSettingsChip(
            key: ValueKey('reader-pref-${label.hashCode}-$index'),
            label: choices[index].label,
            selected: choices[index].selected,
            onTap: () => onSelected(index),
          ),
      ],
    ),
  );

  Widget _switchRow(String label, bool value, ValueChanged<bool>? onChanged) =>
      onChanged == null
      ? ReaderSettingsRow(
          label: label,
          child: const Align(
            alignment: Alignment.centerRight,
            child: Text('当前平台不可用', style: TextStyle(fontSize: 12)),
          ),
        )
      : ReaderSettingsSwitchRow(
          key: ValueKey('reader-pref-switch-${label.hashCode}'),
          label: label,
          value: value,
          onChanged: onChanged,
        );

  Widget _sliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String Function(double) format,
    required ValueChanged<double>? onChanged,
  }) => ReaderSettingsRow(
    label: label,
    child: ReaderValueSlider(
      sliderKey: ValueKey('reader-pref-slider-${label.hashCode}'),
      label: label,
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      format: format,
      onCommitted: onChanged,
      inline: true,
      leading: const SizedBox.shrink(),
      preset: _settingsPreset,
    ),
  );

  Widget _stepperRow({
    required String label,
    required int value,
    required int min,
    required int max,
    required ValueChanged<int> onChanged,
    String suffix = '',
  }) => ReaderSettingsRow(
    label: label,
    child: ReaderSettingsStepper(
      value: '$value$suffix',
      decreaseTooltip: '减小$label',
      increaseTooltip: '增大$label',
      onDecrease: value > min ? () => onChanged(value - 1) : null,
      onIncrease: value < max ? () => onChanged(value + 1) : null,
    ),
  );

  Widget _navRow({
    required String label,
    String? value,
    required VoidCallback onTap,
    Widget? leading,
    bool enabled = true,
  }) => InkWell(
    onTap: enabled ? onTap : null,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          if (leading != null) ...[leading, const SizedBox(width: 10)],
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: enabled ? null : Theme.of(context).disabledColor,
              ),
            ),
          ),
          if (value != null) ...[
            Flexible(
              child: Text(
                value,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Icon(
            LucideIcons.chevron_right,
            size: 18,
            color: enabled ? null : Theme.of(context).disabledColor,
          ),
        ],
      ),
    ),
  );
}
