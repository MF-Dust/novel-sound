part of '../reader_page.dart';

/// Reader scaffold: desktop chrome, surface, toolbar and error view.
extension _ReaderPageBuild on _ReaderPageState {
  ({
    bool isDark,
    bool isEink,
    Color barBackground,
    Color surface,
    Color hoverBackground,
    Color border,
    Color ink,
    Color muted,
    Color accent,
  })
  _desktopChromePalette() {
    final preset = _effectivePreset;
    final bg = _effectiveBackgroundColor;
    if (preset.isEink) {
      return (
        isDark: false,
        isEink: true,
        barBackground: Colors.white,
        surface: Colors.white,
        hoverBackground: Colors.black.withValues(alpha: 0.08),
        border: Colors.black,
        ink: Colors.black,
        muted: Colors.black,
        accent: Colors.black,
      );
    }
    if (preset.isOled) {
      return (
        isDark: true,
        isEink: false,
        barBackground: preset.panelColor,
        surface: preset.fieldColor,
        hoverBackground: const Color(0xFF1F1F23),
        border: preset.borderColor,
        ink: preset.textColor,
        muted: preset.mutedTextColor,
        accent: preset.accentColor,
      );
    }
    final customBg = _displayPreferences.customBackgroundColor != null;
    final isDarkSurface =
        preset.hasDarkBackground || bg.computeLuminance() <= 0.179;
    if (isDarkSurface) {
      final ink = customBg && !preset.hasDarkBackground
          ? const Color(0xFFD6D6D6)
          : preset.textColor;
      return (
        isDark: true,
        isEink: false,
        barBackground: Color.alphaBlend(ink.withValues(alpha: 0.04), bg),
        surface: Color.alphaBlend(ink.withValues(alpha: 0.08), bg),
        hoverBackground: ink.withValues(alpha: 0.09),
        border: ink.withValues(alpha: 0.11),
        ink: ink,
        muted: ink.withValues(alpha: 0.65),
        accent: customBg && !preset.hasDarkBackground
            ? ReaderThemePreset.dark.accentColor
            : preset.accentColor,
      );
    }
    final ink = customBg ? const Color(0xFF292724) : preset.textColor;
    return (
      isDark: false,
      isEink: false,
      barBackground: Color.alphaBlend(ink.withValues(alpha: 0.03), bg),
      surface: Color.alphaBlend(const Color(0x80FFFFFF), bg),
      hoverBackground: ink.withValues(alpha: 0.06),
      border: ink.withValues(alpha: 0.11),
      ink: ink,
      muted: ink.withValues(alpha: 0.62),
      accent: preset.accentColor,
    );
  }

  void _syncDesktopShell({bool? canToggleSidebar, bool? canToggleFullscreen}) {
    if (!isWindowsDesktop) return;
    if (canToggleSidebar != null) {
      _desktopCanToggleSidebar = canToggleSidebar;
    }
    if (canToggleFullscreen != null) {
      _desktopCanToggleFullscreen = canToggleFullscreen;
    }
    if (!_ownsDesktopShell) {
      DesktopShellState.clearReaderChrome(_desktopShellOwner);
      return;
    }
    final colors = _desktopChromePalette();
    DesktopShellState.setReaderChrome(
      DesktopReaderChrome(
        owner: _desktopShellOwner,
        title: widget.title,
        isDark: colors.isDark,
        isEink: colors.isEink,
        barBackground: colors.barBackground,
        surface: colors.surface,
        hoverBackground: colors.hoverBackground,
        border: colors.border,
        ink: colors.ink,
        muted: colors.muted,
        accent: colors.accent,
        canToggleSidebar: _desktopCanToggleSidebar,
        sidebarOpen: _preferences.desktopSidebarOpen,
        canToggleFullscreen: _desktopCanToggleFullscreen,
        onToggleSidebar: _toggleDesktopSidebar,
      ),
    );
  }

