import '../services/desktop_platform.dart';
import '../services/linux_platform.dart';
import '../widgets/desktop_chapter_sidebar.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import '../models/book_comment.dart';
import '../models/book_detail.dart';
import '../models/chapter_media.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/app_log.dart';
import '../services/app_theme.dart';
import '../services/audio_download_store.dart';
import '../services/audio_history.dart';
import '../services/audio_floating_routes.dart';
import '../services/audio_page_theme.dart';
import '../services/ios_audio_session.dart';
import '../services/audio_play_error.dart';
import '../services/audio_playback_choice.dart';
import '../services/audio_subtitle_synth.dart';
import '../services/audio_time_point_lookup.dart';
import '../services/audio_preferences.dart';
import '../services/backend_transport.dart';
import '../services/book_updates.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_download_source.dart';
import '../services/chapter_text_formatter.dart';
import '../services/fair_memory.dart';
import '../services/fanqie_account_service.dart';
import '../src/rust/api.dart' as rust;
import '../src/rust/frb_generated.dart';
import '../services/library_store.dart';
import '../services/listening_session.dart';
import '../services/media_history_store.dart';
import '../services/native_player.dart';
import '../services/playback_format.dart';
import '../services/reader_preferences.dart';
import '../services/shelf_store.dart';
import '../services/transient_retry.dart';
import '../services/system_tts.dart';
import '../widgets/apple_books/apple_books_design.dart';
import '../widgets/audio/audio_offline_section.dart';
import '../widgets/audio/audio_floating_player.dart';
import '../widgets/audio/audio_control_rows.dart';
import '../widgets/audio/audio_quick_rows.dart';
import '../widgets/audio/audio_real_expanded.dart';
import '../widgets/audio/audio_real_sections.dart';
import '../widgets/audio/audio_skip_points_rows.dart';
import '../widgets/audio/audio_sections.dart';
import '../widgets/audio/audio_subtitle_scroller.dart';
import '../widgets/audio/voice_settings_sheet.dart';
import '../widgets/reader/reader_listen_capsule.dart';
import '../widgets/chapter_cache_sheet.dart';
import '../widgets/detail/detail_comment_tile.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_chip.dart';
import '../widgets/home/home_sheet.dart';
import 'detail_page.dart';
import 'reader_page.dart';
import 'system_tts_settings_page.dart';

part 'audio_listening_layout.dart';
part 'audio/audio_page_read_along.dart';
part 'audio/audio_page_actions.dart';
part '../services/audio_playback_guard.dart';
part '../services/audio_playback_controller.dart';
part '../services/audio/audio_playback_controls.dart';
part '../services/audio/audio_tracks.dart';
part '../services/audio/audio_settings.dart';
part '../services/audio/audio_session.dart';
part '../services/audio/audio_chapter.dart';
part '../widgets/audio/audio_playback_scope.dart';
part '../widgets/audio/audio_floating_capsule.dart';
part '../services/reader_audio_bridge.dart';
part 'audio/audio_page_widgets.dart';

/// Foreground listening using the existing Android Media3 URL player.
class AudioPage extends StatefulWidget {
  final String bookId;
  final String title;
  final String cover;
  final List<Chapter> chapters;
  final int startIndex;

  /// Where playback starts inside [startIndex]. 从本段听 sets this to the pressed
  /// paragraph's place on the chapter's spoken timeline. Null means resume from
  /// history, else the chapter opening.
  final Duration? startPosition;
  final String? initialToneId;
  final bool autoplay;

  /// Paragraph anchor for chapters whose body carries no `<span start_time>`
  /// (plain-text 智能朗读 chapters): the reader cannot compute milliseconds,
  /// so it hands over the paragraph and the player resolves the spoken start
  /// from the chapter's own `/timepoints` timeline. Null when [startPosition]
  /// already carries a real offset. A failed lookup starts at the chapter
  /// opening — never at saved history, matching the [startPosition] contract.
  final ({int? paraIndex, int ordinal})? startParagraph;

