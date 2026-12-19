part of 'reader_appearance_sheet.dart';

extension _ReaderAppearanceControls on _ReaderAppearanceSheetState {
  /// 44dp equal-width segmented control; [id] prefixes each segment key.
  Widget _segmented({
    required String label,
    required String id,
    required List<(String, String, bool, VoidCallback?)> options,
  }) {
    final preset = _displayPreset;
    final eink = preset.isEink;
    final border = BorderSide(
      color: eink ? Colors.black : preset.borderColor,
      width: eink ? 1 : 0.6,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 6),
            child: Text(
              label,
              style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
            ),
          ),
          Material(
            color: eink ? Colors.white : preset.fieldColor,
            shape: AppleBooksShape.superellipse(12, side: border),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  for (final (name, text, selected, onTap) in options)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: selected,
                        enabled: onTap != null,
                        label: text,
                        excludeSemantics: true,
                        child: InkWell(
                          key: ValueKey('$id-$name'),
                          onTap: onTap,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: selected
                                  ? (eink
                                        ? Colors.black
                                        : preset.textColor.withValues(
                                            alpha: .12,
                                          ))
                                  : null,
                            ),
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    text,
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: eink
                                          ? (selected
                                                ? Colors.white
                                                : Colors.black)
                                          : onTap == null
                                          ? preset.mutedTextColor.withValues(
                                              alpha: .5,
                                            )
                                          : preset.textColor,
                                    ),
                                  ),
                                ),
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
        ],
      ),
    );
  }

  Widget _appearanceModeSegment() => _segmented(
    label: '外观',
    id: 'reader-appearance-mode',
    options: [
      for (final mode in ReaderAppearanceMode.values)
        (
          mode.name,
          mode.label,
          value.appearanceMode == mode,
          _backgroundLocked
              ? null
              : () => _apply(value.copyWith(appearanceMode: mode)),
        ),
    ],
  );

  Widget _pageTurnSegment() {
    final paged = value.pageMode == ReaderPageMode.paged;
    bool style(ReaderPageTurnStyle s) =>
        paged && !value.instantSwipeTurn && value.pageTurnStyle == s;
    VoidCallback pick(ReaderPageTurnStyle s) =>
        () => _apply(
          value.copyWith(
            pageMode: ReaderPageMode.paged,
            pageTurnStyle: s,
            instantSwipeTurn: false,
          ),
        );
    return _segmented(
      label: '翻页',
      id: 'reader-turn',
      options: [
        (
          'curl',
          '卷页',
          style(ReaderPageTurnStyle.curl),
          pick(ReaderPageTurnStyle.curl),
        ),
        (
          'fastFade',
          '快速淡入淡出',
          style(ReaderPageTurnStyle.fastFade),
          pick(ReaderPageTurnStyle.fastFade),
        ),
        (
          'slide',
          '滑动',
          style(ReaderPageTurnStyle.slide),
          pick(ReaderPageTurnStyle.slide),
        ),
        (
          'scroll',
          '滚动',
          value.pageMode == ReaderPageMode.scroll,
          () => _apply(value.copyWith(pageMode: ReaderPageMode.scroll)),
        ),
      ],
    );
  }

  List<Widget> _rootItems() => [
    _adjustment(
      _fontSizeStepper(_displayPreset),
      const ValueKey('reader-font-stepper'),
    ),
    if (widget.deviceAvailable) _brightnessSlider(),
    _adjustment(_appearanceModeSegment()),
    if (_backgroundLocked)
      _adjustment(
        Text(
          widget.einkOverride
              ? '全局墨水屏模式已开启，背景跟随全局设置'
              : '全局 OLED 纯黑已开启，背景跟随全局设置',
          style: TextStyle(color: _displayPreset.mutedTextColor, fontSize: 12),
        ),
      ),
    _adjustment(_backgroundChoices()),
    _adjustment(_pageTurnSegment()),
    const SizedBox(height: 4),
    _adjustment(
      ReaderSettingsNavRow(
        key: const ValueKey('reader-customize-theme'),
        label: '自定义主题',
        onTap: () => _openCategory('customize', null),
      ),
    ),
    _adjustment(
      ReaderSettingsNavRow(
        key: const ValueKey('reader-more-reading-settings'),
        label: '更多阅读设置',
        onTap: _openAllSettings,
      ),
    ),
  ];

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
    final idx = value.fontStep;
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
      _apply(value.copyWith(fontSize: value.sizeAt(nextIndex)));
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
    final darkCards = value.darkPaper || widget.oledOverride;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const spacing = 10.0;
          const columns = 3;
          final cardWidth =
              (constraints.maxWidth - spacing * (columns - 1)) / columns;
          return Wrap(
            spacing: spacing,
            runSpacing: 12,
            children: [
              for (final choice in ReaderThemeStyle.values.map(
                (s) => s.preset(darkCards),
              ))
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
    final selected = _backgroundLocked
        ? choice.style == ReaderThemeStyle.original
        : value.customBackgroundColor == null &&
              choice.style == value.themeStyle;
    final ringColor = eink ? Colors.black : preset.accentColor;
    final borderSide = selected
        ? BorderSide(color: ringColor, width: 2.2)
        : BorderSide(
            color: eink ? Colors.black : choice.borderColor,
            width: eink ? 1.0 : 0.8,
          );
    final previewStyle = switch (choice.style) {
      ReaderThemeStyle.paper => TextStyle(
        fontFamily: 'Home Serif',
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: eink ? Colors.black : choice.textColor,
      ),
      ReaderThemeStyle.bold => TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
        color: eink ? Colors.black : choice.textColor,
      ),
      ReaderThemeStyle.focus => TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w500,
        letterSpacing: -0.4,
        color: eink ? Colors.black : choice.textColor,
      ),
      ReaderThemeStyle.calm => TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.4,
        color: eink ? Colors.black : choice.textColor,
      ),
      _ => TextStyle(
        fontSize: 20,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.4,
        color: eink ? Colors.black : choice.textColor,
      ),
    };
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
                : () => _apply(value.selectTheme(choice.style)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  height: 56,
                  width: double.infinity,
                  decoration: ShapeDecoration(
                    color: eink
                        ? Colors.white
                        : widget.oledOverride &&
                              choice.style == ReaderThemeStyle.original
                        ? Colors.black
                        : choice.backgroundColor,
                    shape: AppleBooksShape.superellipse(14, side: borderSide),
                  ),
                  child: Stack(
                    children: [
                      Center(child: Text('Aa', style: previewStyle)),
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
                                    : preset.hasDarkBackground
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
                        ? (eink ? Colors.black : preset.accentTextColor)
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

  Widget _customBackgroundSection() {
    final preset = _displayPreset;
    final eink = preset.isEink;
    final current = value.customBackgroundColor;
    const swatches = <int>[
      0xFFFDFBF7,
      0xFFF3E4C2,
      0xFFE8F1DF,
      0xFFD8E4F0,
      0xFF23252A,
    ];
    return ReaderSettingsRow(
      label: '自定义背景色',
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final hex in swatches)
            GestureDetector(
              key: ValueKey('reader-custom-bg-${hex.toRadixString(16)}'),
              onTap: _backgroundLocked
                  ? null
                  : () => _apply(value.copyWith(customBackgroundColor: hex)),
              child: Container(
                width: 28,
                height: 28,
                decoration: ShapeDecoration(
                  color: Color(hex),
                  shape: AppleBooksShape.superellipse(
                    14,
                    side: BorderSide(
                      color: current == hex
                          ? (eink ? Colors.black : preset.accentColor)
                          : (eink ? Colors.black : preset.borderColor),
                      width: current == hex ? 2.2 : 0.8,
                    ),
                  ),
                ),
              ),
            ),
          ReaderSettingsChip(
            key: const ValueKey('reader-custom-bg-hex'),
            label: current != null
                ? '#${(current & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}'
                : '自定颜色',
            selected: current != null,
            onTap: _backgroundLocked ? null : _editCustomBackground,
          ),
          if (current != null && !_backgroundLocked)
            ReaderSettingsChip(
              key: const ValueKey('reader-custom-bg-clear'),
              label: '清除',
              selected: false,
              onTap: () => _apply(value.copyWith(clearCustomBackground: true)),
            ),
        ],
      ),
    );
  }
}