  Widget _buildReader(BuildContext context) {
    if (!isWindowsDesktop) return _buildReaderSurface(context);
    final chromeColors = _desktopChromePalette();
    final hasFrame = DesktopShellScope.hasFrameOf(context);
    return ValueListenableBuilder<bool>(
      valueListenable: DesktopPlatform.fullscreen,
      builder: (context, fullscreen, _) => LayoutBuilder(
        builder: (context, bounds) {
          const sidebarWidth = 248.0;
          final columnMode = _displayPreferences.columnMode;
          final automaticSpreadWithoutSidebar =
              _paged &&
              columnMode == ReaderColumnMode.auto &&
              columnMode.resolveColumns(
                    Size(bounds.maxWidth, bounds.maxHeight),
                  ) >
                  1;
          final sidebarWouldDisableAutomaticSpread =
              automaticSpreadWithoutSidebar &&
              columnMode.resolveColumns(
                    Size(bounds.maxWidth - sidebarWidth, bounds.maxHeight),
                  ) ==
                  1;
          final canDockSidebar =
              !fullscreen &&
              bounds.maxWidth >= 1000 &&
              !sidebarWouldDisableAutomaticSpread;
          final canToggleFullscreen = !fullscreen && bounds.maxWidth >= 700;
          final showSidebar = canDockSidebar && _preferences.desktopSidebarOpen;
          _syncDesktopShell(
            canToggleSidebar: canDockSidebar,
            canToggleFullscreen: canToggleFullscreen,
          );
          final viewport = Size(
            bounds.maxWidth - (showSidebar ? sidebarWidth : 0),
            bounds.maxHeight,
          );
          final wideSpread =
              _paged &&
              _displayPreferences.columnMode.resolveColumns(viewport) > 1;
          return ColoredBox(
            color: _effectiveBackgroundColor,
            child: Focus(
              autofocus: true,
              onKeyEvent: (node, event) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                final key = event.logicalKey;
                final keyboard = HardwareKeyboard.instance;
                if (key == LogicalKeyboardKey.keyB &&
                    keyboard.isControlPressed &&
                    !keyboard.isAltPressed &&
                    !keyboard.isMetaPressed &&
                    !keyboard.isShiftPressed) {
                  if (canDockSidebar) {
                    _toggleDesktopSidebar();
                  } else if (!fullscreen) {
                    unawaited(_showDirectory());
                  }
                  return KeyEventResult.handled;
                }
                if (FocusManager.instance.primaryFocus?.context
                        ?.findAncestorWidgetOfExactType<EditableText>() !=
                    null) {
                  return KeyEventResult.ignored;
                }
                if (key == LogicalKeyboardKey.f11) {
                  unawaited(
                    DesktopPlatform.instance.setFullscreen(!fullscreen),
                  );
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.escape && fullscreen) {
                  unawaited(DesktopPlatform.instance.setFullscreen(false));
                  return KeyEventResult.handled;
                }
                if ([
                  LogicalKeyboardKey.arrowRight,
                  LogicalKeyboardKey.pageDown,
                ].contains(key)) {
                  unawaited(_turnPage(1));
                  return KeyEventResult.handled;
                }
                if ([
                  LogicalKeyboardKey.arrowLeft,
                  LogicalKeyboardKey.pageUp,
                ].contains(key)) {
                  unawaited(_turnPage(-1));
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Row(
                children: [
                  if (showSidebar)
                    DesktopChapterSidebar(
                      key: const ValueKey('reader-desktop-chapter-sidebar'),
                      width: sidebarWidth,
                      chapters: widget.chapters,
                      currentIndex: _index,
                      backgroundColor: chromeColors.barBackground,
                      borderColor: chromeColors.border,
                      textColor: chromeColors.ink,
                      mutedColor: chromeColors.muted,
                      accentColor: chromeColors.accent,
                      inputFillColor: chromeColors.surface,
                      hoverColor: chromeColors.hoverBackground,
                      eink: chromeColors.isEink,
                      collapseTooltip: '收起目录 (Ctrl+B)',
                      onCollapse: () => _setDesktopSidebarOpen(false),
                      onSelected: (index) => unawaited(_jumpToChapter(index)),
                    ),
                  Expanded(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: wideSpread
                                  ? math.max(1440.0, bounds.maxHeight + 1)
                                  : 880,
                            ),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Listener(
                                  onPointerSignal: _desktopScroll,
                                  child: _buildReaderSurface(context),
                                ),
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: ValueListenableBuilder<double>(
                                      valueListenable:
                                          DesktopPlatform.readerBrightness,
                                      builder: (_, brightness, _) => ColoredBox(
                                        color: Colors.black.withValues(
                                          alpha: 1 - brightness,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (bounds.maxWidth >= 700 && (fullscreen || !hasFrame))
                          ValueListenableBuilder<bool>(
                            valueListenable: _controlsVisibility,
                            builder: (context, controls, _) {
                              final showUtilityPill =
                                  !showSidebar || controls || fullscreen;
                              if (!showUtilityPill) {
                                return const SizedBox.shrink();
                              }
                              return Positioned(
                                top: 12,
                                left: 12,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: chromeColors.barBackground
                                        .withValues(alpha: 0.92),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: chromeColors.border,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (canDockSidebar)
                                        IconButton(
                                          key: const Key(
                                            'reader-desktop-sidebar-toggle',
                                          ),
                                          tooltip:
                                              _preferences.desktopSidebarOpen
                                              ? '收起目录 (Ctrl+B)'
                                              : '展开目录 (Ctrl+B)',
                                          visualDensity: VisualDensity.compact,
                                          constraints:
                                              const BoxConstraints.tightFor(
                                                width: 34,
                                                height: 32,
                                              ),
                                          padding: EdgeInsets.zero,
                                          onPressed: _toggleDesktopSidebar,
                                          icon: Icon(
                                            _preferences.desktopSidebarOpen
                                                ? LucideIcons.panel_left_close
                                                : LucideIcons.panel_left_open,
                                            size: 16,
                                            color: chromeColors.ink,
                                          ),
                                        ),
                                      IconButton(
                                        key: const Key(
                                          'reader-desktop-fullscreen-toggle',
                                        ),
                                        tooltip: fullscreen
                                            ? '退出全屏 (F11)'
                                            : '全屏阅读 (F11)',
                                        visualDensity: VisualDensity.compact,
                                        constraints:
                                            const BoxConstraints.tightFor(
                                              width: 34,
                                              height: 32,
                                            ),
                                        padding: EdgeInsets.zero,
                                        onPressed: () => unawaited(
                                          DesktopPlatform.instance
                                              .setFullscreen(!fullscreen),
                                        ),
                                        icon: Icon(
                                          fullscreen
                                              ? LucideIcons.minimize_2
                                              : LucideIcons.maximize_2,
                                          size: 15,
                                          color: chromeColors.ink,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildReaderSurface(BuildContext context) {
    final preset = _effectivePreset;
    final windowPadding = MediaQuery.paddingOf(context);
    final overlayStyle = _displayPreferences.effectiveIsDark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark;
    final surface = PopScope<Object?>(
      canPop: !_controlsVisible,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _controlsVisible) _toggleControls();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlayStyle.copyWith(
          statusBarColor: _effectiveBackgroundColor,
          systemNavigationBarColor: _effectiveBackgroundColor,
        ),
        child: Theme(
          data: preset.theme(Theme.of(context)),
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            backgroundColor: _effectiveBackgroundColor,
            body: Stack(
              fit: StackFit.expand,
              children: [
                SafeArea(
                  child: Column(
                    children: [
                      if (_preferences.readingInfoMode ==
                          ReaderInfoMode.detailed)
                        GestureDetector(
                          onTap: _toggleControls,
                          behavior: HitTestBehavior.opaque,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    widget.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: _displayPreferences
                                          .effectiveMutedTextColor,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Flexible(
                                  child: Text(
                                    _chapter.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.end,
                                    style: TextStyle(
                                      color: _displayPreferences
                                          .effectiveMutedTextColor,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      Expanded(
                        child: ReaderPlayerPillHost(
                          bookId: widget.bookId,
                          preset: preset,
                          animate: !einkModeNotifier.value,
                          controlsVisible: _controlsVisible,
                          highlightOnScreen: () => readerNarrationOnScreen(
                            layout: _chapterLayout,
                            range: _narrationRange,
                            paged: _paged,
                            pageIndex: _pageIndex,
                            scrollController: _scrollController,
                            scrollOffset: _joined
                                ? _joinedKey.currentState?.position?.scroll
                                : null,
                          ),
                          normalPage: () => readerSyncPillNormalPage(
                            layout: _chapterLayout,
                            paged: _paged,
                            pageIndex: _pageIndex,
                          ),
                          onReturnOriginalProgress: _returnToOriginalProgress,
                          // 「从本页听」= 从当前页第一段重新起播，引擎跟圆钮
                          // 听书同一个默认值（系统朗读时留在阅读页念，不再
                          // 硬吃作品音频），由 `_openListening` 统一分派。
                          onListenFromPage: () =>
                              unawaited(_openListening(fromPage: true)),
                          viewportChanges: _scrollController,
                          footerBuilder: _preferences.showReadingInfo
                              ? (player) =>
                                    ValueListenableBuilder<
                                      ({
                                        int permille,
                                        int chapterIndex,
                                        int? pageIndex,
                                        int? pageCount,
                                      })
                                    >(
                                      valueListenable: _statusBarNotifier,
                                      builder: (context, info, _) =>
                                          ReaderStatusBar(
                                            playerControl: player,
                                            key: const ValueKey(
                                              'reader-status-bar',
                                            ),
                                            preset: preset,
                                            textColor: _displayPreferences
                                                .effectiveMutedTextColor,
                                            compact:
                                                _preferences.readingInfoMode ==
                                                ReaderInfoMode.compact,
                                            showProgress: !_controlsVisible,
                                            status: _deviceStatus,
                                            progress: info.permille / 1000.0,
                                            chapterIndex: info.chapterIndex,
                                            chapterCount:
                                                widget.chapters.length,
                                            paged: _paged,
                                            pageIndex: info.pageIndex,
                                            pageCount: info.pageCount,
                                          ),
                                    )
                              : null,
                          child: SizedBox.expand(
                            key: _viewportKey,
                            child: _buildContent(preset, windowPadding),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!_settingsPreviewActive && !_progressPreviewActive)
                  ReaderEdgeBlur(animation: _chrome),
                _menuEdge(top: true, child: _buildToolbar(preset)),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: AnimatedBuilder(
                    animation: _chrome,
                    child: _buildReaderControls(preset),
                    builder: (context, child) => Offstage(
                      offstage: _chrome.value == 0 || _settingsPreviewActive,
                      child: child,
                    ),
                  ),
                ),
                // 墨水屏软件白闪：盖全屏白帧，迫使 EPD 控制器全量刷新。
                if (_einkFlashVisible)
                  const Positioned.fill(child: ColoredBox(color: Colors.white)),
              ],
            ),
          ),
        ),
      ),
    );
    // Keep ancestry stable when paper changes while a panel is open: only the
    // performance policy changes, not the pager/scroll controller identity.
    return PerformanceScope(
      preferences: preset.isEink
          ? const PerformancePreferences(enabled: true)
          : PerformanceScope.of(context),
      explicitReduceMotion: preset.isEink || _reduceReaderMotion,
      child: surface,
    );
  }

  Widget _menuEdge({required bool top, required Widget child}) => Positioned(
    top: top ? 0 : null,
    bottom: top ? null : 0,
    left: 0,
    right: 0,
    child: ReaderChromeLayer(
      animation: _settingsPreviewActive || _progressPreviewActive
          ? const AlwaysStoppedAnimation(0)
          : _chrome,
      interactionThreshold: 0,
      slide: Offset(0, top ? -1 : 1),
      child: child,
    ),
  );

  /// Wenku8's transparent header rides above the progressive edge; fqapp-only
  /// actions move to a real overflow menu instead of squeezing the book title.
  Widget _buildToolbar(ReaderThemePreset preset) => Material(
    key: const ValueKey('reader-toolbar'),
    color: preset.isEink || MediaQuery.highContrastOf(context)
        ? preset.panelColor
        : Colors.transparent,
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: Align(
                alignment: Alignment.centerLeft,
                child: GlassIconButton(
                  key: const ValueKey('reader-back-entry'),
                  icon: CupertinoIcons.back,
                  label: '返回书籍',
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ),
            Expanded(
              child: Text(
                widget.title,
                key: const ValueKey('reader-header-book-title'),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _displayPreferences.effectiveTextColor,
                  fontSize: 16,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_displayPreferences.useClassicBottomBar)
              SizedBox(
                width: 44,
                child: GlassMenuAnchor(
                  child: Builder(
                    builder: (anchor) => GlassIconButton(
                      key: const ValueKey('reader-header-more'),
                      icon: CupertinoIcons.ellipsis,
                      label: '更多阅读操作',
                      onPressed: () => unawaited(_showReaderActions(anchor)),
                    ),
                  ),
                ),
              )
            else
              const SizedBox(width: 44),
          ],
        ),
      ),
    ),
  );

  bool get _readerBookIsImported =>
      ImportedBookStore.isLocalBookId(widget.bookId) ||
      ImportedBookStore.isLocalBookId(_shelfEntry.id);

  /// 能否从阅读器打开作品详情页。
  ///
  /// 官方阅读器的菜单里固定有「书籍详情」，不管从哪里进的阅读器。所以这里
  /// 不靠调用方声明（那样只有详情页→阅读器一条路径能看到），而是看手里是否
  /// 有能构造作品页的条目：本地导入的书没有线上详情页，其余都能推。
  bool get _canOpenBookDetail => !widget.localOnly && !_readerBookIsImported;

  /// 打开作品详情页。
  ///
  /// 从详情页进来时（[ReaderPage.showBookDetail]），返回栈顶就是那个详情页，
  /// 直接 pop 即可 —— 再 push 会让返回变成「详情→详情→书架」。其他入口
  /// （书架、搜索、缓存）没有可回的详情页，推一个新的，这也和官方一致：
  /// 原版阅读器的「书籍详情」就是进作品页。
  Future<void> _openBookDetail() async {
    if (!_canOpenBookDetail) return;
    _setControlsVisible(false);
    if (widget.showBookDetail) {
      Navigator.pop(context);
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(builder: (_) => DetailPage(item: _shelfEntry)),
    );
  }

  Future<void> _showReaderActions(BuildContext anchor) async {
    _readerPanelOpen = true;
    final modern = !_displayPreferences.useClassicBottomBar;
    final night = _displayPreferences.themePreset.isDark;
    final action = await showGlassMenu<String>(
      context: anchor,
      reduceMotion: _reduceReaderMotion,
      builder: (menu) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (modern) ...[
            GlassMenuItem(
              key: const ValueKey('reader-operations-entry'),
              icon: CupertinoIcons.slider_horizontal_3,
              label: '操作',
              onPressed: () => Navigator.pop(menu, 'operations'),
            ),
            GlassMenuItem(
              key: const ValueKey('reader-night-entry'),
              icon: night ? CupertinoIcons.sun_max : CupertinoIcons.moon,
              label: night ? '日间' : '夜读',
              onPressed: () => Navigator.pop(menu, 'night'),
            ),
          ],
          if (!widget.localOnly && !_readerBookIsImported)
            GlassMenuItem(
              key: const ValueKey('reader-cache'),
              icon: CupertinoIcons.tray_arrow_down,
              label: '缓存',
              onPressed: () => Navigator.pop(menu, 'cache'),
            ),
          if (!_loading &&
              _error == null &&
              _ideas.total > 0 &&
              _chapterEndParagraph() != null)
            GlassMenuItem(
              key: const ValueKey('reader-toolbar-chapter-comments'),
              icon: CupertinoIcons.chat_bubble,
              label: '本章评论',
              order: 1,
              onPressed: () => Navigator.pop(menu, 'comments'),
            ),
          GlassMenuItem(
            key: const ValueKey('reader-shelf-button'),
            icon: inShelf(_shelfEntry)
                ? CupertinoIcons.bookmark_fill
                : CupertinoIcons.bookmark,
            label: inShelf(_shelfEntry) ? '已在书架' : '加入书架',
            order: 2,
            onPressed: () => Navigator.pop(menu, 'shelf'),
          ),
          // 官方阅读器菜单同样带「书籍详情」：从正文直接回到作品页，比先退出
          // 再找书快。只在能返回详情时出现——从书架/搜索直接进阅读器时，
          // 回退目标就是那一页，再推一个详情页只会叠两层。
          if (_canOpenBookDetail)
            GlassMenuItem(
              key: const ValueKey('reader-book-detail'),
              icon: CupertinoIcons.info_circle,
              label: '书籍详情',
              order: 3,
              onPressed: () => Navigator.pop(menu, 'detail'),
            ),
          GlassMenuItem(
            key: const ValueKey('reader-more-settings'),
            icon: CupertinoIcons.textformat,
            label: '阅读设置',
            order: 4,
            onPressed: () => Navigator.pop(menu, 'settings'),
          ),
          GlassMenuItem(
            key: const ValueKey('reader-more-hide'),
            icon: CupertinoIcons.chevron_up,
            label: '专注阅读 · 隐藏控件',
            order: 5,
            onPressed: () => Navigator.pop(menu, 'hide'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'cache':
        await _showCache();
      case 'comments':
        await _showIdeas(focusParaIndex: _chapterEndParagraph());
      case 'shelf':
        await toggleShelf(context, _shelfEntry);
      case 'detail':
        await _openBookDetail();
      case 'settings':
        await _showAppearanceSettings(
          section: ReaderSettingsSection.appearance,
        );
      case 'hide':
        _setControlsVisible(false);
      case 'operations':
        await _showAppearanceSettings(
          section: ReaderSettingsSection.operations,
        );
      case 'night':
        _toggleNightTheme();
    }
  }

  Widget _buildReaderControls(ReaderThemePreset preset) => Column(
    key: _bottomControlsKey,
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Visibility(
        visible: !_settingsPreviewActive && !_progressPreviewActive,
        maintainSize: true,
        maintainState: true,
        maintainAnimation: true,
        child: ReaderChromeLayer(
          animation: _chrome,
          interactionThreshold: 0,
          maintainSize: true,
          slide: const Offset(0, 1),
          clip: false,
          child: _buildReaderMenuPlayers(preset),
        ),
      ),
      ReaderControls(
        key: const ValueKey('reader-controls'),
        preferences: _displayPreferences,
        chapterIndex: _index,
        chapterTitle: _chapter.title,
        currentPage: _paged && _chapterLayout != null ? _pageIndex + 1 : null,
        totalPages: _paged ? _chapterLayout?.pages.length : null,
        fraction: _chapterLocalFraction,
        fractionListenable: _controlsFractionNotifier,
        animation: _settingsPreviewActive
            ? const AlwaysStoppedAnimation(0)
            : _chrome,
        previewing: _progressPreviewActive,
        onPrevious: _index > 0 && !_loading ? _prev : null,
        onNext: _index < widget.chapters.length - 1 && !_loading ? _next : null,
        onPreview: _previewChapterFraction,
        onCommitted: _commitChapterFraction,
        onPreviewChanged: _setChapterPreview,
        onDirectory: _showDirectory,
        onBookmarks: _showBookmarks,
        onNight: _toggleNightTheme,
        onAppearance: () =>
            _showAppearanceSettings(section: ReaderSettingsSection.appearance),
        onOperations: () =>
            _showAppearanceSettings(section: ReaderSettingsSection.operations),
        onFind: _loading || !_progressReady ? null : _showFind,
        onMore: (anchor) => unawaited(_showReaderActions(anchor)),
      ),
    ],
  );

  Widget _errorView({Color? textColor}) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _error ?? '加载失败',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: textColor ?? Theme.of(context).colorScheme.error,
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () => _load(startAtEnd: _requestedStartAtEnd),
            child: const Text('重试'),
          ),
          // 空版权页和暂不可用章节不应把整本书困在重试页。
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            children: [
              if (_index > 0)
                TextButton(onPressed: _prev, child: const Text('上一章')),
              TextButton(onPressed: _showDirectory, child: const Text('目录')),
              if (_index < widget.chapters.length - 1)
                TextButton(onPressed: _next, child: const Text('下一章')),
            ],
          ),
        ],
      ),
    ),
  );
}