  /// 起播位置的最后一道估计：锚点段落在本章正文里的读进度（0..1）。
  ///
  /// `/timepoints` 查不到（这本书没有时间轴、段号对不上、请求超时）时，按
  /// 字符位置把时长折算成毫秒。折算当然不如精确时间轴，但锚定请求要的是
  /// 「这一段」——落到章首等于没答应请求，那是用户看到的最坏结果。
  final double? startFraction;

  /// Reopening the current work keeps its live session. A chapter/paragraph
  /// request can opt out to seek deliberately instead.
  final bool resumeSession;
  final ReaderStore? historyStore;
  final NativePlayer Function()? playerFactory;
  final Future<AudioSource> Function(String itemId, {String? toneId})?
  sourceLoader;
  final Future<List<AudioVoice>> Function()? voicesLoader;

  /// 智能朗读 voices, companion works and the summary shown around the player.
  final AudioExtrasLoader? extrasLoader;

  /// 边听边读 subtitles for one chapter. Resolved with the selected tone id,
  /// because the backend only answers for a real tone.
  final SubtitleLoader? subtitleLoader;

  /// 听书 → 正文的同步映射（官方 AudioTimePoint）。驱动阅读页的朗读高亮；
  /// 没有映射时不高亮，而不是猜一个位置。
  final TimePointLoader? timePointLoader;

  /// Current-chapter opening excerpt shown under the cover, mirroring the
  /// official listening page. Defaults to `/chapters/summary`.
  final Future<String?> Function(String itemId)? excerptLoader;

  /// Directory of another recording or the associated TTS novel. A version
  /// switch uses that book's own chapter IDs. Defaults to the listening API.
  final Future<List<Chapter>> Function(String bookId)? directoryLoader;

  /// 离线音频记录箱。默认用 [HiveAudioDownloadStore.instance]；测试注入
  /// 内存实现后，离线命中判断不依赖真实 Hive 箱。
  final AudioDownloadStore? downloadStore;

  const AudioPage({
    super.key,
    required this.bookId,
    required this.title,
    required this.chapters,
    this.startIndex = 0,
    this.startPosition,
    this.startParagraph,
    this.startFraction,
    this.initialToneId,
    this.autoplay = true,
    this.resumeSession = true,
    this.cover = '',
    this.historyStore,
    this.playerFactory,
    this.sourceLoader,
    this.voicesLoader,
    this.extrasLoader,
    this.subtitleLoader,
    this.timePointLoader,
    this.excerptLoader,
    this.directoryLoader,
    this.downloadStore,
  });

  @override
  State<AudioPage> createState() => _AudioPageState();
}

/// Optional listening-page decorations. A caller that already injects its own
/// source, voice or player stubs is offline by construction, so the page does
/// not reach for the network behind its back.
///
/// Note: 听书页版式复刻、字幕与音色的实测契约 — 见
/// .agents/notes/implemented/feature/2026-09-10-detail-audio-replica.md
class AudioExtras {
  const AudioExtras({
    this.tones = const AudioToneSet(),
    this.related = const [],
    this.detail,
  });

  final AudioToneSet tones;
  final List<RelatedWork> related;
  final BookDetail? detail;
}

typedef AudioExtrasLoader = Future<AudioExtras> Function(String bookId);
typedef SubtitleLoader =
    Future<SubtitleTrack> Function(String itemId, String toneId);

typedef TimePointLoader =
    Future<AudioTimeTrack> Function(String itemId, String toneId);

typedef _ReadAlongSnapshot = ({
  String chapterTitle,
  SubtitleTrack track,
  Duration position,
  Duration duration,

  /// The chapter's 听书 → 正文 timeline has finished loading (empty or not).
  bool timeTrackReady,

  /// The 正文章节 id the timeline offsets address (`item_ids[audio][0]`).
  String textItemId,

  /// The novel chapter id (`novel_item_id`) to open the reader on.
  String novelItemId,

  /// The novel chapter title carried by the timeline (`item_title`).
  String novelChapterTitle,
});

typedef _MoreSnapshot = ({
  bool loading,
  bool autoAdvance,
  int? sleepMinutes,
  bool sleepAtChapterEnd,
});

typedef _RoutePlayback = ({
  int index,
  Duration position,
  bool completed,
  bool autoplay,
});

