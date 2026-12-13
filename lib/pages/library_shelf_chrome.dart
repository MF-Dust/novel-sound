part of 'library_page.dart';

/// 书架页的页头部分：Apple Books 统一顶栏（大标题 + 搜索 / 导入 / 更多动作 +
/// 原生分段切换器）、L2 工具条，以及编辑态的顶栏与底栏。
mixin _LibraryShelfChrome on _LibraryPageActions {
  /// 移动 / 平板端统一 Apple Books 顶栏：大标题 + 圆形动作按钮 + 紧凑分段器。
  Widget _mobileArchiveHeader(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final padding = MediaQuery.paddingOf(context);
    final palette = AppleBooksPalette.of(context);
    final gutter = responsiveArchiveGutter(width);
    final wideHeader = width >= kCompactWidthBreakpoint;

    final actionButtons = [
      _headerCircleAction(
        key: const Key('library-search-button'),
        icon: CupertinoIcons.search,
        label: '搜索',
        palette: palette,
        onPressed: _openSearch,
      ),
      const SizedBox(width: 8),
      _headerCircleAction(
        key: const Key('library-import-button'),
        icon: CupertinoIcons.arrow_down_doc,
        label: '导入图书',
        palette: palette,
        onPressed: _importLocalBook,
      ),
      const SizedBox(width: 8),
      _moreMenuButton(
        context,
        builder: (onPressed) => _headerCircleAction(
          key: const Key('library-more-button'),
          icon: CupertinoIcons.ellipsis,
          label: '更多',
          palette: palette,
          onPressed: onPressed,
        ),
      ),
    ];

    return Container(
      padding: EdgeInsets.fromLTRB(
        padding.left + gutter,
        8,
        padding.right + gutter,
        8,
      ),
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(
          bottom: BorderSide(
            color: palette.separator,
            width: palette.eink ? 1 : 0.5,
          ),
        ),
      ),
      child: _editing
          ? _editBar(context)
          : wideHeader
          ? AppleBooksLargeTitle(
              title: '书架',
              actions: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 230),
                  child: _tabSegments(context),
                ),
                const SizedBox(width: 12),
                ...actionButtons,
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppleBooksLargeTitle(title: '书架', actions: actionButtons),
                const SizedBox(height: 8),
                _tabSegments(context),
              ],
            ),
    );
  }

  Widget _headerCircleAction({
    required Key key,
    required IconData icon,
    required String label,
    required AppleBooksPalette palette,
    required VoidCallback onPressed,
  }) {
    final shape = AppleBooksShape.superellipse(
      18,
      side: palette.eink
          ? const BorderSide(color: Colors.black, width: 1)
          : BorderSide.none,
    );
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: label,
        child: Material(
          key: key,
          color: palette.eink ? Colors.white : palette.secondarySurface,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: shape,
            splashFactory: NoSplash.splashFactory,
            highlightColor: palette.eink
                ? Colors.transparent
                : palette.ink.withValues(alpha: 0.08),
            child: SizedBox.square(
              dimension: 36,
              child: Icon(icon, size: 17, color: palette.ink),
            ),
          ),
        ),
      ),
    );
  }

  Widget _moreMenuButton(
    BuildContext context, {
    required Widget Function(VoidCallback onPressed) builder,
  }) {
    if (einkModeNotifier.value) {
      return builder(() => _openEinkMoreSheet(context));
    }
    return PullDownButton(
      itemBuilder: (context) => [
        PullDownMenuItem(
          title: '导入图书',
          icon: CupertinoIcons.arrow_down_doc,
          onTap: _importLocalBook,
        ),
        PullDownMenuItem(
          title: '离线缓存',
          icon: CupertinoIcons.tray_arrow_down,
          onTap: _openCachedBooks,
        ),
        if (_tab == 1 && _browseHistory.isNotEmpty) ...[
          const PullDownMenuDivider.large(),
          PullDownMenuItem(
            title: '清空历史',
            icon: CupertinoIcons.trash,
            isDestructive: true,
            onTap: _confirmClear,
          ),
        ],
      ],
      buttonBuilder: (context, showMenu) => builder(showMenu),
    );
  }

  Widget _desktopArchiveHeader(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(
          bottom: BorderSide(
            color: palette.separator,
            width: palette.eink ? 1 : 0.5,
          ),
        ),
      ),
      child: _editing
          ? _editBar(context)
          : LayoutBuilder(
              builder: (context, constraints) {
                final showLabels = constraints.maxWidth >= 720;
                return Row(
                  children: [
                    Text(
                      '书架',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.5,
                        color: palette.ink,
                      ),
                    ),
                    const SizedBox(width: 20),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 260),
                          child: _tabSegments(context),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    _desktopShelfAction(
                      key: const Key('library-import-button'),
                      icon: CupertinoIcons.arrow_down_doc,
                      label: '导入图书',
                      showLabel: showLabels,
                      palette: palette,
                      onPressed: _importLocalBook,
                    ),
                    const SizedBox(width: 8),
                    _moreMenuButton(
                      context,
                      builder: (onPressed) => _desktopShelfAction(
                        key: const Key('library-more-button'),
                        icon: CupertinoIcons.ellipsis,
                        label: '更多',
                        showLabel: showLabels,
                        palette: palette,
                        onPressed: onPressed,
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }

  Widget _desktopShelfAction({
    required Key key,
    required IconData icon,
    required String label,
    required bool showLabel,
    required AppleBooksPalette palette,
    required VoidCallback onPressed,
  }) {
    final button = OutlinedButton(
      key: key,
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: palette.ink,
        backgroundColor: palette.eink ? Colors.white : palette.secondarySurface,
        side: palette.eink
            ? const BorderSide(color: Colors.black, width: 1)
            : BorderSide(color: palette.separator, width: 0.5),
        padding: EdgeInsets.symmetric(horizontal: showLabel ? 14 : 10),
        minimumSize: const Size(34, 34),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: AppleBooksShape.superellipse(AppleBooksShape.pillRadius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: palette.ink),
          if (showLabel) ...[
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: palette.ink,
              ),
            ),
          ],
        ],
      ),
    );
    return Tooltip(message: label, child: button);
  }

  /// 一级 tab：Apple Books 原生样式分段器（书架 / 浏览历史）。
  Widget _tabSegments(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    Widget segmentLabel(String text, int index) {
      final selected = _tab == index;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: AppText(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            height: 1.25,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: palette.eink
                ? (selected ? Colors.white : Colors.black)
                : (selected ? palette.ink : palette.secondaryInk),
          ),
        ),
      );
    }

    final control = CupertinoSlidingSegmentedControl<int>(
      key: const Key('library-tabs'),
      groupValue: _tab,
      backgroundColor: palette.eink ? Colors.white : palette.secondarySurface,
      thumbColor: palette.eink ? Colors.black : palette.surface,
      padding: const EdgeInsets.all(3),
      children: {0: segmentLabel('书架', 0), 1: segmentLabel('浏览历史', 1)},
      onValueChanged: (value) {
        if (value != null) _selectTab(value);
      },
    );

    if (!palette.eink) return control;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: AppleBooksShape.superellipse(
          9,
          side: const BorderSide(color: Colors.black, width: 1),
        ),
      ),
      child: control,
    );
  }

  /// L2 工具条：分类 / 计数 / 筛选 / 视图。书架 tab 额外带今日已读胶囊；
  /// 浏览历史不排序不筛来源（design #6），只保留分类。
  Widget _toolbar(int count) => LayoutBuilder(
    builder: (context, constraints) {
      final category = ShelfGroupStore.instance.nameOf(_category);
      final active = _activeFilters;
      final narrow = constraints.maxWidth < 420;
      final toolbar = ShelfToolbar(
        category: category,
        count: count,
        activeFilters: active,
        leading: _tab == 0 && !narrow
            ? ShelfTodayReadingPill(minutes: _todayMinutes)
            : null,
        onCategory: _openCategorySheet,
        onFilter: _tab == 0 ? _openFilterSheet : null,
        onView: _tab == 0 ? () => _openViewSheet() : null,
        showFilter: _tab == 0,
        showView: _tab == 0,
        categoryKey: const Key('shelf-category'),
        filterKey: const Key('shelf-filter'),
        viewKey: const Key('shelf-view'),
      );
      if (_tab != 0) {
        return Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 4),
          child: toolbar,
        );
      }
      final kindFilter = _ShelfKindFilter(
        selected: _shelfKindFilter,
        onChanged: (value) => setState(() => _shelfKindFilter = value),
      );
      return Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (narrow) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: ShelfTodayReadingPill(minutes: _todayMinutes),
              ),
              const SizedBox(height: 8),
            ],
            toolbar,
            const SizedBox(height: 8),
            kindFilter,
            _cacheStatus(),
          ],
        ),
      );
    },
  );

  /// 离线缓存扫描状态：完成前提示正在检查，失败时说明筛选暂不可用。
  Widget _cacheStatus() {
    if (_cacheScanComplete) return const SizedBox.shrink();
    final palette = AppleBooksPalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppText(
          _cacheScanFailed ? '离线缓存暂不可用' : '正在检查离线缓存…',
          style: TextStyle(
            fontSize: 12,
            height: 1.4,
            color: palette.secondaryInk,
          ),
        ),
      ),
    );
  }

  /// 编辑态顶部操作栏：全选 / 已选择 N 本 / 完成。
  Widget _editBar(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return SizedBox(
      height: 44,
      child: Row(
        children: [
          _editHeaderPill(
            key: const Key('shelf-select-all'),
            label: '全选',
            palette: palette,
            filled: false,
            onPressed: _toggleSelectAll,
          ),
          Expanded(
            child: Center(
              child: ListenableBuilder(
                listenable: _selectionRevision,
                builder: (_, _) => AppText(
                  '已选择 ${_selected.length} 本',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: palette.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
          _editHeaderPill(
            key: const Key('shelf-edit-done'),
            label: '完成',
            palette: palette,
            filled: true,
            onPressed: _exitEdit,
          ),
        ],
      ),
    );
  }

  Widget _editHeaderPill({
    required Key key,
    required String label,
    required AppleBooksPalette palette,
    required bool filled,
    required VoidCallback onPressed,
  }) => TextButton(
    key: key,
    onPressed: onPressed,
    style: TextButton.styleFrom(
      backgroundColor: filled
          ? palette.ctaFill
          : (palette.eink ? Colors.white : palette.secondarySurface),
      foregroundColor: filled ? palette.ctaOnFill : palette.ink,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      minimumSize: const Size(56, 32),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: AppleBooksShape.superellipse(
        AppleBooksShape.pillRadius,
        side: palette.eink && !filled
            ? const BorderSide(color: Colors.black, width: 1)
            : BorderSide.none,
      ),
      textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
    ),
    child: AppText(label),
  );

  /// 三个 tab 共用分类归属；移出书架可撤销，删除历史仍需确认。
  Widget _editBottomBar(BuildContext context) {
    final removing = _tab != 1;
    final palette = AppleBooksPalette.of(context);
    final disabled = _selected.isEmpty || _assigningCategory;
    return SafeArea(
      top: false,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: palette.surface,
          border: Border(
            top: BorderSide(
              color: palette.separator,
              width: palette.eink ? 1 : 0.5,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: _editBottomAction(
                  key: const Key('shelf-move-category-action'),
                  icon: CupertinoIcons.folder,
                  label: '移至分类',
                  palette: palette,
                  destructive: false,
                  onPressed: disabled ? null : _moveToCategory,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _editBottomAction(
                  key: Key(
                    removing ? 'shelf-remove-action' : 'history-delete-action',
                  ),
                  icon: removing
                      ? CupertinoIcons.bookmark
                      : CupertinoIcons.trash,
                  label: removing ? '移出书架' : '删除',
                  palette: palette,
                  destructive: true,
                  onPressed: disabled
                      ? null
                      : () {
                          unawaited(
                            removing ? _removeFromShelf() : _deleteHistory(),
                          );
                        },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _editBottomAction({
    required Key key,
    required IconData icon,
    required String label,
    required AppleBooksPalette palette,
    required bool destructive,
    required VoidCallback? onPressed,
  }) {
    final fg = palette.eink
        ? Colors.black
        : (destructive ? CupertinoColors.destructiveRed : palette.ink);
    return OutlinedButton.icon(
      key: key,
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: fg,
        disabledForegroundColor: fg.withValues(alpha: 0.35),
        backgroundColor: palette.eink ? Colors.white : palette.secondarySurface,
        side: palette.eink
            ? const BorderSide(color: Colors.black, width: 1)
            : BorderSide.none,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        minimumSize: const Size(0, 42),
        shape: AppleBooksShape.superellipse(12),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
      icon: Icon(icon, size: 17),
      label: AppText(label),
    );
  }
}
