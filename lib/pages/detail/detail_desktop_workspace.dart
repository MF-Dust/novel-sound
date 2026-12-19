part of '../detail_page.dart';

extension _DetailDesktopWorkspace on _DetailPageState {
  Widget _desktopWorkspacePanel(
    AppleBooksPalette palette,
    Widget child, {
    Key? key,
  }) => Material(
    key: key,
    color: palette.surface,
    clipBehavior: Clip.antiAlias,
    shape: AppleBooksShape.superellipse(
      AppleBooksShape.cardRadius,
      side: BorderSide(color: palette.separator, width: 0.5),
    ),
    child: child,
  );

  Widget _desktopWorkspaceHeader(AppleBooksPalette palette) =>
      _desktopWorkspacePanel(
        palette,
        Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DetailHero(
                item: widget.item,
                detail: _bookDetail,
                onOpenAuthor: _openAuthorAction,
                lastChapterTitle: _latestChapterTitle,
                chapterCount: _allChapters.isNotEmpty
                    ? _allChapters.length
                    : null,
                desktop: true,
                compactDesktop: MediaQuery.sizeOf(context).width < 1100,
                horizontalDesktop: true,
              ),
              const SizedBox(height: 16),
              Divider(height: 1, color: palette.separator),
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 16,
                runSpacing: 8,
                children: [
                  ValueListenableBuilder<int>(
                    valueListenable: ShelfStore.instance.listenable,
                    builder: (context, _, _) => DetailShelfPill(
                      inShelf: _inShelf,
                      enabled: !_loading && _supported,
                      onTap: _toggleShelf,
                      keyName: 'detail_shelf_button_desktop',
                    ),
                  ),
                  DetailIdRow(id: _contentId, compact: true),
                ],
              ),
            ],
          ),
        ),
        key: const Key('desktop_detail_masthead'),
      );

  Widget _desktopWorkspaceResume(AppleBooksPalette palette) {
    final index = _resumeIndex;
    final progress = _archiveProgress;
    final chapter = index != null && index >= 0 && index < _allChapters.length
        ? _allChapters[index].title
        : _directoryCountLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          index == null ? '尚未开始' : '接着上次读到的地方',
          style: TextStyle(
            color: palette.secondaryInk,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            letterSpacing: .3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          chapter,
          key: const Key('desktop_detail_resume_title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.ink,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
        ...?(progress == null
            ? null
            : <Widget>[const SizedBox(height: 8), progress]),
      ],
    );
  }

  Widget _desktopWorkspaceListenButton(AppleBooksPalette palette) =>
      OutlinedButton.icon(
        key: const Key('detail_listen_button_desktop'),
        onPressed: _loading || _allChapters.isEmpty ? null : _openListening,
        style: detailOutlineButtonStyle(
          palette,
          minimumSize: const Size(108, 50),
        ),
        icon: const Icon(LucideIcons.headphones, size: 16),
        label: const Text('听书'),
      );

  Widget _desktopWorkspaceDownloadButton(AppleBooksPalette palette) =>
      OutlinedButton.icon(
        key: const Key('detail_download_button_desktop'),
        onPressed: _loading || _allChapters.isEmpty ? null : _toggleDownload,
        style: detailOutlineButtonStyle(
          palette,
          minimumSize: const Size(108, 50),
        ),
        icon: const Icon(LucideIcons.download, size: 16),
        label: Text(_downloadProgress == null ? '下载' : '下载中'),
      );

  Widget _desktopWorkspaceActions(
    AppleBooksPalette palette, {
    required bool stacked,
  }) {
    final primary = FilledButton.icon(
      key: const Key('detail_read_button_desktop'),
      onPressed: _opening || _loading || _allChapters.isEmpty
          ? null
          : () => unawaited(_openLastPosition()),
      style: detailPrimaryButtonStyle(
        palette,
        minimumSize: const Size.fromHeight(50),
      ),
      icon: Icon(homeKindIcon(widget.item.kind), size: 18),
      label: Text(
        _opening ? '正在打开…' : _readBarLabel,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          primary,
          if (_isBook) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: _desktopWorkspaceListenButton(palette)),
                const SizedBox(width: 8),
                Expanded(child: _desktopWorkspaceDownloadButton(palette)),
              ],
            ),
          ],
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(width: 204, child: primary),
        if (_isBook) ...[
          const SizedBox(width: 8),
          _desktopWorkspaceListenButton(palette),
          const SizedBox(width: 8),
          _desktopWorkspaceDownloadButton(palette),
        ],
      ],
    );
  }

  Widget _desktopWorkspaceActionStrip(AppleBooksPalette palette) =>
      _desktopWorkspacePanel(
        palette,
        Padding(
          padding: const EdgeInsets.all(16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked = constraints.maxWidth < 940;
              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _desktopWorkspaceResume(palette),
                    const SizedBox(height: 14),
                    _desktopWorkspaceActions(palette, stacked: true),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 20),
                      child: _desktopWorkspaceResume(palette),
                    ),
                  ),
                  _desktopWorkspaceActions(palette, stacked: false),
                ],
              );
            },
          ),
        ),
        key: const Key('desktop_detail_actions'),
      );

  Widget _desktopWorkspaceSynopsis(AppleBooksPalette palette) {
    final hasReviews =
        _comments.comments.isNotEmpty || _comments.totalCount > 0;
    return _desktopWorkspacePanel(
      palette,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppleBooksSectionHeader(
            title: '作品简介',
            padding: EdgeInsets.fromLTRB(20, 18, 20, 12),
          ),
          Divider(height: 0.5, thickness: 0.5, color: palette.separator),
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: _detailError == null
                ? DetailDescription(
                    text: _synopsisText,
                    desktop: true,
                    showHeader: false,
                    expanded: _synopsisExpanded,
                    onExpandedChanged: _setSynopsisExpanded,
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: homeGutter),
                    child: DetailInlineError(
                      message: _detailError!,
                      onRetry: _load,
                    ),
                  ),
          ),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Divider(
              height: 0.5,
              thickness: 0.5,
              color: palette.separator,
            ),
          ),
          if (_reviewsError != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _reviewsSection(
                palette,
                hasReviews: false,
                showEmpty: true,
                flush: true,
              ),
            )
          else if (hasReviews)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _reviewsSection(
                palette,
                hasReviews: true,
                showEmpty: false,
                flush: true,
              ),
            )
          else ...[
            AppleBooksSectionHeader(
              title: '读者书评',
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
              action: Text(
                '暂无',
                style: TextStyle(color: palette.secondaryInk, fontSize: 12),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: _emptyReviews(palette),
            ),
          ],
        ],
      ),
      key: const Key('desktop_detail_synopsis'),
    );
  }

  Widget _desktopWorkspaceDirectory() => DesktopDetailDirectory(
    chapters: _allChapters,
    currentIndex: _resumeIndex,
    countLabel: _directoryCountLabel,
    reversed: _catalogueReversed,
    orderSaving: _catalogueOrderSaving,
    error: _directoryError,
    retrying: _directoryRetrying,
    onRetry: _directoryError == null ? null : _retryDirectory,
    onToggleOrder: _toggleCatalogueOrder,
    onSelected: (index) => unawaited(_openChapter(_allChapters[index])),
    onOpenAll: _openDirectory,
  );

  Widget _desktopWorkspaceCards(
    AppleBooksPalette palette, {
    required bool compact,
  }) => LayoutBuilder(
    builder: (context, constraints) {
      if (compact || constraints.maxWidth < 900) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _desktopWorkspaceSynopsis(palette),
            const SizedBox(height: 16),
            _desktopWorkspaceDirectory(),
          ],
        );
      }
      return Row(
        key: const Key('desktop_detail_workspace_columns'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 9, child: _desktopWorkspaceSynopsis(palette)),
          const SizedBox(width: 16),
          Expanded(flex: 11, child: _desktopWorkspaceDirectory()),
        ],
      );
    },
  );

  Widget _desktopReadingWorkspace(AppleBooksPalette palette) {
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 1100;
    final child = !_supported
        ? _stateCard(
            icon: LucideIcons.file_question_mark,
            title: '暂不支持此内容类型',
            message: '可以返回继续发现其他故事。',
          )
        : _loading
        ? _loadingView(palette)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _desktopWorkspaceHeader(palette),
              const SizedBox(height: 14),
              _desktopWorkspaceActionStrip(palette),
              const SizedBox(height: 18),
              _desktopWorkspaceCards(palette, compact: compact),
            ],
          );
    return Stack(
      children: [
        _ambientWash(palette, height: 320),
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1240),
            child: RefreshIndicator(
              onRefresh: _load,
              color: AppleBooksPalette.accentLight,
              backgroundColor: palette.surface,
              child: SingleChildScrollView(
                key: Key(
                  compact
                      ? 'desktop-detail-compact'
                      : 'desktop-detail-workspace',
                ),
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  compact ? 16 : 24,
                  compact ? 16 : 24,
                  compact ? 16 : 24,
                  32,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 桌面两栏布局的左栏卡片（PR #104 评审原型）：封面、书名、元信息、书架/刷新
  /// 和主操作全部收进一张白卡，主按钮不再横跨整个窗口底部。
  Widget _desktopSideCard(AppleBooksPalette palette, {bool compact = false}) {
    return Material(
      color: palette.surface,
      clipBehavior: Clip.antiAlias,
      shape: AppleBooksShape.superellipse(
        AppleBooksShape.cardRadius,
        side: BorderSide(color: palette.separator, width: 0.5),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                ValueListenableBuilder<int>(
                  valueListenable: ShelfStore.instance.listenable,
                  builder: (context, _, _) => DetailShelfPill(
                    inShelf: _inShelf,
                    enabled: !_loading && _supported,
                    onTap: _toggleShelf,
                    keyName: 'detail_shelf_button_desktop',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            DetailHero(
              item: widget.item,
              detail: _bookDetail,
              onOpenAuthor: _openAuthorAction,
              lastChapterTitle: _latestChapterTitle,
              chapterCount: _allChapters.isNotEmpty
                  ? _allChapters.length
                  : null,
              desktop: true,
              compactDesktop: compact,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              key: const Key('detail_read_button_desktop'),
              onPressed: _opening || _loading || _allChapters.isEmpty
                  ? null
                  : () => unawaited(_openLastPosition()),
              style: detailPrimaryButtonStyle(
                palette,
                minimumSize: const Size.fromHeight(50),
              ),
              icon: Icon(homeKindIcon(widget.item.kind), size: 18),
              label: Text(
                _opening ? '正在打开…' : _readBarLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_isBook) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('detail_listen_button_desktop'),
                      onPressed: _loading || _allChapters.isEmpty
                          ? null
                          : _openListening,
                      style: detailOutlineButtonStyle(
                        palette,
                        minimumSize: const Size.fromHeight(50),
                      ),
                      icon: const Icon(LucideIcons.headphones, size: 16),
                      label: const Text('听书'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('detail_download_button_desktop'),
                      onPressed: _loading || _allChapters.isEmpty
                          ? null
                          : _toggleDownload,
                      style: detailOutlineButtonStyle(
                        palette,
                        minimumSize: const Size.fromHeight(50),
                      ),
                      icon: const Icon(LucideIcons.download, size: 16),
                      label: Text(_downloadProgress == null ? '下载' : '下载中'),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            DetailIdRow(id: _contentId, compact: true),
          ],
        ),
      ),
    );
  }

  /// Masthead metadata, author, stats, summary, tags, catalog and reviews —
  /// the section order of the official detail page.
  /// 右栏分节（PR #104 评审原型）：桌面宽屏下把「简介 / 目录 / 评论」拆成可切换
  /// 的三节，避免两百多章的目录把详情页拉成一条长滚动；移动端仍按官方顺序整列
  /// 铺开，行为不变。

  Widget _desktopPanel(AppleBooksPalette palette, Widget child) {
    return Material(
      key: const Key('desktop-detail-panel'),
      color: palette.surface,
      clipBehavior: Clip.antiAlias,
      shape: AppleBooksShape.superellipse(
        AppleBooksShape.cardRadius,
        side: BorderSide(color: palette.separator, width: 0.5),
      ),
      child: child,
    );
  }

  /// Windows 工作区:左边一张资料卡,右边一张内容面板,两栏整组居中。
  ///
  /// 旧版把内容列钉在 760 并居中,宽屏下右侧空出一条;>=1400 的第三栏又只剩两枚
  /// 与资料卡重复的标签,一并去掉。现在内容列随窗口放大(>=1400 给 900,其余
  /// 840),两栏从同一条顶边起算,整组居中而不是内容列居中。
  Widget _desktopBackBar(AppleBooksPalette palette) => SafeArea(
    bottom: false,
    child: Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: palette.canvas,
        border: Border(
          bottom: BorderSide(color: palette.separator, width: 0.5),
        ),
      ),
      child: Row(
        children: [
          Semantics(
            button: true,
            label: '返回',
            excludeSemantics: true,
            child: HomePressable(
              key: const Key('desktop_detail_back'),
              semanticLabel: '返回',
              borderRadius: BorderRadius.circular(8),
              onTap: () => Navigator.maybePop(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.back,
                      size: 18,
                      color: palette.accentText,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      '返回',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: palette.accentText,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _pageTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: palette.ink,
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _desktopBody(AppleBooksPalette palette) {
    final content = _desktopBodyContent(palette);
    if (DesktopShellScope.hasFrameOf(context) || !Navigator.canPop(context)) {
      return content;
    }
    return Column(
      children: [
        _desktopBackBar(palette),
        Expanded(child: content),
      ],
    );
  }

  Widget _desktopBodyContent(AppleBooksPalette palette) {
    if (_isBook) return _desktopReadingWorkspace(palette);
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 1400;
    final sideWidth = wide ? 360.0 : 320.0;
    final contentMax = wide ? 900.0 : 840.0;
    // 面板可用高度:窗口高减去上下留白;目录节用它把面板撑到窗口底边。
    final panelMinHeight = (size.height - 56).clamp(320.0, 1200.0);
    Widget body({double panelMinHeight = 0}) => !_supported
        ? _stateCard(
            icon: LucideIcons.file_question_mark,
            title: '暂不支持此内容类型',
            message: '可以返回继续发现其他故事。',
          )
        : _loading
        ? _loadingView(palette)
        : _content(palette, panelMinHeight: panelMinHeight);
    Widget mainScroll() => RefreshIndicator(
      onRefresh: _load,
      color: AppleBooksPalette.accentLight,
      backgroundColor: palette.surface,
      child: SingleChildScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 32),
        child: body(panelMinHeight: panelMinHeight),
      ),
    );
    if (size.width < 1000) {
      return Stack(
        children: [
          _ambientWash(palette, height: 320),
          RefreshIndicator(
            onRefresh: _load,
            color: AppleBooksPalette.accentLight,
            backgroundColor: palette.surface,
            child: SingleChildScrollView(
              key: const Key('desktop-detail-compact'),
              controller: _scroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _desktopSideCard(palette, compact: true),
                  const SizedBox(height: 24),
                  body(),
                ],
              ),
            ),
          ),
        ],
      );
    }
    return Stack(
      children: [
        _ambientWash(palette, height: 320),
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: sideWidth + 24 + contentMax + 48,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
              child: Row(
                key: Key(wide ? 'desktop-detail-wide' : 'desktop-detail-two'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: sideWidth,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(bottom: 32),
                      child: _desktopSideCard(palette),
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: contentMax),
                        child: mainScroll(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 内容面板:分节栏(标签 + 当前分节摘要 + 细线)与其下的正文合成一张卡。
  Widget _content(AppleBooksPalette palette, {double panelMinHeight = 0}) {
    final hasReviews =
        _comments.comments.isNotEmpty || _comments.totalCount > 0;
    // 分节栏右侧只放正文没有的读数;章节总数由目录列自己给出。
    final summary = _desktopSection == 2 && _comments.totalCount > 0
        ? '共 ${_comments.totalCount} 条书评'
        : '';
    // 只有长列表的目录节把面板撑到窗口底边;简介是一段话,面板随内容收边,
    // 免得留一张半空的卡。
    final stretch = _desktopSection == 1 ? panelMinHeight : 0.0;
    final edge = MediaQuery.sizeOf(context).width >= 1000 ? 20.0 : 16.0;
    return _desktopPanel(
      palette,
      ConstrainedBox(
        constraints: BoxConstraints(minHeight: stretch),
        child: Padding(
          padding: EdgeInsets.fromLTRB(edge, edge - 6, edge, edge),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: _desktopSectionTabs(palette)),
                  if (summary.isNotEmpty)
                    Text(
                      summary,
                      key: const Key('detail_section_summary'),
                      style: TextStyle(
                        color: palette.secondaryInk,
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Divider(height: 1, thickness: 1, color: palette.separator),
              const SizedBox(height: 16),
              ...switch (_desktopSection) {
                1 => _desktopDirectoryTab(palette, stretch),
                2 => <Widget>[
                  _reviewsSection(
                    palette,
                    hasReviews: hasReviews,
                    showEmpty: true,
                  ),
                ],
                _ => <Widget>[_introSection(palette, desktop: true)],
              },
            ],
          ),
        ),
      ),
    );
  }

  /// `3 天前` — when the saved place was written, muted in 目录 progress.
  String? _resumeTimeLabel() {
    final time = _resumeTime;
    if (time == null) return null;
    final date = DateTime.fromMillisecondsSinceEpoch(time);
    final diff = DateTime.now().difference(date);
    if (diff.isNegative || diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    return '${date.month}月${date.day}日';
  }

  Widget _introSection(AppleBooksPalette palette, {bool desktop = false}) {
    final section = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_detailError != null) ...[
          const DetailSectionHeader(title: '简介'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: homeGutter),
            child: DetailInlineError(message: _detailError!, onRetry: _load),
          ),
        ] else ...[
          DetailDescription(
            text: _synopsisText,
            desktop: desktop,
            expanded: _synopsisExpanded,
            onExpandedChanged: _setSynopsisExpanded,
          ),
        ],
      ],
    );
    if (!desktop) return section;
    // 桌面面板比手机宽:绑住简介的行宽,一行别排到五六十个汉字。
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: section,
      ),
    );
  }

  /// The newest chapter for the hero's `更新至 …` line: the payload's own
  /// title first, then the last catalogue entry.
  String? get _latestChapterTitle {
    final payload = _bookDetail?.lastChapterTitle.trim() ?? '';
    if (payload.isNotEmpty) return payload;
    if (_allChapters.isEmpty) return null;
    final title = _allChapters.last.title.trim();
    return title.isEmpty ? null : title;
  }

  Widget _reviewsSection(
    AppleBooksPalette palette, {
    required bool hasReviews,
    required bool showEmpty,
    bool flush = false,
  }) {
    if (_reviewsError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!flush)
            const DetailSectionHeader(title: '书评')
          else
            const AppleBooksSectionHeader(title: '书评'),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: flush ? 0 : homeGutter),
            child: DetailInlineError(
              message: _reviewsError!,
              onRetry: _retryReviews,
            ),
          ),
        ],
      );
    }
    if (!hasReviews) {
      return showEmpty ? _emptyReviews(palette) : const SizedBox.shrink();
    }
    return DetailReviews(
      page: _comments,
      detail: _bookDetail,
      bookId: _contentId,
      onLoadMore: _comments.hasMore ? _loadMoreComments : null,
      onOpenAll: _openAllReviews,
      onWriteReview: _canWriteReview ? _writeReview : null,
      loadingMore: _commentsLoadingMore,
      flush: flush,
    );
  }

  /// 在线（未注入自有 loader）且拿到了作品 id 才有发表入口。
  bool get _canWriteReview =>
      widget.directoryLoader == null && _contentId.isNotEmpty;

  /// 内嵌目录:面板撑满窗口时目录跟着铺到底,不再在面板下留一截空白。
  List<Widget> _desktopDirectoryTab(
    AppleBooksPalette palette,
    double panelMinHeight,
  ) => [
    DecoratedBox(
      decoration: ShapeDecoration(
        color: palette.canvas,
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.cardRadius,
          side: BorderSide(color: palette.separator, width: 0.5),
        ),
      ),
      child: AppleBooksClip(
        radius: AppleBooksShape.cardRadius,
        child: SizedBox(
          height: panelMinHeight > 0
              ? (panelMinHeight - 100).clamp(260.0, 900.0)
              : (MediaQuery.sizeOf(context).height - 280).clamp(260.0, 640.0),
          child: DesktopChapterSidebar(
            width: double.infinity,
            showBorder: false,
            backgroundColor: palette.canvas,
            chapterUnit: _chapterUnit,
            chapters: _allChapters,
            currentIndex: _resumeIndex ?? -1,
            onSelected: (index) => unawaited(_openChapter(_allChapters[index])),
          ),
        ),
      ),
    ),
  ];
}
