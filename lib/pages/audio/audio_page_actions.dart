part of '../audio_page.dart';

extension _AudioPageActions on _AudioPageState {
  Future<void> _selectTone(
    String toneId, {
    BuildContext? replaceContext,
  }) async {
    if (c._switchingVersion || !c._selectableTone(toneId)) {
      return;
    }
    final novel = c._extras.tones.relatedNovel;
    if (c._ttsBookId != c._bookId && novel != null) {
      await _switchBookVersion(
        novel.id,
        title: novel.title.isEmpty ? c._title : novel.title,
        cover: novel.cover.isEmpty ? c._cover : novel.cover,
        toneId: toneId,
        replaceContext: replaceContext,
      );
      return;
    }
    _popSheet(replaceContext);
    if (toneId == c._toneId) {
      c._update(() => c._automaticTone = false);
      c._discardNextAudio();
      c._syncListenClock();
      await c._persistProgress();
      return;
    }
    final oldPosition = c._player?.position ?? c._position.value;
    var targetPosition = oldPosition;
    if (c._mode == 'tts' &&
        !c._completed &&
        c._activeIndex == c._index &&
        c._index < c._chapters.length &&
        oldPosition > Duration.zero &&
        RustLib.instance.initialized) {
      final chapterId = c._chapters[c._index].itemId;
      final cacheKey = '$chapterId|$toneId';
      final fromSubtitles = c._subtitlesEstimated
          ? SubtitleTrack.empty
          : c._subtitles;
      final fromPoints = c._timeTrack;
      SubtitleTrack targetSubtitles =
          c._cachedSubtitlesByTone[cacheKey] ?? SubtitleTrack.empty;
      AudioTimeTrack targetPoints = AudioTimeTrack.empty;
      if (!mounted || c._closed) return;
      final generation = c._generation;
      try {
        final loads = await Future.wait<Object>([
          c
              ._loadTimePoints(chapterId, toneId)
              .timeout(const Duration(seconds: 2))
              .catchError((Object _) => AudioTimeTrack.empty),
          targetSubtitles.isNotEmpty
              ? Future.value(targetSubtitles)
              : c
                    ._loadSubtitles(chapterId, toneId)
                    .timeout(const Duration(seconds: 2))
                    .catchError((Object _) => SubtitleTrack.empty),
        ]);
        targetPoints = loads[0] as AudioTimeTrack;
        targetSubtitles = loads[1] as SubtitleTrack;
        if (targetSubtitles.isNotEmpty) {
          c._cachedSubtitlesByTone[cacheKey] = targetSubtitles;
        }
      } catch (_) {
        // Alignment degrades cleanly to ratio/elapsed when track fetches fail.
      }
      if (!mounted || !c._current(generation)) return;
      final aligned = rust.matchVoiceSwitchPositionNative(
        fromPoints: [
          for (final p in fromPoints.points)
            VoiceSwitchPointInputDto(
              startMs: p.startTime,
              startPara: p.startPara,
              startParaOff: p.startParaOff,
              endPara: p.endPara,
              endParaOff: p.endParaOff,
              isTitle: p.isTitle,
              novelItemId: p.novelItemId,
            ),
        ],
        toPoints: [
          for (final p in targetPoints.points)
            VoiceSwitchPointInputDto(
              startMs: p.startTime,
              startPara: p.startPara,
              startParaOff: p.startParaOff,
              endPara: p.endPara,
              endParaOff: p.endParaOff,
              isTitle: p.isTitle,
              novelItemId: p.novelItemId,
            ),
        ],
        fromCues: [
          for (final cue in fromSubtitles.cues)
            VoiceSwitchCueInputDto(startMs: cue.startMs, text: cue.text),
        ],
        toCues: [
          for (final cue in targetSubtitles.cues)
            VoiceSwitchCueInputDto(startMs: cue.startMs, text: cue.text),
        ],
        oldPositionMs: oldPosition.inMilliseconds,
        oldDurationMs: c._duration.inMilliseconds,
        newDurationMs: 0,
        chapterId: chapterId,
      );
      targetPosition = Duration(milliseconds: aligned.positionMs);
    }
    await c._openChapter(
      c._index,
      position: targetPosition,
      toneId: toneId,
      autoplay: c._wantPlay,
      completed: c._completed,
    );
  }

