part of 'reader_appearance_sheet.dart';

extension _ReaderAppearanceControls on _ReaderAppearanceSheetState {
  Widget _autoTurn() => _adjustment(
    ReaderSettingsNavRow(
      key: const ValueKey('reader-auto-turn'),
      label: widget.autoTurnActive ? '停止自动翻页' : '自动翻页',
      icon: widget.autoTurnActive
          ? LucideIcons.circle_pause
          : LucideIcons.circle_play,
      onTap: widget.onAutoTurn == null ? null : () => _close(widget.onAutoTurn),
    ),
  );

  Widget _spacingRow() => ReaderSettingsRow(
    label: '间距',
    child: ReaderSettingsChipRow(
      children: [
        for (final option in const [
          ('compact', '紧凑', 1.5, 6.0, 12.0, 8.0),
          ('standard', '标准', 1.8, 12.0, 20.0, 16.0),
          ('loose', '宽松', 2.1, 20.0, 32.0, 28.0),
        ])
          ReaderSettingsChip(
            key: ValueKey('reader-spacing-${option.$1}'),
            label: option.$2,
            selected:
                (value.lineHeight - option.$3).abs() < .001 &&
                (value.paragraphSpacing - option.$4).abs() < .001 &&
                (value.horizontalPadding - option.$5).abs() < .001 &&
                (value.verticalPadding - option.$6).abs() < .001,
            onTap: () => _apply(
              value.copyWith(
                lineHeight: option.$3,
                paragraphSpacing: option.$4,
                horizontalPadding: option.$5,
                verticalPadding: option.$6,
              ),
            ),
          ),
      ],
    ),
  );

  Widget _fontSizeStepper(ReaderThemePreset preset) {
    final idx = ReaderPreferences.fontSizeIndex(value.fontSize);
    final canDecrease = idx > 0;
    final canIncrease = idx < ReaderPreferences.fontSizes.length - 1;
    final eink = preset.isEink;
    final dividerColor = eink ? Colors.black : preset.borderColor;
    final borderSide = BorderSide(color: dividerColor, width: eink ? 1 : 0.6);

    void step(int delta) {
      final nextIndex = (idx + delta).clamp(
        0,
        ReaderPreferences.fontSizes.length - 1,
      );
      _apply(value.copyWith(fontSize: ReaderPreferences.fontSizeAt(nextIndex)));
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Material(
        color: eink ? Colors.white : preset.fieldColor,
        shape: AppleBooksShape.superellipse(12, side: borderSide),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  enabled: canDecrease,
                  label: '减小字号',
                  child: InkWell(
                    key: const ValueKey('reader-font-decrease'),
                    onTap: canDecrease ? () => step(-1) : null,
                    child: Center(
                      child: Text(
                        'A−',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: canDecrease
                              ? preset.textColor
                              : preset.mutedTextColor.withValues(alpha: 0.4),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              VerticalDivider(
                width: eink ? 1 : 0.6,
                thickness: eink ? 1 : 0.6,
                color: dividerColor,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  '${value.fontSize.round()} pt',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: preset.textColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              VerticalDivider(
                width: eink ? 1 : 0.6,
                thickness: eink ? 1 : 0.6,
                color: dividerColor,
              ),
              Expanded(
                child: Semantics(
                  button: true,
                  enabled: canIncrease,
                  label: '增大字号',
                  child: InkWell(
                    key: const ValueKey('reader-font-increase'),
                    onTap: canIncrease ? () => step(1) : null,
                    child: Center(
                      child: Text(
                        'A+',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: canIncrease
                              ? preset.textColor
                              : preset.mutedTextColor.withValues(alpha: 0.4),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _backgroundChoices() {
    final preset = _displayPreset;
    final eink = preset.isEink;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 10.0;
          final columns = constraints.maxWidth >= 440 ? 6 : 3;
          final cardWidth =
              (constraints.maxWidth - spacing * (columns - 1)) / columns;
          return Wrap(
            spacing: spacing,
            runSpacing: 12,
            children: [
              for (final choice in ReaderThemePreset.values)
                _buildThemeCard(
                  choice: choice,
                  preset: preset,
                  eink: eink,
                  width: cardWidth,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildThemeCard({
    required ReaderThemePreset choice,
    required ReaderThemePreset preset,
    required bool eink,
    required double width,
  }) {
    final selected =
        choice == _displayPreset &&
        (_backgroundLocked || value.customBackgroundColor == null);
    final ringColor = eink ? Colors.black : preset.accentColor;
    final borderSide = selected
        ? BorderSide(color: ringColor, width: 2.2)
        : BorderSide(
            color: eink ? Colors.black : choice.borderColor,
            width: eink ? 1.0 : 0.8,
          );
    final card = SizedBox(
      width: width,
      child: Semantics(
        selected: selected,
        button: true,
        enabled: !_backgroundLocked,
        label: '${choice.label}阅读背景',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('reader-theme-${choice.name}'),
            customBorder: AppleBooksShape.superellipse(14),
            onTap: _backgroundLocked
                ? null
                : () => _apply(
                    value.copyWith(
                      themePreset: choice,
                      clearCustomBackground: true,
                    ),
                  ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  height: 56,
                  width: double.infinity,
                  decoration: ShapeDecoration(
                    color: choice.backgroundColor,
                    shape: AppleBooksShape.superellipse(14, side: borderSide),
                  ),
                  child: Stack(
                    children: [
                      Center(
                        child: Text(
                          'Aa',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.4,
                            color: choice.textColor,
                          ),
                        ),
                      ),
                      if (selected)
                        Positioned(
                          top: 6,
                          right: 6,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              color: ringColor,
                              shape: AppleBooksShape.superellipse(
                                AppleBooksShape.pillRadius,
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(2.5),
                              child: Icon(
                                _backgroundLocked
                                    ? CupertinoIcons.lock_fill
                                    : CupertinoIcons.checkmark,
                                size: 10,
                                color: eink
                                    ? Colors.white
                                    : preset.isDark
                                    ? Colors.black
                                    : Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  choice.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected
                        ? (eink ? Colors.black : preset.accentColor)
                        : preset.mutedTextColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (_backgroundLocked && !selected && !eink) {
      return Opacity(opacity: 0.48, child: card);
    }
    return card;
  }
}
