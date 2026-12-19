import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/rank.dart';
import '../services/api_client.dart';
import '../services/desktop_platform.dart';
import '../services/rank_cache.dart';
import '../services/user_facing_error.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/desktop_shell_scope.dart';
import '../widgets/home/home_back_button.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_media_card.dart' show StoryCover;
import '../widgets/home/home_shelf.dart' show homeGutter;
import '../widgets/home/home_stream_footer.dart';
import '../widgets/rank/rank_state_view.dart';
import '../widgets/rank/rank_tabs.dart';
import 'detail_page.dart';

/// Rank board: pick a rank and a category, then browse the ranked works.
///
/// Note: where the catalogue and the rank id come from — see
/// .agents/notes/implemented/feature/2026-09-11-discovery-pages.md
class RankPage extends StatefulWidget {
  const RankPage({super.key});

  @override
  State<RankPage> createState() => _RankPageState();
}

class _RankPageState extends State<RankPage> {
  RankCatalog _catalog = RankCatalog.empty;
  RankBoard _page = RankBoard.empty;
  bool _loading = true;
  bool _loadingMore = false;

  /// 空榜与失败分开：空榜是「这个榜确实没有内容」，用空态；只有真正
  /// 的请求失败才走错误态和重试。
  bool _empty = false;
  String? _error;
  String? _loadMoreError;
  int _rankIndex = 0;
  int _categoryIndex = 0;
  int _generation = 0;

  RankTab? get _rank =>
      _rankIndex < _catalog.tabs.length ? _catalog.tabs[_rankIndex] : null;