  Future<void> _toggleShelf() async {
    if (c._closed) return;
    final store = ShelfStore.instance;
    final bool next;
    try {
      next = store.isReady ? await store.toggle(c._shelfItem) : !c._inShelf;
    } catch (error, stack) {
      AppLog.w('shelf', '书架保存失败', error: error, stack: stack);
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('书架保存失败，请重试')));
      return;
    }
    if (!mounted || c._closed) return;
    c._update(() => c._inShelf = next);
    // The shelf flag is independent of playback, so it is written even when
    // nothing has been played yet in this session. The history copy stays as
    // the legacy mirror of the flag.
    try {
      final existing =
          await c._history.load(c._bookId) ?? const <String, dynamic>{};
      await c._history.save({
        ...existing,
        'id': c._bookId,
        'bookId': c._bookId,
        'kind': 'audio',
        'title': c._title,
        'cover': c._cover,
        'inShelf': next,
      });
    } catch (error, stack) {
      // A storage failure must not desync the visible toggle.
      if (error is! Exception && error is! String) rethrow;
      AppLog.w('audio', '保存听书书架标记失败', error: error, stack: stack);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(next ? '已加入书架' : '已移出书架'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// Caches the book's chapters for offline listening/reading.
  Future<void> _showDownload() async {
    final cache = ChapterCacheStore.instance;
    final book = CachedBook(
      id: c._bookId,
      title: c._title,
      cover: c._cover,
      chapters: c._chapters,
    );
    try {
      await cache.saveBook(book);
    } catch (error, stack) {
      // A cache index failure must not block the sheet; FRB throws raw Strings.
      if (error is! Exception && error is! String) rethrow;
      AppLog.w('audio', '保存离线目录索引失败', error: error, stack: stack);
    }
    if (!mounted) return;
    await _showHomeStyleSheet<void>(
      (context) => ChapterCacheSheet(
        book: book,
        currentIndex: c._index,
        cache: cache,
        loader: loadChapterForDownload,
        extraSection: AudioOfflineSection(
          bookId: c._bookId,
          title: c._title,
          cover: c._cover,
          toneId: c._toneId,
          chapters: c._chapters,
        ),
      ),
    );
  }

  /// Book reviews for the work being listened to.
  ///
  /// Named for what it shows rather than the official page's 章评 label: the
  /// backend has no chapter-comment endpoint (see the 书评 action above).
  Future<void> _showBookReviews() async {
    final offline = widget.sourceLoader != null || widget.playerFactory != null;
    await _showHomeStyleSheet<void>(
      (context) => _AudioCommentsSheet(
        bookId: c._bookId,
        loader: offline ? null : ApiClient.instance.bookComments,
        replyLoader: offline || c._bookId.isEmpty
            ? null
            : (commentId) => ApiClient.instance.commentReplies(
                c._bookId,
                commentId,
                groupId: c._bookId,
              ),
      ),
    );
  }

  /// 睡眠定时：三档（关闭 / 听完本章 / N 分钟后），官方 `cip`「听完本章」。
  ///
  /// 分钟档按官方 `Localizable.loctable` 的 `5/10/15/30/45分钟`、`1小时` 取。
  static const _sleepMinuteOptions = <int>[5, 10, 15, 30, 45, 60];

  static String _sleepLabel(int minutes) =>
      minutes >= 60 ? '1 小时后' : '$minutes 分钟后';

  Future<void> _showSleepTimer() async {
    // 当前档位：听完本章优先，其次按剩余分钟落到最接近的档，否则关闭。
    final SleepTimerChoice current;
    if (c.sleepAtChapterEnd) {
      current = const SleepTimerChoice.endOfChapter();
    } else if (c._sleepRemaining case final remaining?) {
      final minutes = (remaining.inSeconds / 60).ceil();
      var nearest = _sleepMinuteOptions.first;
      for (final option in _sleepMinuteOptions) {
        if ((option - minutes).abs() < (nearest - minutes).abs()) {
          nearest = option;
        }
      }
      current = SleepTimerChoice.minutes(nearest);
    } else {
      current = const SleepTimerChoice.off();
    }
    final picked = await showAppleBooksSheet<SleepTimerChoice>(
      context: context,
      title: '定时关闭',
      useRootNavigator: false,
      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      builder: (sheetContext) {
        final palette = AppleBooksPalette.of(sheetContext);
        Widget tile(String label, SleepTimerChoice choice, bool selected) {
          return ListTile(
            title: Text(label),
            trailing: selected
                ? Icon(LucideIcons.check, color: palette.accentText)
                : null,
            onTap: () => Navigator.pop(sheetContext, choice),
          );
        }

        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              tile(
                '听完本章',
                const SleepTimerChoice.endOfChapter(),
                current.endOfChapter,
              ),
              for (final minutes in _sleepMinuteOptions)
                tile(
                  _sleepLabel(minutes),
                  SleepTimerChoice.minutes(minutes),
                  !current.endOfChapter && current.minutes == minutes,
                ),
              tile('关闭定时', const SleepTimerChoice.off(), current.isOff),
            ],
          ),
        );
      },
    );
    if (!mounted || picked == null) return;
    _applySleepTimerChoice(c, picked);
    final message = picked.isOff
        ? '已关闭定时'
        : picked.endOfChapter
        ? '本章播完后停止播放'
        : '将在 ${picked.minutes} 分钟后停止播放';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _showMore() async {
    c._publishMoreState();
    await showAppleBooksSheet<void>(
      context: context,
      title: '播放设置',
      useRootNavigator: false,
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      builder: (sheetContext) => SingleChildScrollView(
        child: Builder(
          builder: (sheetContext) {
            final palette = AppleBooksPalette.of(sheetContext);
            return Material(
              color: palette.sheetCardSurface,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: palette.separator.withValues(alpha: 0.6),
                    width: 0.8,
                  ),
                ),
                child: ValueListenableBuilder<_MoreSnapshot>(
                  valueListenable: c._moreState,
                  builder: (context, snapshot, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 官方 bik.xml 的面板只有三行快捷入口：
                      // 语速(dh) / 定时(di) / 音色(aag)。
                      AudioQuickRows(
                        rateLabel: '${_AudioPageState._rateLabel(c._rate)}x',
                        timerLabel: sleepTimerLabel(
                          atChapterEnd: snapshot.sleepAtChapterEnd,
                          remaining: c._sleepRemaining,
                        ),
                        toneLabel: _currentToneLabel,
                        // 与原来的「定时关闭」行一致：先关掉这个面板再开
                        // 子面板，避免两个 sheet 叠在一起（叠层后遮罩会
                        // 吃掉后续点击）。
                        onRate: () {
                          Navigator.pop(context);
                          unawaited(_showRates());
                        },
                        onTimer: () {
                          Navigator.pop(context);
                          unawaited(_showSleepTimer());
                        },
                        onTone: () {
                          Navigator.pop(context);
                          unawaited(_showVoices());
                        },
                      ),
                      Divider(
                        height: 1,
                        indent: 16,
                        color: palette.separator.withValues(alpha: 0.5),
                      ),
                      // 官方 du/dq：跳过片头/片尾按书保存，默认关闭。
                      AudioSkipPointsRows(
                        points: c.skipPoints,
                        onChanged: (points) =>
                            unawaited(c.setSkipPoints(points)),
                      ),
                      Divider(
                        height: 1,
                        indent: 68,
                        color: palette.separator.withValues(alpha: 0.5),
                      ),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 2,
                        ),
                        leading: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: const Color(
                              0xFF10B981,
                            ).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            LucideIcons.list,
                            size: 20,
                            color: Color(0xFF10B981),
                          ),
                        ),
                        title: Text(
                          '书籍目录',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            color: palette.ink,
                          ),
                        ),
                        subtitle: Text(
                          '共 ${c._chapters.length} ${c._mode == 'narrator' ? '集' : '章'}',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.secondaryInk,
                          ),
                        ),
                        trailing: Icon(
                          LucideIcons.chevron_right,
                          size: 18,
                          color: palette.secondaryInk,
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          unawaited(_showCatalog());
                        },
                      ),
                      Divider(
                        height: 1,
                        indent: 68,
                        color: palette.separator.withValues(alpha: 0.5),
                      ),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 2,
                        ),
                        leading: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: const Color(
                              0xFFF59E0B,
                            ).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            LucideIcons.skip_forward,
                            size: 20,
                            color: Color(0xFFF59E0B),
                          ),
                        ),
                        title: Text(
                          '自动下一章',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            color: palette.ink,
                          ),
                        ),
                        subtitle: Text(
                          '当前章节播完后自动连播',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.secondaryInk,
                          ),
                        ),
                        trailing: Switch(
                          key: const ValueKey('audio-auto-next'),
                          value: snapshot.autoAdvance,
                          onChanged: snapshot.loading
                              ? null
                              : (enabled) {
                                  if (!mounted || c._loading) return;
                                  c._setAutoAdvance(enabled);
                                },
                        ),
                        onTap: snapshot.loading
                            ? null
                            : () {
                                if (!mounted || c._loading) return;
                                c._setAutoAdvance(!snapshot.autoAdvance);
                              },
                      ),
                      Divider(
                        height: 1,
                        indent: 68,
                        color: palette.separator.withValues(alpha: 0.5),
                      ),
                      ValueListenableBuilder<bool>(
                        valueListenable:
                            AudioPreferences.instance.backgroundPlayback,
                        builder: (context, bgEnabled, _) => ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          leading: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: const Color(
                                0xFF8B5CF6,
                              ).withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(
                              LucideIcons.headphones,
                              size: 20,
                              color: Color(0xFF8B5CF6),
                            ),
                          ),
                          title: Text(
                            '后台听书与保活',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                              color: palette.ink,
                            ),
                          ),
                          subtitle: Text(
                            '切到后台或锁屏时继续播放并常驻控制卡片',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.secondaryInk,
                            ),
                          ),
                          trailing: Switch(
                            key: const ValueKey('audio-background-playback'),
                            value: bgEnabled,
                            onChanged: (enabled) {
                              unawaited(
                                AudioPreferences.instance.setBackgroundPlayback(
                                  enabled,
                                ),
                              );
                            },
                          ),
                          onTap: () {
                            final next = !bgEnabled;
                            unawaited(
                              AudioPreferences.instance.setBackgroundPlayback(
                                next,
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Opens the audio book a 真人讲书 row names.
  ///
  /// Such a row carries an `abook_id`, i.e. a *different book* — one per
  /// narrator version — not a voice. playinfo ignores an abook_id sent as a
  /// `tone_id` (NO_THIS_TONE even with the exact int64), while
  /// `book_id = abook_id` with that book's own chapter plays it.
  Future<void> _switchNarrator(AudioTone tone) => _switchBookVersion(
    tone.id,
    title: tone.title,
    cover: c._cover,
    toneId: '0',
  );

  /// Note: Cross-book TTS choices and exact IDs — see
  /// .agents/notes/implemented/bug-fix/2026-09-16-linked-audio-voices.md.
  /// Note: 真人讲书切智能朗读在同一听书页完成 — 见
  /// .agents/notes/implemented/bug-fix/2026-09-18-audio-voice-switch-flash.md
  Future<void> _switchBookVersion(
    String targetId, {
    required String title,
    required String cover,
    required String toneId,
    BuildContext? replaceContext,
  }) async {
    _popSheet(replaceContext);
    try {
      await c._switchBookVersion(
        targetId,
        title: title,
        cover: cover,
        toneId: toneId,
      );
    } catch (_) {
      if (!mounted || c._closed) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('暂时无法切换声音，请稍后重试')));
    }
  }

  /// A voice row either switches the playing voice or opens another audio
  /// book, depending on the family it belongs to.
  void _onToneSelected(AudioTone tone) {
    if (c._narratorTones.any((narrator) => narrator.id == tone.id)) {
      unawaited(_switchNarrator(tone));
      return;
    }
    unawaited(_selectTone(tone.id));
  }

  Future<void> _openRelated(RelatedWork work) async {
    if (c._closed || work.id.isEmpty || c._switchingVersion) return;
    final generation = c._generation;
    _RoutePlayback? suspended;
    c._update(() => c._switchingVersion = true);
    try {
      // The app owns playback across routes; a standalone page keeps its old
      // release/restore contract when no application session owner exists.
      if (_owner == null) {
        suspended = await c._suspendForRoute(generation);
        if (suspended == null) return;
      }
      if (!mounted || c._closed) return;
      await openBookDetail(
        context,
        MediaItem(
          id: work.id,
          title: work.title,
          cover: work.cover,
          author: '',
          badge: work.label,
          ep: '',
          kind: 'book',
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('暂时无法打开作品，请稍后重试')));
    } finally {
      await c._restoreAfterRoute(suspended);
      c._update(() => c._switchingVersion = false);
    }
  }
}