Future<AudioExtras> _defaultAudioExtras(
  String bookId, {
  ValueChanged<AudioToneSet>? onTones,
}) async {
  final tones = await ApiClient.instance
      .bookTones(bookId)
      .catchError((Object _) => const AudioToneSet());
  onTones?.call(tones);
  final related = await ApiClient.instance
      .relatedWorks(bookId)
      .catchError((Object _) => const <RelatedWork>[]);
  final detail = await ApiClient.instance
      .bookDetail(bookId)
      .catchError((Object _) => const BookDetail());
  return AudioExtras(tones: tones, related: related, detail: detail);
}

class _AudioPageState extends State<AudioPage> {
  _AudioPlaybackController? _session;
  _AudioPlaybackScopeState? _owner;
  bool _attaching = false;
  bool _attachFailed = false;

  /// Keep the work's cover hue across voice versions, not across sessions.
  Color? _coverDominant;
  String _themeSource = '';

  /// 展开态全文是否展开；换章/换模式时自动收起。
  bool _transcriptExpanded = false;
  int _expandedChapterIndex = -1;

  /// 「边听边读」打开原著阅读页的闸：目录请求期间重复点击不叠加路由。
  bool _openingReadAlong = false;

  /// 展开态正文字号/行距来自阅读器排版设置；加载完成前用兜底 20sp / 2.1。
  ReaderPreferences _readerPreferences = const ReaderPreferences();
  bool _readerPreferencesLoaded = false;
  bool _readerPreferencesRequested = false;

  /// 按原著章节 id 缓存展开态正文与请求，避免重复拉取同一章。
  ///
  /// 播放器会预取当前章的正文；自动连播一本书时如果不设上限，缓存的整章
  /// 正文会随章数一直增长。展开态只可能读当前章，留最近几章就够。
  final Map<String, ChapterContent> _expandedTexts = {};
  final Set<String> _expandedTextFailed = {};
  final Map<String, Future<void>> _expandedTextRequests = {};

  static const int _expandedTextCacheLimit = 3;

  _AudioPlaybackController get c => _session!;

  void _syncCoverTheme() {
    final session = _session;
    if (session == null || _themeSource.isNotEmpty) return;
    // 墨水屏固定纯黑白，封面取色没有意义，也省掉一次解码。
    if (einkModeNotifier.value) return;
    final cover = session.request.cover.isNotEmpty
        ? session.request.cover
        : session._cover;
    if (cover.isEmpty) return;
    _themeSource = cover;
    unawaited(() async {
      final dominant = await fetchCoverDominant(cover);
      if (!mounted || !identical(session, _session) || cover != _themeSource) {
        return;
      }
      setState(() => _coverDominant = dominant);
    }());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
    if (!_attaching) {
      _attaching = true;
      _owner = context.findAncestorStateOfType<_AudioPlaybackScopeState>();
      unawaited(_attach());
    }
    _syncCoverTheme();
  }

  Future<void> _attach() async {
    await Future<void>.value();
    if (!mounted) return;
    final owner = _owner;
    _AudioPlaybackController? session;
    try {
      session = owner == null
          ? _AudioPlaybackController(widget)
          : await owner.acquire(widget);
    } catch (_) {
      if (mounted) setState(() => _attachFailed = true);
      return;
    }
    if (session == null) return;
    if (!mounted) {
      if (owner == null) await session.close();
      return;
    }
    _session = session;
    _themeSource = '';
    _coverDominant = null;
    session.addListener(_changed);
    session._readAlong.addListener(_onReadAlongChanged);
    if (owner == null) session.start();
    owner?.registerView(this);
    _syncCoverTheme();
    unawaited(_loadReaderPreferences());
    setState(() {});
  }

  void _changed() {
    if (!mounted) return;
    // 换章或切回智能朗读时展开态没有意义，直接收起。
    if (_transcriptExpanded &&
        _session != null &&
        (c._index != _expandedChapterIndex || c._mode != 'narrator')) {
      _transcriptExpanded = false;
    }
    _syncCoverTheme();
    setState(() {});
  }

