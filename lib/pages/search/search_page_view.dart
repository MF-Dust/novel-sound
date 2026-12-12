part of '../search_page.dart';

extension _SearchPageView on _SearchPageState {
  /// Upstream `_searchTabsHeight`: a 48dp-minimum segmented row plus its
  /// vertical gutters.
  double _tabsHeight(BuildContext context) =>
      math.max(48, MediaQuery.textScalerOf(context).scale(14) * 1.4 + 12) + 16;

  /// Upstream body inset inside the padded plane (status bar + toolbar + 20).
  double _bodyTopInset(BuildContext context) =>
      MediaQuery.paddingOf(context).top + FrostedHeader.toolbarHeight + 20;

  Widget _header(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: isWindowsDesktop ? 1180 : 840),
      child: Column(
        children: [
          SizedBox(
            height: FrostedHeader.toolbarHeight,
            child: Center(child: _searchBar(context)),
          ),
          SizedBox(height: _tabsHeight(context), child: _tabs(context)),
        ],
      ),
    ),
  );

  /// Apple Books pill search bar (`secondarySurface` fill, clear button, and
  /// `'取消'` action).
  Widget _searchBar(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    return Row(
      children: [
        Expanded(
          child: DecoratedBox(
            key: const ValueKey('expanded-search-bar'),
            decoration: ShapeDecoration(
              color: palette.secondarySurface,
              shape: AppleBooksShape.superellipse(
                AppleBooksShape.pillRadius,
                side: palette.eink
                    ? const BorderSide(color: Colors.black, width: 1)
                    : BorderSide.none,
              ),
            ),
            child: SizedBox(
              height: 40,
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 14, right: 8),
                    child: Icon(
                      CupertinoIcons.search,
                      size: 17,
                      color: palette.tertiaryInk,
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      key: const Key('search-input'),
                      controller: _ctrl,
                      focusNode: _searchFocus,
                      textInputAction: TextInputAction.search,
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.25,
                        color: palette.ink,
                      ),
                      onTap: () =>
                          AppHaptics.play(context, HapticCue.selection),
                      onTapAlwaysCalled: true,
                      onChanged: _onQueryChanged,
                      onSubmitted: (value) {
                        AppHaptics.play(context, HapticCue.action);
                        _search(value);
                      },
                      decoration: InputDecoration(
                        hintText: appText(
                          context,
                          _shuqiSource ? '搜索书旗书名或作者' : '搜索名称或作品 ID',
                        ),
                        hintStyle: TextStyle(
                          fontSize: 15,
                          height: 1.25,
                          color: palette.tertiaryInk,
                        ),
                        filled: false,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 8),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                      ),
                    ),
                  ),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _ctrl,
                    builder: (context, value, _) => value.text.isEmpty
                        ? const SizedBox(width: 12)
                        : Tooltip(
                            message: '清空',
                            excludeFromSemantics: true,
                            child: CupertinoButton(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              minimumSize: const Size(36, 40),
                              onPressed: () {
                                _ctrl.clear();
                                _onQueryChanged('');
                              },
                              child: Icon(
                                CupertinoIcons.xmark_circle_fill,
                                size: 17,
                                color: palette.tertiaryInk,
                                semanticLabel: '清空',
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: '收起搜索',
          excludeFromSemantics: true,
          child: CupertinoButton(
            key: const ValueKey('inline-search-close'),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            minimumSize: const Size(44, 40),
            onPressed: () => Navigator.maybePop(context),
            child: Text(
              '取消',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: palette.accentText,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Upstream search tabs: one full-width archive segmented control. fqapp's
  /// content categories and the 书旗 source share it; 书旗 has no categories,
  /// so it is the last segment rather than a separate switch.
  Widget _tabs(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 4),
    child: LayoutBuilder(
      builder: (context, constraints) {
        // Upstream has four search fields; fqapp has seven segments. When
        // large text no longer fits one line per cell, keep each label on one
        // line and let the row scroll instead of wrapping characters.
        final labels = [
          for (final category in _SearchPageState._categories) category.title,
          '书旗',
        ];
        final scaler = MediaQuery.textScalerOf(context);
        var widest = 0.0;
        for (final label in labels) {
          final painter = TextPainter(
            text: TextSpan(
              text: label,
              style: const TextStyle(fontSize: 14, height: 1.4),
            ),
            textScaler: scaler,
            textDirection: Directionality.of(context),
            maxLines: 1,
          )..layout();
          widest = math.max(widest, painter.width);
          painter.dispose();
        }
        // AppGlassSegments cells are (width - 8 - 2 * gutter) / n wide with
        // a 4dp minimum gutter; a label needs its own width plus the 12dp
        // inset the control already budgets vertically.
        final needed = (widest + 12) * labels.length + 16;
        final segments = _segments(context);
        if (needed <= constraints.maxWidth) return segments;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: needed, child: segments),
        );
      },
    ),
  );

  Widget _segments(BuildContext context) => WenkuControls.segments<int>(
    context,
    key: const Key('search-category-tabs'),
    groupValue: _shuqiSource ? _SearchPageState._shuqiSegment : _tabIndex,
    children: {
      for (var index = 0; index < _SearchPageState._categories.length; index++)
        index: Text(_SearchPageState._categories[index].title),
      _SearchPageState._shuqiSegment: const Text('书旗'),
    },
    onValueChanged: (value) {
      if (value == null) return;
      if (value == _SearchPageState._shuqiSegment) {
        _selectSource(true);
        return;
      }
      if (_shuqiSource) {
        _fanqieTab = value;
        _selectSource(false);
      } else {
        _selectTab(value);
      }
    },
  );

  Widget _content(BuildContext context, _SearchFeed feed) {
    if (_showSuggestions) {
      return SearchSuggestionList(
        suggestions: _suggestions,
        onSelect: _search,
        topInset: _bodyTopInset(context),
      );
    }
    // 输入框里的文字还没执行：只留过滤后的历史，不闪回热搜。
    if (_refining || _query.isEmpty) return _discoveryView(context);
    return LoadedContentSequence(
      generation: feed.initialized
          ? (_requestGeneration, _tabIndex, _shuqiSource)
          : null,
      child: _resultsView(context, feed),
    );
  }

  Widget _resultsView(BuildContext context, _SearchFeed feed) {
    if (!feed.initialized && feed.loading) {
      // Upstream SearchSkeleton carries its own safe-top + 76 inset.
      return const SearchSkeleton();
    }
    if (!feed.initialized && feed.error != null) {
      return _notice(
        context,
        ContentNotice(
          icon: CupertinoIcons.wifi_exclamationmark,
          title: '搜索失败，请稍后重试',
          message: feed.error,
          onRetry: _loadMore,
        ),
      );
    }
    final items = feed.items.where(_matchesFilters).toList(growable: false);
    if (items.isEmpty) {
      final secondaryActive = _filtersEnabled && _filters.isActive;
      final ratingActive = _filtersEnabled && _minimumScore > 0;
      final filtered = secondaryActive || ratingActive;
      final notice = ContentNotice(
        icon: CupertinoIcons.search,
        title: _idQuery != null
            ? (_feeds.first.items.isEmpty ? '未找到该 ID 对应的作品' : '该分类下没有匹配的作品')
            : secondaryActive
            ? '已加载结果中暂无符合筛选的作品'
            : ratingActive
            ? '已加载结果中暂无达到评分的作品'
            : '没有找到相关故事',
        message: _idQuery != null
            ? null
            : secondaryActive
            ? '筛选只作用于已加载结果，可继续加载更多。'
            : ratingActive
            ? '筛选只作用于已加载结果，未评分作品不计入。'
            : '试试更短的名称或作者名',
        onRetry: filtered ? _clearLoadedFilters : null,
        actionLabel: secondaryActive ? '清除筛选' : '清除评分筛选',
        secondaryAction: _idQuery != null
            // A missing ID can still be searched as a keyword.
            ? GlassTextButton(
                onPressed: () => _search(_ctrl.text, asKeyword: true),
                child: const AppText('按关键词搜索'),
              )
            : feed.hasMore
            ? GlassTextButton(
                onPressed: feed.loading ? null : _loadMore,
                child: AppText(feed.loading ? '正在加载…' : '加载更多'),
              )
            : null,
      );
      // Keep the heading (and its filter controls) when filtering leaves no
      // rows, so the filters can still be changed in place.
      if (!filtered) return _notice(context, notice);
      return Padding(
        padding: EdgeInsets.only(top: _bodyTopInset(context)),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: _resultsHeading(context, 0),
            ),
            Expanded(child: notice),
          ],
        ),
      );
    }
    return _resultItems(context, feed, items);
  }

  Widget _notice(BuildContext context, Widget notice) => Padding(
    padding: EdgeInsets.only(top: _bodyTopInset(context) - 20),
    child: notice,
  );

  /// 空查询时的发现区：最近搜索在前、热搜在后（版式在 [SearchDiscoveryView]）。
  Widget _discoveryView(BuildContext context) => SearchDiscoveryView(
    topInset: _bodyTopInset(context),
    hot: _shuqiSource ? HotSearch.empty : _hot,
    history: _history,
    historyLoading: _historyLoading,
    filter: normalizeSearchQuery(_ctrl.text).toLowerCase(),
    onSearch: _search,
    onClearHistory: _confirmClearHistory,
    onRemoveHistory: _removeHistory,
  );

  /// Upstream `InlineSearchResults._buildResults`: a leading heading row,
  /// the responsive collection, then `FeedFooter`. fqapp's rating filter and
  /// layout switch sit on the heading row instead of a separate toolbar.
  Widget _resultItems(
    BuildContext context,
    _SearchFeed feed,
    List<MediaItem> items,
  ) => BookCollectionView.builder(
    controller: _scrollController,
    key: PageStorageKey((
      'search-results',
      _requestGeneration,
      _tabIndex,
      _shuqiSource,
      _minimumScore,
      _listView,
    )),
    leadingCount: 1,
    trailingCount: 1,
    grid: !_listView,
    physics: const AlwaysScrollableScrollPhysics(),
    padding: EdgeInsets.fromLTRB(
      22,
      _bodyTopInset(context),
      22,
      // Search covers the dock, so only the safe area is cleared (upstream
      // `InlineSearchResults`).
      MediaQuery.paddingOf(context).bottom + 24,
    ),
    itemCount: items.length + 2,
    itemBuilder: (context, index) {
      if (index == 0) {
        return LoadedContentItem(
          index: 0,
          child: _resultsHeading(context, items.length),
        );
      }
      // ID lookups have no pages, so they get no end marker.
      if (index == items.length + 1) {
        return _idQuery == null
            ? _footer(context, feed)
            : const SizedBox(height: 20);
      }
      final item = items[index - 1];
      return LoadedContentItem(
        key: ValueKey((item.kind, item.id)),
        index: index,
        placeholder: _listView
            ? const BookRowSkeleton()
            : const BookGridSkeleton(),
        child: KeyedSubtree(
          key: _resultKey(item),
          child: _listView
              ? SearchNovelRow(
                  key: ValueKey(('search-row', item.kind, item.id)),
                  item: item,
                  onTap: () => _openItem(item),
                )
              : SearchBookGridTile(
                  key: ValueKey(('search-grid', item.kind, item.id)),
                  item: item,
                  onTap: () => _openItem(item),
                ),
        ),
      );
    },
  );

  /// 分类词 + 状态 + 字数 的二次筛选条。任一筛选把结果筛空时,这一行仍然留在
  /// 空态上方,保证还能原地改条件或一键清除。
  Widget _filterBar(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 2, bottom: 4),
    child: Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_filters.tag != null && _filters.tag!.isNotEmpty)
          _filterPill(
            context,
            '分类:${_filters.tag}',
            active: true,
            icon: CupertinoIcons.xmark,
            onTap: () => _setFilters(_filters.copyWith(clearTag: true)),
          ),
        _filterMenu(
          context,
          _SearchPageState._statusLabels[_filters.status] ??
              _SearchPageState._statusLabels[-1]!,
          active: _filters.status >= 0,
          values: _SearchPageState._statusLabels,
          current: _filters.status,
          onSelected: (value) => _setFilters(_filters.copyWith(status: value)),
        ),
        _filterMenu(
          context,
          _SearchPageState._wordLabels[_filters.wordCount] ??
              _SearchPageState._wordLabels[0]!,
          active: _filters.wordCount > 0,
          values: _SearchPageState._wordLabels,
          current: _filters.wordCount,
          onSelected: (value) =>
              _setFilters(_filters.copyWith(wordCount: value)),
        ),
        if (_filters.status >= 0 || _filters.wordCount > 0)
          _filterPill(
            context,
            '清除筛选',
            active: false,
            icon: CupertinoIcons.arrow_counterclockwise,
            onTap: () => _setFilters(SearchFilters(tag: _filters.tag)),
          ),
      ],
    ),
  );

  Widget _filterPill(
    BuildContext context,
    String label, {
    required bool active,
    IconData? icon,
    required VoidCallback onTap,
  }) {
    final palette = AppleBooksPalette.of(context);
    final fill = active
        ? (palette.eink ? Colors.black : palette.accent.withValues(alpha: 0.14))
        : (palette.eink ? Colors.white : palette.secondarySurface);
    final fg = active
        ? (palette.eink ? Colors.white : palette.accentText)
        : palette.secondaryInk;
    return InkWell(
      customBorder: AppleBooksShape.superellipse(AppleBooksShape.pillRadius),
      onTap: onTap,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: fill,
          shape: AppleBooksShape.superellipse(
            AppleBooksShape.pillRadius,
            side: palette.eink && !active
                ? const BorderSide(color: Colors.black, width: 1)
                : BorderSide.none,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
              if (icon != null) ...[
                const SizedBox(width: 4),
                Icon(icon, size: 12, color: fg),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 可点开的筛选胶囊:点一下弹底部选择面板。面板关闭后调用方可能已经
  /// 被销毁(换主题、返回上一页),所以回写前先检查 mounted。
  Widget _filterMenu(
    BuildContext context,
    String label, {
    required bool active,
    required Map<int, String> values,
    required int current,
    required ValueChanged<int> onSelected,
  }) => _filterPill(
    context,
    label,
    active: active,
    icon: CupertinoIcons.chevron_down,
    onTap: () async {
      final picked = await showAppleBooksSheet<int>(
        context: context,
        title: '筛选条件',
        builder: (sheetContext) {
          final sheetPalette = AppleBooksPalette.of(sheetContext);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: AppleBooksGroupedCard(
              backgroundColor: sheetPalette.eink
                  ? Colors.white
                  : sheetPalette.secondarySurface,
              children: [
                for (final entry in values.entries)
                  InkWell(
                    onTap: () => Navigator.of(sheetContext).pop(entry.key),
                    child: SizedBox(
                      height: 48,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                entry.value,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: entry.key == current
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: entry.key == current
                                      ? sheetPalette.accentText
                                      : sheetPalette.ink,
                                ),
                              ),
                            ),
                            if (entry.key == current)
                              Icon(
                                CupertinoIcons.checkmark_alt,
                                size: 18,
                                color: sheetPalette.accentText,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      );
      if (!mounted || picked == null || picked == current) return;
      onSelected(picked);
    },
  );

  Widget _resultsHeading(BuildContext context, int count) {
    final palette = AppleBooksPalette.of(context);
    final secondary = TextStyle(
      color: palette.secondaryInk,
      fontSize: 13,
      height: 1.5,
    );
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Semantics(
                container: true,
                header: true,
                child: Text(
                  // Upstream says 已显示 when results are filtered locally: the
                  // count only covers loaded pages and grows while paging.
                  _idQuery == null &&
                          !_shuqiSource &&
                          (_minimumScore > 0 || _filters.isActive)
                      ? '已显示 $count 个结果'
                      : '找到 $count 个结果',
                  maxLines: 1,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 19,
                    letterSpacing: -0.4,
                    color: palette.ink,
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_shuqiSource)
                    AppText('不提供评分', style: secondary)
                  else
                    SearchScoreFilter(
                      enabled: _idQuery == null,
                      minimumScore: _minimumScore,
                      onChanged: _selectMinimumScore,
                    ),
                  ArchiveIconButton(
                    key: const Key('search-layout-toggle'),
                    tooltip: _listView ? '切换为封面视图' : '切换为列表视图',
                    onPressed: _toggleLayout,
                    icon: ArchiveIcon(
                      _listView
                          ? CupertinoIcons.square_grid_2x2
                          : CupertinoIcons.list_bullet,
                      size: 19,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (_idQuery == null && !_shuqiSource) _filterBar(context),
          if (_idQuery != null)
            Row(
              children: [
                Expanded(child: AppText('按作品 ID 查找', style: secondary)),
                GlassTextButton(
                  compact: true,
                  onPressed: () => _search(_ctrl.text, asKeyword: true),
                  child: const AppText('按关键词搜索'),
                ),
              ],
            )
          else if (!_shuqiSource && _minimumScore > 0)
            AppText('筛选已加载结果，未评分作品不计入；可继续加载更多。', style: secondary),
        ],
      ),
    );
  }

  /// Upstream `FeedFooter`: skeleton while paging, a glass retry/continue
  /// button, and a plain 12sp end marker.
  Widget _footer(BuildContext context, _SearchFeed feed) {
    final style = TextStyle(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      fontSize: 12,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (feed.loading)
            BookCollectionSkeleton(rows: 2, label: '正在加载更多结果', grid: !_listView)
          else if (feed.error != null) ...[
            AppText('加载下一页失败', style: style),
            GlassTextButton(onPressed: _loadMore, child: const AppText('重试')),
          ] else if (_idQuery == null && feed.hasMore)
            GlassTextButton(onPressed: _loadMore, child: const AppText('加载更多'))
          else
            AppText('已经到底了', style: style),
        ],
      ),
    );
  }
}
