import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../models/author_profile.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/poster_cache.dart';
import '../services/user_facing_error.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/detail/detail_states.dart';
import '../widgets/home/home_back_button.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/responsive_layout.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'detail_page.dart';

/// Loads an author profile. Injectable so the page can be tested offline.
typedef AuthorLoader = Future<AuthorProfile> Function(String authorId);

/// Author home: profile header plus the author's works in Apple Books style.
///
/// Note: the works come from `author_book_info` on the profile response, not
/// from `/authors/{id}/bookshelf` — see
/// .agents/notes/implemented/feature/2026-09-11-discovery-pages.md
class AuthorPage extends StatefulWidget {
  final String authorId;
  final String fallbackName;
  final AuthorLoader? loader;

  const AuthorPage({
    super.key,
    required this.authorId,
    this.fallbackName = '',
    this.loader,
  });

  @override
  State<AuthorPage> createState() => _AuthorPageState();
}

class _AuthorPageState extends State<AuthorPage> {
  AuthorProfile _profile = AuthorProfile.empty;
  bool _loading = true;
  String? _error;
  int _generation = 0;

  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final loader = widget.loader;
      final profile = loader != null
          ? await loader(widget.authorId)
          : await ApiClient.instance.authorProfile(widget.authorId);
      if (!mounted || generation != _generation) return;
      setState(() {
        _profile = profile;
        _loading = false;
        _error = profile.isEmpty ? '作者信息不可用' : null;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = userFacingError(error);
        _loading = false;
      });
    }
  }

  String get _displayName =>
      _profile.name.isEmpty ? widget.fallbackName : _profile.name;

  EdgeInsets _contentPadding(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final padding = MediaQuery.paddingOf(context);
    final gutter = responsiveArchiveGutter(width);
    return EdgeInsets.fromLTRB(
      padding.left + gutter,
      16,
      padding.right + gutter,
      padding.bottom + 32,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final hairline = palette.eink ? 1.0 : 0.5;
    return Scaffold(
      backgroundColor: palette.canvas,
      appBar: AppBar(
        backgroundColor: palette.canvas,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        leadingWidth: 56,
        automaticallyImplyLeading: false,
        leading: const Padding(
          padding: EdgeInsets.only(left: 10),
          child: Center(child: HomeBackButton()),
        ),
        title: AppText(
          '作者作品',
          style: AppleBooksTypography.navBarTitleFor(context).copyWith(color: palette.ink),
        ),
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(hairline),
          child: Divider(
            height: hairline,
            thickness: hairline,
            color: palette.separator,
          ),
        ),
      ),
      body: Builder(builder: (context) => _body(context, palette)),
    );
  }

  /// The page body always stays inside [RefreshIndicator], like upstream's
  /// `FeedRefresh`: pulling down reloads the profile from any state, including
  /// the failure screen.
  Widget _body(BuildContext context, AppleBooksPalette palette) {
    final padding = _contentPadding(context);
    return RefreshIndicator(
      color: palette.accentGraphic,
      onRefresh: _load,
      child: _scrollBody(context, padding, palette),
    );
  }

  Widget _scrollBody(
    BuildContext context,
    EdgeInsets padding,
    AppleBooksPalette palette,
  ) {
    if (_loading) {
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const DetailSkeleton(),
            const SizedBox(height: 18),
            AppText(
              '正在加载作者信息',
              style: TextStyle(fontSize: 13, color: palette.secondaryInk),
            ),
          ],
        ),
      );
    }
    final error = _error;
    if (error != null) {
      return SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: padding,
        child: AppleBooksGroupedCard(
          radius: AppleBooksShape.cardRadius,
          backgroundColor: _cardColor(palette),
          showDividers: false,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    CupertinoIcons.person_crop_circle,
                    size: 38,
                    color: palette.secondaryInk,
                  ),
                  const SizedBox(height: 12),
                  AppText(
                    '作者信息不可用',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  AppText(
                    error,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.45,
                      color: palette.secondaryInk,
                    ),
                  ),
                  const SizedBox(height: 18),
                  FilledButton(
                    key: const Key('author_retry'),
                    onPressed: _load,
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.ctaFill,
                      foregroundColor: palette.ctaOnFill,
                      elevation: 0,
                      minimumSize: const Size(112, 42),
                      shape: AppleBooksShape.superellipse(
                        AppleBooksShape.pillRadius,
                      ),
                    ),
                    child: const AppText(
                      '重试',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final works = _profile.works;
    final cardColor = _cardColor(palette);

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 840),
        child: CustomScrollView(
          key: const Key('author_scroll'),
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: padding.copyWith(bottom: 0),
              sliver: SliverToBoxAdapter(
                child: _profileHeader(context, palette, cardColor),
              ),
            ),
            if (works.isEmpty)
              SliverPadding(
                padding: padding.copyWith(top: 20),
                sliver: SliverToBoxAdapter(
                  child: AppleBooksGroupedCard(
                    key: const Key('author_empty'),
                    radius: AppleBooksShape.cardRadius,
                    backgroundColor: cardColor,
                    showDividers: false,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 28,
                        ),
                        child: Column(
                          children: [
                            Icon(
                              CupertinoIcons.book,
                              size: 34,
                              color: palette.secondaryInk,
                            ),
                            const SizedBox(height: 10),
                            AppText(
                              '暂无可展示的作品',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: palette.ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              SliverPadding(
                padding: padding.copyWith(top: 24, bottom: 12),
                sliver: SliverToBoxAdapter(
                  child: AppleBooksSectionHeader(
                    title: '全部作品',
                    subtitle: '${works.length} 部作品',
                    showTopDivider: true,
                  ),
                ),
              ),
              SliverPadding(
                padding: padding.copyWith(top: 0),
                sliver: SliverToBoxAdapter(
                  child: AppleBooksGroupedCard(
                    radius: AppleBooksShape.cardRadius,
                    dividerIndent: 86,
                    backgroundColor: cardColor,
                    children: [
                      for (final work in works)
                        _workRow(context, work, palette),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Color _cardColor(AppleBooksPalette palette) => palette.eink
      ? Colors.white
      : (palette.dark ? palette.surface : palette.secondarySurface);

  Widget _profileHeader(
    BuildContext context,
    AppleBooksPalette palette,
    Color cardColor,
  ) {
    final profile = _profile;
    final hairline = palette.eink ? 1.0 : 0.5;
    final facts = [
      if (profile.followerLabel.isNotEmpty) profile.followerLabel,
      if (profile.workCountLabel.isNotEmpty) profile.workCountLabel,
      if (profile.works.isNotEmpty && profile.workCount == 0)
        '${profile.works.length} 部作品',
    ];
    return AppleBooksGroupedCard(
      radius: AppleBooksShape.cardRadius,
      backgroundColor: cardColor,
      showDividers: false,
      children: [
        Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: palette.separator,
                        width: hairline,
                      ),
                    ),
                    child: ClipOval(
                      child: SizedBox.square(
                        dimension: 58,
                        child: profile.avatar.isEmpty
                            ? ColoredBox(
                                color: palette.eink
                                    ? Colors.white
                                    : palette.surface,
                                child: Icon(
                                  CupertinoIcons.person,
                                  size: 26,
                                  color: palette.secondaryInk,
                                ),
                              )
                            : CachedNetworkImage(
                                cacheManager: PosterCache.instance,
                                imageUrl: profile.avatar,
                                fit: BoxFit.cover,
                                memCacheWidth: 128,
                                errorWidget: (context, _, _) => ColoredBox(
                                  color: palette.eink
                                      ? Colors.white
                                      : palette.surface,
                                  child: Icon(
                                    CupertinoIcons.person,
                                    size: 26,
                                    color: palette.secondaryInk,
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: AppText(
                                _displayName,
                                key: const Key('author_name'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppleBooksTypography.sectionHeaderFor(context)
                                    .copyWith(
                                      color: palette.ink,
                                      fontSize: 20,
                                      letterSpacing: -0.3,
                                    ),
                              ),
                            ),
                            if (profile.level.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              _LevelChip(text: profile.level),
                            ],
                          ],
                        ),
                        if (facts.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          AppText(
                            facts.join(' · '),
                            style: TextStyle(
                              color: palette.secondaryInk,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              if (profile.description.isNotEmpty) ...[
                const SizedBox(height: 16),
                Divider(
                  height: hairline,
                  thickness: hairline,
                  color: palette.separator,
                ),
                const SizedBox(height: 14),
                AppText(
                  profile.description,
                  key: const Key('author_description'),
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: 14,
                    height: 1.65,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _workRow(
    BuildContext context,
    AuthorWork work,
    AppleBooksPalette palette,
  ) {
    final item = _asItem(work);
    final meta = work.metaLabel;
    return Material(
      key: ValueKey('author_work_${work.id}'),
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _openWork(work),
        splashFactory: NoSplash.splashFactory,
        highlightColor: palette.eink
            ? Colors.transparent
            : palette.ink.withValues(alpha: 0.04),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              AppleBooksCoverFrame(
                isAudiobook: item.kind == 'audio',
                radius: AppleBooksShape.coverRadius,
                elevated: !palette.eink,
                child: SizedBox(
                  width: 56,
                  height: item.kind == 'audio' ? 56 : 87,
                  child: work.cover.isEmpty
                      ? ColoredBox(color: palette.secondarySurface)
                      : StoryCover(item: item, cacheWidth: 168),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      work.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.ink,
                        fontWeight: FontWeight.w600,
                        fontSize: 15.5,
                        height: 1.35,
                      ),
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      AppText(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: palette.secondaryInk,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Icon(
                CupertinoIcons.chevron_right,
                size: 15,
                color: palette.tertiaryInk,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The work is opened through the normal detail page, which resolves the
  /// whole record (the author payload only carries a summary).
  MediaItem _asItem(AuthorWork work) => MediaItem(
    id: work.id,
    title: work.title,
    cover: work.cover,
    author: _displayName,
    badge: work.category,
    ep: '',
    kind: 'book',
    wordNumber: work.wordNumber,
    categories: work.category.isEmpty ? const [] : [work.category],
    intro: work.abstract,
  );

  void _openWork(AuthorWork work) {
    if (work.id.isEmpty) return;
    openBookDetail(context, _asItem(work));
  }
}

class _LevelChip extends StatelessWidget {
  final String text;

  const _LevelChip({required this.text});

  @override
  Widget build(BuildContext context) {
    final palette = AppleBooksPalette.of(context);
    final color = palette.eink ? palette.ink : palette.accentText;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: palette.eink
            ? Colors.white
            : palette.accent.withValues(alpha: 0.12),
        shape: AppleBooksShape.superellipse(
          AppleBooksShape.pillRadius,
          side: palette.eink
              ? const BorderSide(color: Colors.black, width: 1)
              : BorderSide.none,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Text(
          text,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.w600,
            height: 1.35,
          ),
        ),
      ),
    );
  }
}