  /// 时间轴一就绪就预取原著正文，点「展开」时不用再等一次网络。
  void _onReadAlongChanged() {
    if (!mounted || _session == null || c._mode != 'narrator') return;
    final itemId = _expandedTextId(c._readAlong.value);
    if (itemId.isNotEmpty) _ensureExpandedText(itemId);
  }

  static String _expandedTextId(_ReadAlongSnapshot snapshot) =>
      snapshot.novelItemId.isNotEmpty
      ? snapshot.novelItemId
      : snapshot.textItemId;

  void _expandTranscript(_ReadAlongSnapshot snapshot) {
    final itemId = _expandedTextId(snapshot);
    if (itemId.isEmpty) return;
    setState(() {
      _transcriptExpanded = true;
      _expandedChapterIndex = c._index;
    });
    _ensureExpandedText(itemId);
  }

  void _foldTranscript() {
    if (!_transcriptExpanded) return;
    setState(() => _transcriptExpanded = false);
  }

  Future<void> _loadReaderPreferences() async {
    if (_readerPreferencesRequested) return;
    _readerPreferencesRequested = true;
    try {
      final preferences = await ReaderPreferences.load();
      if (!mounted) return;
      setState(() {
        _readerPreferences = preferences;
        _readerPreferencesLoaded = true;
      });
    } catch (_) {
      // 取不到就保持兜底 20sp / 2.1 倍，不再重试。
    }
  }

  void _ensureExpandedText(String itemId) {
    if (itemId.isEmpty ||
        _expandedTexts.containsKey(itemId) ||
        _expandedTextRequests.containsKey(itemId)) {
      return;
    }
    final request = _fetchExpandedText(itemId)
        .then<void>((content) {
          if (!mounted) return;
          setState(() {
            if (content == null) {
              _expandedTextFailed.add(itemId);
            } else {
              _expandedTexts[itemId] = content;
              while (_expandedTexts.length > _expandedTextCacheLimit) {
                _expandedTexts.remove(_expandedTexts.keys.first);
              }
            }
          });
        })
        .catchError((Object _) {
          if (!mounted) return;
          setState(() => _expandedTextFailed.add(itemId));
        });
    _expandedTextRequests[itemId] = request.whenComplete(
      () => _expandedTextRequests.remove(itemId),
    );
  }