  RankCategory? get _category => _categoryIndex < _catalog.categories.length
      ? _catalog.categories[_categoryIndex]
      : null;

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    await RankCache.instance.warmUp();
    if (!mounted || generation != _generation) return;
    final snapshot = RankCache.instance.loadCatalog();
    if (snapshot != null && RankCache.isFresh(snapshot.savedAt)) {
      setState(() => _catalog = snapshot.catalog);
      return _loadFirst(generation);
    }
    var catalog = RankCatalog.empty;
    try {
      catalog = await ApiClient.instance.rankCatalog();
    } catch (_) {
      // The loader normally swallows failures; a stale cache still applies.
    }
    if (!mounted || generation != _generation) return;
    if (catalog.isEmpty) {
      // A failed refresh falls back to the stored catalogue instead of an
      // error page; the board below keeps its own cached content too.
      if (snapshot == null) {
        setState(() {
          _loading = false;
          _error = '排行榜暂时不可用';
        });
        return;
      }
      catalog = snapshot.catalog;
    } else {
      unawaited(RankCache.instance.saveCatalog(catalog));
    }
    setState(() => _catalog = catalog);
    await _loadFirst(generation);
  }

  Future<RankBoard> _fetch({required int offset, required int startAt}) {
    final rank = _rank;
    if (rank == null) return Future.value(RankBoard.empty);
    final categoryId = _category?.id ?? 0;
    return ApiClient.instance.rankBoard(
      rankId: _catalog.rankId,
      algo: rank.algo,
      categoryId: categoryId,
      offset: offset,
      startAt: startAt,
    );
  }

  Future<void> _loadFirst(int generation) async {
    final rank = _rank;
    // Stale-while-revalidate on the first page: a snapshot renders immediately
    // (fresh ones skip the network entirely), the refresh replaces it.
    final snapshot = rank == null
        ? null
        : RankCache.instance.loadBoard(
            rankId: _catalog.rankId,
            algo: rank.algo,
            categoryId: _category?.id ?? 0,
          );
    if (snapshot != null) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _page = snapshot.board;
        _loading = false;
        _loadingMore = false;
        _loadMoreError = null;
        _empty = snapshot.board.isEmpty;
        _error = null;
      });
      if (RankCache.isFresh(snapshot.savedAt)) {
        return;
      }
    } else {
      setState(() {
        // A failed request must not show the previous category under this tab.
        _page = RankBoard.empty;
        _loading = true;
        _loadingMore = false;
        _loadMoreError = null;
        _empty = false;
        _error = null;
      });
    }
    try {
      final page = await _fetch(offset: 0, startAt: 1);
      if (!mounted || generation != _generation) return;
      setState(() {
        _page = page;
        _loading = false;
        _empty = page.isEmpty;
        _error = null;
      });
      unawaited(
        RankCache.instance.saveBoard(
          rankId: _catalog.rankId,
          algo: rank?.algo ?? 0,
          categoryId: _category?.id ?? 0,
          board: page,
        ),
      );
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        // A cached list stays on screen; the error page only takes over
        // when there was nothing to show.
        if (_page.isEmpty) _error = userFacingError(error);
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loading || !_page.hasMore || _page.isEmpty) return;
    final generation = _generation;
    setState(() {
      _loadingMore = true;
      _loadMoreError = null;
    });
    try {
      final next = await _fetch(
        offset: _page.entries.length,
        startAt: _page.entries.length + 1,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _page = RankBoard(
          entries: [..._page.entries, ...next.entries],
          hasMore: next.hasMore,
        );
        _loadingMore = false;
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _loadingMore = false;
          _loadMoreError = userFacingError(error);
        });
      }
    }
  }

  void _selectRank(int index) {
    if (index == _rankIndex) return;
    setState(() => _rankIndex = index);
    unawaited(_loadFirst(++_generation));
  }

  void _selectCategory(int index) {
    if (index == _categoryIndex) return;
    setState(() => _categoryIndex = index);
    unawaited(_loadFirst(++_generation));
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final hairline = palette.eink ? 1.0 : 0.5;
    final inDesktopFrame =
        isWindowsDesktop && DesktopShellScope.hasFrameOf(context);
    final hasFilters =
        _catalog.tabs.isNotEmpty || _catalog.categories.isNotEmpty;

    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        automaticallyImplyLeading: false,
        leadingWidth: inDesktopFrame ? null : 56,
        leading: inDesktopFrame
            ? null
            : const Padding(
                padding: EdgeInsets.only(left: 10),
                child: Center(child: HomeBackButton()),
              ),
        centerTitle: !inDesktopFrame,
        titleSpacing: inDesktopFrame ? homeGutter : null,
        title: Text(
          '排行榜',
          style: AppleBooksTypography.navBarTitleFor(context).copyWith(color: palette.ink),
        ),
        bottom: !hasFilters
            ? PreferredSize(
                preferredSize: Size.fromHeight(hairline),
                child: Divider(
                  height: hairline,
                  thickness: hairline,
                  color: palette.separator,
                ),
              )
            : null,
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: AppleBooksLayout.isMacOS(context) ? 1240 : 840,
          ),
          child: Column(
            children: [
              if (_catalog.tabs.isNotEmpty)
                RankBoardTabs(
                  tabs: _catalog.tabs,
                  selectedIndex: _rankIndex,
                  onSelect: _selectRank,
                ),
              if (_catalog.categories.isNotEmpty)
                RankCategoryChips(
                  categories: _catalog.categories,
                  selectedIndex: _categoryIndex,
                  onSelect: _selectCategory,
                ),
              if (hasFilters)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Divider(
                    height: hairline,
                    thickness: hairline,
                    color: palette.separator,
                  ),
                ),
              Expanded(child: _body(palette)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(AppleBooksPalette palette) {
    if (_loading) {
      return Center(
        child: CircularProgressIndicator(color: palette.accentGraphic),
      );
    }
    if (_error != null) {
      return RankStateView(
        key: const Key('rank_retry'),
        icon: LucideIcons.cloud_off,
        title: _error!,
        actionLabel: '重试',
        // Re-runs the whole bootstrap: when the catalogue itself failed
        // there is no rank to reload, so a page-only retry would no-op.
        onAction: () => unawaited(_bootstrap()),
      );
    }
    if (_empty) {
      return RankStateView(
        key: const Key('rank_empty'),
        icon: LucideIcons.trophy,
        title: '该榜单暂无内容',
        message: '换个榜单或分类看看',
        actionLabel: '刷新',
        onAction: () => unawaited(_loadFirst(++_generation)),
      );
    }
    final hasFooter = _loadingMore || _loadMoreError != null || !_page.hasMore;
    final hairline = palette.eink ? 1.0 : 0.5;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        final metrics = notification.metrics;
        if (metrics.axis == Axis.vertical &&
            metrics.pixels >= metrics.maxScrollExtent - 400) {
          unawaited(_loadMore());
        }
        return false;
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (AppleBooksLayout.isMacOS(context) && constraints.maxWidth >= 880) {
            final scaler = MediaQuery.textScalerOf(context);
            final rowExtent = math.max(
              112.0,
              scaler.scale(15) * 2.7 +
                  scaler.scale(12) * 1.4 +
                  scaler.scale(12.5) * 3.2 +
                  42.0,
            );
            return CustomScrollView(
              key: const Key('rank_list'),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    homeGutter,
                    12,
                    homeGutter,
                    hasFooter ? 0 : 24 + MediaQuery.paddingOf(context).bottom,
                  ),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      crossAxisSpacing: 14,
                      mainAxisSpacing: 12,
                      mainAxisExtent: rowExtent,
                    ),
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final entry = _page.entries[index];
                      return DecoratedBox(
                        decoration: ShapeDecoration(
                          color: palette.eink ? Colors.white : palette.surface,
                          shape: AppleBooksShape.superellipse(
                            AppleBooksShape.cardRadius,
                            side: BorderSide(
                              color: palette.separator,
                              width: hairline,
                            ),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: _RankRow(
                            entry: entry,
                            onTap: () => _openEntry(entry),
                          ),
                        ),
                      );
                    }, childCount: _page.entries.length),
                  ),
                ),
                if (hasFooter) SliverToBoxAdapter(child: _footer()),
              ],
            );
          }
          return ListView.builder(
            key: const Key('rank_list'),
            padding: EdgeInsets.fromLTRB(
              homeGutter,
              4,
              homeGutter,
              // 没有流尾时由列表自己吃掉底部安全区；有流尾时交给流尾。
              hasFooter ? 0 : 24 + MediaQuery.paddingOf(context).bottom,
            ),
            itemCount: _page.entries.length + (hasFooter ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= _page.entries.length) {
                return _footer();
              }
              final isLastEntry = index == _page.entries.length - 1;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _RankRow(
                    entry: _page.entries[index],
                    onTap: () => _openEntry(_page.entries[index]),
                  ),
                  if (!isLastEntry)
                    Divider(
                      height: hairline,
                      thickness: hairline,
                      indent: 46,
                      color: palette.separator,
                    ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  /// 三态流尾：追加失败可重试 / 加载中 / 已到底。
  Widget _footer() {
    if (_loadMoreError != null) {
      return HomeStreamFooter.retry(
        key: const Key('rank_load_more_retry'),
        onRetry: () => unawaited(_loadMore()),
        includeBottomSafeArea: true,
      );
    }
    if (_loadingMore) {
      return const HomeStreamFooter.loading(includeBottomSafeArea: true);
    }
    return HomeStreamFooter.done(includeBottomSafeArea: true);
  }

  void _openEntry(RankEntry entry) {
    if (entry.id.isEmpty) return;
    openBookDetail(context, entry.toMediaItem());
  }
}

/// One ranked work: place, cover, title and metadata.
class _RankRow extends StatelessWidget {
  final RankEntry entry;
  final VoidCallback onTap;

  const _RankRow({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    // The top three get the accent colour, as rank boards conventionally do.
    final top = entry.position <= 3;
    return HomePressable(
      key: ValueKey('rank_entry_${entry.id}'),
      semanticLabel: '第${entry.position}名 ${entry.title}',
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 38,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '#${entry.position}',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: AppleBooksTypography.chartNumberFor(context).copyWith(
                    color: top ? palette.accentText : palette.secondaryInk,
                    fontSize: top ? 20 : 16,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            AppleBooksCoverFrame(
              isAudiobook: entry.toMediaItem().kind == 'audio',
              radius: AppleBooksShape.coverRadius,
              elevated: !palette.eink,
              child: SizedBox(
                width: 56,
                height: entry.toMediaItem().kind == 'audio' ? 56 : 87,
                child: StoryCover(
                  item: entry.toMediaItem(),
                  cacheWidth: (56 * MediaQuery.devicePixelRatioOf(context))
                      .ceil(),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.ink,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                  if (entry.metaLabel.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      entry.metaLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.secondaryInk,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (entry.abstract.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      entry.abstract,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.secondaryInk,
                        fontSize: 12.5,
                        height: 1.5,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
