part of '../detail_page.dart';

extension _DetailPhoneLayout on _DetailPageState {
  Widget _archiveHeader(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => ArchiveHeaderBar(
      leading: GlassIconButton(
        icon: CupertinoIcons.back,
        label: '返回',
        onPressed: () => Navigator.maybePop(context),
      ),
      title: FittedBox(
        fit: BoxFit.scaleDown,
        child: AppText(
          _pageTitle,
          key: const Key('detail_page_title'),
          style: const TextStyle(
            fontSize: 18,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      actions: [
        if (_isBook && _allChapters.isNotEmpty && constraints.maxWidth >= 360)
          GlassIconButton(
            key: const Key('detail_action_ai'),
            icon: CupertinoIcons.sparkles,
            label: '本书 AI 阅读优化',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => AiBookSettingsPage(
                  bookId: _contentId,
                  title: widget.item.title,
                  chapters: _allChapters,
                ),
              ),
            ),
          ),
        if (_isBook)
          GlassIconButton(
            key: const Key('detail_action_听书'),
            icon: CupertinoIcons.headphones,
            label: '听书',
            onPressed: _openListening,
          ),
        if (_isBook)
          GlassIconButton(
            key: const Key('detail_action_下载'),
            icon: _downloadProgress == null
                ? CupertinoIcons.cloud_download
                : CupertinoIcons.arrow_down_circle,
            label: '缓存图书',
            onPressed: _showDownloadSheet,
          ),
        ValueListenableBuilder<({int completed, int total})?>(
          valueListenable: _downloadProgressNotifier,
          builder: (context, progress, _) {
            if (progress == null) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox.square(
                key: const Key('detail_download_progress'),
                dimension: 16,
                // Determinate: a running whole-book batch must not keep an endless
                // animation (and pumpAndSettle) alive.
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  value: progress.total == 0
                      ? 0
                      : progress.completed / progress.total,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            );
          },
        ),
      ],
    ),
  );

  String get _shelfLabel => _inShelf ? '移出书架' : '加入书架';

  /// Phone body: upstream `DetailPage.build` — one scroll view with the
  /// identity block, sections and the inline catalogue, plus the bottom dock.
  Widget _phoneBody(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final edge = MediaQuery.sizeOf(context).width >= 700 ? 40.0 : 24.0;
    final geometry = glassActionDockGeometry(
      context,
      primary: _readBarLabel,
      secondary: _shelfLabel,
    );
    final entries = !_loading && _supported
        ? detailArchiveContents(
            chapters: _allChapters,
            volumes: _volumes,
            expandedVolumes: _expandedVolumes,
            reversed: _catalogueReversed,
          )
        : const <DetailContentsEntry>[];
    return Stack(
      children: [
        _ambientWash(
          HomePalette.of(context),
          height: safe.top + FrostedHeader.toolbarHeight + 280,
        ),
        Positioned.fill(
          child: DefaultTextStyle.merge(
            style: const TextStyle(letterSpacing: 0),
            child: RefreshIndicator(
              onRefresh: _load,
              color: Theme.of(context).colorScheme.onSurface,
              backgroundColor: Theme.of(context).colorScheme.surface,
              child: CustomScrollView(
                key: const Key('detail_scroll'),
                controller: _scroll,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      edge + safe.left,
                      safe.top + FrostedHeader.toolbarHeight + 24,
                      edge + safe.right,
                      0,
                    ),
                    sliver: SliverToBoxAdapter(child: _phoneIntro(context)),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      edge + safe.left,
                      0,
                      edge + safe.right,
                      0,
                    ),
                    sliver: SliverList.builder(
                      itemCount: entries.length,
                      itemBuilder: (context, index) =>
                          _directoryEntry(entries[index]),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(height: geometry.extent + 20),
                  ),
                ],
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: DetailArchiveDockUnderlay(height: geometry.extent),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              DockLayout.actionSideInset + safe.left,
              0,
              DockLayout.actionSideInset + safe.right,
              DockLayout.bottomPaddingOf(context, viewPadding: true),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: DockLayout.actionMaxWidth,
              ),
              child: ValueListenableBuilder<int>(
                valueListenable: ShelfStore.instance.listenable,
                builder: (context, _, _) => DetailArchiveDock(
                  primaryLabel: _readBarLabel,
                  primaryIcon: CupertinoIcons.play_fill,
                  onPrimary: _supported && !_loading && _allChapters.isNotEmpty
                      ? _openLastPosition
                      : null,
                  primaryLoading: _opening,
                  secondaryLabel: _shelfLabel,
                  secondaryIcon: _inShelf
                      ? CupertinoIcons.bookmark_fill
                      : CupertinoIcons.bookmark,
                  onSecondary: _supported && !_loading ? _toggleShelf : null,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _phoneIntro(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final summary = _bookDetail?.abstract.isNotEmpty == true
        ? _bookDetail!.abstract
        : extractMediaDescription(_detail);
    final tags = _bookDetail?.tags ?? const <String>[];
    final hasReviews =
        _comments.comments.isNotEmpty || _comments.totalCount > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DetailArchiveIdentity(
          item: widget.item,
          detail: _bookDetail,
          onOpenAuthor: _openAuthorAction,
          lastChapterTitle: _latestChapterTitle,
          sourceLabel: _sourceLabel,
          chapterCount: _allChapters.isNotEmpty ? _allChapters.length : null,
        ),
        if (!_supported) ...[
          const SizedBox(height: 28),
          _stateCard(
            icon: LucideIcons.file_question_mark,
            title: '暂不支持此内容类型',
            message: '可以返回继续发现其他故事。',
          ),
        ] else if (_loading) ...[
          const SizedBox(height: 28),
          const SizedBox(
            height: 310,
            width: double.infinity,
            child: LoadingSkeleton(
              layout: SkeletonLayout.detail,
              label: '正在加载书籍与目录',
            ),
          ),
          const SizedBox(height: 18),
          AppText(
            '正在加载书籍与目录',
            style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
          ),
        ] else ...[
          if (tags.isNotEmpty) ...[
            const SizedBox(height: 20),
            DetailArchiveTags(tags: tags),
          ],
          if (summary.trim().isNotEmpty) ...[
            const SizedBox(height: 28),
            DetailArchiveSynopsis(
              text: summary,
              expanded: _synopsisExpanded,
              onExpandedChanged: _setSynopsisExpanded,
            ),
          ],
          if (_detailError != null) ...[
            const SizedBox(height: 24),
            DetailInlineError(message: _detailError!, onRetry: _load),
          ],
          if (hasReviews || _reviewsError != null || _canWriteReview) ...[
            const SizedBox(height: 28),
            _phoneCard(
              context,
              child: _reviewsSection(
                HomePalette.of(context),
                hasReviews: hasReviews,
                showEmpty: true,
                flush: true,
              ),
            ),
          ],
          // Baseline order: 简介 → 目录预览 → 书评 → ID. The inline catalogue
          // replaces the preview, so the ID row stays above the catalogue
          // heading (and after the reviews) to remain reachable on long books.
          const SizedBox(height: 30),
          DetailIdRow(id: _contentId),
          const SizedBox(height: 30),
          DetailArchiveContentsHeading(
            countLabel: _directoryCountLabel,
            reversed: _catalogueReversed,
            onToggleOrder: _allChapters.length < 2
                ? null
                : _toggleCatalogueOrder,
            onOpenSheet: _allChapters.isEmpty ? null : _openDirectory,
            progress: _archiveProgress,
          ),
          if (_directoryError != null)
            DetailInlineError(message: _directoryError!, onRetry: _load)
          else if (_allChapters.isEmpty)
            AppText('暂无章节', style: TextStyle(color: scheme.onSurfaceVariant)),
        ],
      ],
    );
  }

  /// `5 卷 · 146 章` — the one place the catalogue count appears.
  String get _directoryCountLabel {
    final volumes = _volumes.where((volume) => volume.title.isNotEmpty).length;
    return '${volumes > 0 ? '$volumes 卷 · ' : ''}${_allChapters.length} $_chapterUnit';
  }

  /// fqapp keeps its readout (`23 / 146` + `已读 16% · 3 天前`) beside the
  /// ported heading; upstream's separate resume box would duplicate it.
  Widget? get _archiveProgress {
    final index = _resumeIndex;
    if (index == null || _allChapters.isEmpty) {
      return null;
    }
    final number = (index + 1).clamp(1, _allChapters.length);
    final percent = (number / _allChapters.length * 100).round();
    final time = _resumeTimeLabel();
    return DetailArchiveProgress(
      number: number,
      total: _allChapters.length,
      percent: percent,
      label: time == null || time.isEmpty
          ? '已读 $percent%'
          : '已读 $percent% · $time',
    );
  }

  Widget _emptyReviews(HomePalette palette) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text('还没有读者评论', style: TextStyle(color: palette.muted, fontSize: 13)),
        if (_canWriteReview) ...[
          const SizedBox(height: 8),
          TextButton(
            key: const Key('detail_reviews_write_empty'),
            onPressed: _writeReview,
            child: const Text('写书评'),
          ),
        ],
      ],
    ),
  );

  Widget _loadingView(HomePalette palette) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const DetailSkeleton(),
      Padding(
        padding: const EdgeInsets.fromLTRB(homeGutter, 18, homeGutter, 24),
        child: Text(
          '正在加载书籍与目录',
          style: TextStyle(color: palette.muted, fontSize: 13),
        ),
      ),
    ],
  );

  Widget _stateCard({
    required IconData icon,
    required String title,
    required String message,
  }) {
    final palette = HomePalette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: ShapeDecoration(
        color: palette.surface,
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.cardRadius,
          side: BorderSide(color: palette.line, width: palette.eink ? 1 : 0.5),
        ),
      ),
      child: Column(
        children: [
          Icon(icon, color: palette.muted, size: 30),
          const SizedBox(height: 14),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: palette.ink,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.muted, fontSize: 13, height: 1.6),
          ),
        ],
      ),
    );
  }

  /// Opens the author's home. The author id is required; the row hides the
  /// affordance when the payload carried none.
}