  Future<ChapterContent?> _fetchExpandedText(String itemId) async {
    // 与控制器一致：注入了播放器/音源的测试页面不偷偷走网络。
    if (widget.sourceLoader != null || widget.playerFactory != null) {
      return null;
    }
    try {
      final content = await ApiClient.instance.chapterContent(itemId);
      return content.isEmpty ? null : content;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    final session = _session;
    session?.removeListener(_changed);
    session?._readAlong.removeListener(_onReadAlongChanged);
    if (session != null && !session._closed) {
      unawaited(session._persistProgress());
    }
    _owner?.unregisterView(this);
    if (_owner == null && session != null) unawaited(session.close());
    super.dispose();
  }

  /// 以 [HomeSheetFrame] 为基座的弹层：路由本身透明，圆角 / 底色 / 拖拽柄
  /// / 关闭键都由 frame 统一画出。
  Future<T?> _showHomeStyleSheet<T>(WidgetBuilder builder) =>
      showModalBottomSheet<T>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(HomeSheetFrame.radius),
          ),
        ),
        builder: builder,
      );

  /// 官方 `Localizable.loctable` 的倍速档：`0.75倍速`–`2倍速`，一档 0.25。
  static const _ratePresets = <double>[0.75, 1, 1.25, 1.5, 1.75, 2];

  Future<void> _showRates() async {
    final minRate = _AudioPlaybackController.minRate;
    final maxRate = _AudioPlaybackController.maxRate;
    // Slider 在 divisions 模式下会算出 0.6000000000000001 这种尾数，直接显示
    // 会变成一串小数，统一取整到 0.05（精细拖动）后再显示与应用。
    double snap(double value) => (value * 20).roundToDouble() / 20;
    var draft = snap(c._rate);

    await showHomeSheet<void>(
      context: context,
      title: '播放速度',
      children: [
        StatefulBuilder(
          builder: (context, setSheetState) {
            final palette = HomePalette.of(context);
            final muted = TextStyle(fontSize: 12, color: palette.muted);
            void apply(double next) {
              if (next == draft) return;
              setSheetState(() => draft = next);
              unawaited(c._setRate(next));
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text('当前倍速', style: muted),
                    const Spacer(),
                    Text(
                      '${_rateLabel(draft)}×',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: palette.accentText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                // 官方档位：0.75×–2× 的 0.25 步进。
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final rate in _ratePresets)
                      HomeChip(
                        key: ValueKey('audio-rate-$rate'),
                        label: '${_rateLabel(rate)}×',
                        selected: (draft - rate).abs() < .001,
                        onTap: () => apply(rate),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text('精细调整', style: muted),
                Slider(
                  key: const ValueKey('audio-speed-slider'),
                  value: draft,
                  min: minRate,
                  max: maxRate,
                  divisions: ((maxRate - minRate) * 20).round(),
                  label: '${_rateLabel(draft)}×',
                  onChanged: (value) => apply(snap(value)),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${_rateLabel(minRate)}×', style: muted),
                      Text('${_rateLabel(maxRate)}×', style: muted),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Center(
                  child: TextButton(
                    onPressed: draft == 1 ? null : () => apply(1),
                    child: const Text('恢复 1.0×'),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _showVoices() async {
    if (c._switchingVersion) return;
    await _showHomeStyleSheet<void>(
      (sheetContext) => VoiceSettingsSheet(
        selectedId: c._hasFixedTone ? c._bookId : c._toneId,
        narrators: _narratorOptions(),
        online: _onlineOptions(),
        onSelect: (option) {
          unawaited(_applyVoiceOption(option, fromSheet: sheetContext));
        },
      ),
    );
  }

  /// A 真人讲书 row names another book. Keep the sheet up for a cross-book
  /// switch so the recording page never flashes underneath.
  Future<void> _applyVoiceOption(
    VoiceOption option, {
    BuildContext? fromSheet,
  }) async {
    if (!mounted || c._switchingVersion) return;
    for (final narrator in c._narratorTones) {
      if (narrator.id == option.id) {
        if (narrator.id == c._bookId) {
          _popSheet(fromSheet);
          return;
        }
        await _switchBookVersion(
          narrator.id,
          title: narrator.title,
          cover: c._cover,
          toneId: '0',
          replaceContext: fromSheet,
        );
        return;
      }
    }
    await _selectTone(option.id, replaceContext: fromSheet);
  }

  void _popSheet(BuildContext? sheet) {
    if (sheet != null && sheet.mounted) Navigator.pop(sheet);
  }

  List<VoiceOption> _narratorOptions() => [
    for (final tone in c._uniqueTones(c._extras.tones.narratorTones))
      VoiceOption(
        id: tone.id,
        title: tone.title,
        description: tone.description,
        badge: tone.badge,
      ),
  ];

  /// 智能朗读 grid: mirrors the upstream `tts_tones` list as-is — same names,
  /// same order — but only the voices playinfo can actually serve.
  ///
  /// The `tts_tones` list *is* the selectable set: every id it carries answers
  /// a distinct stream (verified against the live playinfo endpoint). Three
  /// other sources must never reach the panel:
  ///
  ///  * the synthetic `0` / 默认音色 row [parseAudioVoices] always adds, which
  ///    a pure-TTS book answers with `NO_THIS_TONE`;
  ///  * offline (`offline_tts_tones`) ids, which playinfo rejects outright —
  ///    they require the offline download path;
  ///  * 真人讲书 (`audio_tones`) ids, which are `abook_id`s and are likewise
  ///    rejected when used as a `tone_id`.
  ///
  /// When `/tones` is unavailable the detail CSV still lists real tone ids, so
  /// it is used as a fallback rather than offering nothing at all.
  List<VoiceOption> _onlineOptions() {
    final ids = <String>{};
    final options = <VoiceOption>[
      for (final tone in c._uniqueTones(c._ttsTones))
        if (c._selectableTone(tone.id) && ids.add(tone.id))
          VoiceOption(
            id: tone.id,
            title: tone.title,
            description: tone.description,
            badge: tone.badge,
            isMultiTone: tone.isMultiTone,
          ),
    ];
    // Keep a restored local voice visible even if discovery returns other tones.
    final hasToneOptions = options.isNotEmpty;
    for (final voice in c._voices) {
      if (hasToneOptions &&
          (voice.id != c._toneId || voice.id != c._restoredLocalVoice?.id)) {
        continue;
      }
      if (!c._selectableTone(voice.id) || !ids.add(voice.id)) continue;
      options.add(VoiceOption(id: voice.id, title: voice.label));
    }
    return options;
  }

  Future<void> _showCatalog() async {
    final unit = c._mode == 'narrator' ? '集' : '章';
    final selected = await showHomeSheet<int>(
      context: context,
      title: '目录 · ${c._chapters.length} $unit',
      // 整宽列表：左右留白由列表项自己给，弹层只留上下。
      contentPadding: const EdgeInsets.fromLTRB(0, 4, 0, 16),
      children: [
        _AudioCatalog(
          chapters: c._chapters,
          currentIndex: c._index,
          unit: unit,
        ),
      ],
    );
    if (!mounted || selected == null || selected == c._index) return;
    await c._openChapter(selected);
  }

  static String _rateLabel(double rate) => formatPlaybackRate(rate);

  @override
  Widget build(BuildContext context) {
    if (_session == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('听书')),
        body: Center(
          child: _attachFailed
              ? TextButton(
                  onPressed: () {
                    setState(() => _attachFailed = false);
                    unawaited(_attach());
                  },
                  child: const Text('打开失败，点击重试'),
                )
              : const Text('正在打开听书…'),
        ),
      );
    }
    if (c._closed) {
      return Scaffold(
        appBar: AppBar(title: const Text('听书')),
        body: const Center(child: Text('本次播放已关闭')),
      );
    }
    final palette = HomePalette.of(context);
    if (c._chapters.isEmpty) {
      return Scaffold(
        key: ValueKey('audio_session_${c._bookId}'),
        backgroundColor: palette.canvas,
        appBar: AppBar(
          backgroundColor: palette.canvas,
          surfaceTintColor: Colors.transparent,
          title: const Text('听书'),
        ),
        body: Center(
          child: Text('暂无可播放章节', style: TextStyle(color: palette.muted)),
        ),
      );
    }
    final chapter = c._chapters[c._index];
    final realAudio = c._mode == 'narrator';
    final tones = realAudio ? c._narratorTones : c._ttsTones;
    final detail = c._extras.detail;
    final introSummary = detail?.abstract ?? '';
    final related = c._extras.related.isEmpty ? null : c._extras.related.first;
    // Windows 桌面端用独立版式；它只需要 tones，上面这些局部变量先算好并不吃亏。
    if (isWindowsDesktop ||
        (isLinuxDesktop && MediaQuery.sizeOf(context).width >= 700)) {
      return _desktopAudio(palette, chapter, tones);
    }

    // 官方整页底色/字色都取自封面（见 audio_page_theme.dart）；墨水屏固定
    // 纯黑白，不使用封面取色。
    final pageDark = palette.dark;
    final theme = palette.eink
        ? AudioPageTheme.eink
        : _coverTheme(pageDark, palette);
    return AudioPageThemeScope(
      theme: theme,
      oled: palette.oled && pageDark,
      eink: palette.eink,
      child: _listeningScaffold(
        theme: theme,
        pageDark: pageDark,
        chapter: chapter,
        realAudio: realAudio,
        detail: detail,
        introSummary: introSummary,
        related: related,
      ),
    );
  }

  /// 封面取色结果 + OLED 画布降黑；还没算完时用官方暖棕兜底。
  AudioPageTheme _coverTheme(bool pageDark, HomePalette palette) =>
      (_coverDominant != null
              ? AudioPageTheme.fromCover(_coverDominant!, dark: pageDark)
              : pageDark
              ? AudioPageTheme.fallbackDark
              : AudioPageTheme.fallback)
          .withOled(palette.oled && pageDark);

  Widget _desktopAudio(
    HomePalette palette,
    Chapter chapter,
    List<AudioTone> tones,
  ) => Scaffold(
    backgroundColor: palette.canvas,
    body: Column(
      children: [
        AudioTopBar(
          onCollapse: () => Navigator.maybePop(context),
          onMore: _showMore,
        ),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 600),
                      child: Column(
                        children: [
                          AudioBookCard(
                            cover: c._cover,
                            bookTitle: c._title,
                            chapterTitle: chapter.title,
                            onSwitch: _showVoices,
                            onOpenBook: _showCatalog,
                          ),
                          const SizedBox(height: 20),
                          _statusLine(palette),
                          if (c._excerpt.isNotEmpty)
                            AudioExcerpt(text: c._excerpt, onTap: _showExcerpt),
                          const SizedBox(height: 12),
                          AudioIconRow(actions: _iconActions()),
                          const SizedBox(height: 24),
                          AudioToneSection(
                            title: c._mode == 'narrator' ? '真人讲书' : '智能朗读',
                            tones: tones,
                            selectedId: c._hasFixedTone ? c._bookId : c._toneId,
                            currentChapterTitle: chapter.title,
                            onSelect: _onToneSelected,
                            onReadAlong: _showReadAlong,
                            onShowVoices: c._switchingVersion
                                ? null
                                : _showVoices,
                          ),
                          if (c._extras.related.isNotEmpty)
                            AudioRelatedRow(
                              works: c._extras.related,
                              onTap: _openRelated,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: MediaQuery.sizeOf(context).width >= 1200 ? 360 : 280,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.surface,
                    border: Border(left: BorderSide(color: palette.line)),
                  ),
                  child: DefaultTabController(
                    length: 2,
                    child: Column(
                      children: [
                        TabBar(
                          labelColor: palette.ink,
                          unselectedLabelColor: palette.muted,
                          indicatorColor: palette.eink
                              ? palette.ink
                              : HomePalette.accent,
                          dividerColor: palette.line,
                          tabs: const [
                            Tab(text: '章节目录'),
                            Tab(text: '同步字幕'),
                          ],
                        ),
                        Expanded(
                          child: TabBarView(
                            children: [
                              DesktopChapterSidebar(
                                width: double.infinity,
                                showBorder: false,
                                backgroundColor: palette.surface,
                                chapters: c._chapters,
                                currentIndex: c._index,
                                onSelected: (index) =>
                                    unawaited(c._openChapter(index)),
                              ),
                              ValueListenableBuilder<Duration>(
                                valueListenable: c._position,
                                builder: (context, position, _) {
                                  final track = c._subtitles;
                                  if (track.isEmpty) {
                                    // 官方两种空态都走 `setStatusText`，文案统一。
                                    return const Center(
                                      child: Text(
                                        '本章暂无同步字幕',
                                        key: Key('audio-subtitle-page-empty'),
                                      ),
                                    );
                                  }
                                  // 高亮与自动滚动都在 `AudioSubtitleList`
                                  // 里：跟着朗读进度滚到当前句并标出它。
                                  return AudioSubtitleList(
                                    track: track,
                                    active: track.indexAt(position),
                                    onSeek: c._ready
                                        ? (startMs) => c._seekTo(
                                            Duration(milliseconds: startMs),
                                          )
                                        : null,
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Material(
          color: palette.surface,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 8, 32, 12),
            child: Column(
              children: [
                ValueListenableBuilder<Duration>(
                  valueListenable: c._position,
                  builder: (context, position, _) => AudioProgressRow(
                    position: position,
                    duration: c._duration,
                    preview: c._seekPreview.value,
                    enabled: c._ready,
                    onChanged: c._previewSeek,
                    onChangeEnd: (value) =>
                        c._seekTo(Duration(milliseconds: value.round())),
                    onBack15: c._ready
                        ? () => c._seekTo(
                            c._position.value - const Duration(seconds: 15),
                          )
                        : null,
                    onForward15: c._ready
                        ? () => c._seekTo(
                            c._position.value + const Duration(seconds: 15),
                          )
                        : null,
                  ),
                ),
                _transport(),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
