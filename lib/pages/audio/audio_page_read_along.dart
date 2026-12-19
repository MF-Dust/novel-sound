part of '../audio_page.dart';

extension _AudioPageReadAlong on _AudioPageState {
  Future<void> _showExcerpt() async {
    if (c._excerpt.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: SingleChildScrollView(
            child: Text(
              c._excerpt,
              style: TextStyle(
                color: AppleBooksPalette.of(context).ink,
                fontSize: 15,
                height: 1.7,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// TTS shares stable chapter IDs with the novel. Fixed recordings retain
  /// their subtitle view; their chapter numbers cannot map a different book.
  Future<void> _showReadAlong() async {
    if (c._closed || c._chapters.isEmpty) return;
    if (c._mode == 'tts' && c._ttsBookId == c._bookId && !c._offline) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ReaderPage(
            bookId: c._bookId,
            title: c._title,
            cover: c._cover,
            chapters: c._chapters,
            startIndex: c._index,
          ),
        ),
      );
      return;
    }
    final palette = AppleBooksPalette.of(context);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => ValueListenableBuilder<_ReadAlongSnapshot>(
        valueListenable: c._readAlong,
        builder: (context, snapshot, _) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.6,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    snapshot.chapterTitle,
                    key: const ValueKey('audio-read-along-chapter'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.ink, fontSize: 16),
                  ),
                  // 官方只显示服务端文稿；这份是本地估算的，必须告诉用户，
                  // 否则会被当成官方时间轴相信。
                  if (c.subtitlesEstimated) ...[
                    const SizedBox(height: 4),
                    Text(
                      '字幕为本地估算，可能与声音有偏差',
                      key: const ValueKey('audio-subtitle-estimated'),
                      style: TextStyle(
                        color: palette.secondaryInk,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Expanded(
                    child: snapshot.track.isEmpty
                        ? Center(
                            child: Text(
                              '本章暂无同步字幕',
                              key: const ValueKey('audio-read-along-empty'),
                              style: TextStyle(
                                color: palette.secondaryInk,
                                fontSize: 13,
                              ),
                            ),
                          )
                        : LayoutBuilder(
                            builder: (context, box) => AudioSubtitleScroller(
                              track: snapshot.track,
                              position: snapshot.position,
                              viewportHeight: box.maxHeight,
                              // 官方 `subtitle/x0` 对文稿页同样传
                              // `setScrollingSeekEnable(false)`，drag/fling
                              // 在本版本不可达，所以这里也不启用。
                              fontSize: 16,
                              // 官方字段 `o` 的默认值就是 3（`getInt` 的返回值
                              // 被丢弃后硬置 3），只有内联槽会 `setStartLine(1)`。
                              startLine: 3,
                              currentLineKey: const Key(
                                'audio_subtitle_current',
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 真人讲书「边听边读」：打开关联原著并定位到时间轴映射的章节。
  ///
  /// 音频页的章节是专辑/录音的集，阅读器要的是原著目录；两边 id 不同，所以
  /// 先取原著目录再按 `novel_item_id` 找起点。没有关联原著、目录里找不到这
  /// 一章或请求失败时不跳转，避免落到错误章节。
  Future<void> _openReadAlongCard(_ReadAlongSnapshot snapshot) async {
    final novel = c._extras.tones.relatedNovel;
    final bookId = novel?.id ?? '';
    final chapterId = snapshot.novelItemId;
    if (c._closed || _openingReadAlong || bookId.isEmpty || chapterId.isEmpty) {
      return;
    }
    _openingReadAlong = true;
    try {
      final chapters = await (widget.directoryLoader ?? loadBookDirectory)(
        bookId,
      );
      if (!mounted || c._closed) return;
      final index = chapters.indexWhere(
        (chapter) => chapter.itemId == chapterId,
      );
      if (index < 0) {
        _showReadAlongUnavailable('找不到对应的原著章节');
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ReaderPage(
            bookId: bookId,
            title: novel!.title.isEmpty ? c._title : novel.title,
            cover: novel.cover.isEmpty ? c._cover : novel.cover,
            chapters: chapters,
            startIndex: index,
            // 阅读进度与听书历史共用调用方提供的存储；不传的话阅读页会在
            // 应用级 LibraryStore 里再开一套记录。
            readerStore: widget.historyStore,
          ),
        ),
      );
    } catch (_) {
      if (mounted) _showReadAlongUnavailable('暂时无法打开原著，请稍后重试');
    } finally {
      _openingReadAlong = false;
    }
  }

  void _showReadAlongUnavailable(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// 当前主播的上游标签（形如 `主播：老恒`），供真人讲书页头那一行使用。
  /// 正在播放的书不在返回列表里时退回第一个版本，与音色面板的默认一致。
  String get _narratorLabel {
    for (final tone in c._narratorTones) {
      if (tone.id == c._bookId) return tone.title;
    }
    return c._narratorTones.isEmpty ? '' : c._narratorTones.first.title;
  }

  /// `layout/bin.xml`: 目录 / 上一章 / 播放暂停 / 下一章 / 定时。
  ///
  /// 官方只给「目录」「定时」配 12sp 文字标签，上一章/下一章是纯 24dp 图标，
  /// 播放键 60dp；加载或缓冲时它换成转圈指示。
  Widget _transport() {
    final palette = AppleBooksPalette.of(context);
    final playing = c._wantPlay && !c._completed;
    final loading = c._loading || (c._player?.buffering ?? false);
    // 官方用 40dip 的固定间距托住播放键；窄屏（≤320dp）或大字号下按可用宽度
    // 收缩，避免 RenderFlex 溢出，同时保持播放键居中。
    return LayoutBuilder(
      builder: (context, constraints) {
        final gap = ((constraints.maxWidth - 252) / 3).clamp(8.0, 40.0);
        return Row(
          children: [
            _TransportButton(
              icon: LucideIcons.list,
              tooltip: '目录',
              label: '目录',
              onTap: _showCatalog,
            ),
            const Spacer(),
            _TransportButton(
              icon: LucideIcons.skip_back,
              tooltip: '上一章',
              onTap: c._index > 0 ? () => c._openChapter(c._index - 1) : null,
            ),
            SizedBox(width: gap),
            Semantics(
              button: true,
              child: SizedBox(
                key: const Key('audio_play'),
                width: 60,
                height: 60,
                child: IconButton(
                  tooltip: playing ? '暂停' : '播放',
                  onPressed: c._ready ? c._togglePlayback : null,
                  padding: EdgeInsets.zero,
                  iconSize: 40,
                  style: IconButton.styleFrom(
                    foregroundColor: palette.ink,
                    disabledForegroundColor: palette.secondaryInk.withValues(
                      alpha: 0.5,
                    ),
                  ),
                  icon: loading && !playing
                      ? SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: palette.accentText,
                          ),
                        )
                      : Icon(playing ? LucideIcons.pause : LucideIcons.play),
                ),
              ),
            ),
            SizedBox(width: gap),
            _TransportButton(
              icon: LucideIcons.skip_forward,
              tooltip: '下一章',
              onTap: c._index + 1 < c._chapters.length
                  ? () => c._openChapter(c._index + 1)
                  : null,
            ),
            const Spacer(),
            _TransportButton(
              icon: LucideIcons.alarm_clock,
              tooltip: '定时',
              label: '定时',
              active: c._sleepRemaining != null,
              onTap: _showSleepTimer,
            ),
          ],
        );
      },
    );
  }

  Widget _statusLine(AppleBooksPalette palette) {
    if (c._switchingVersion) {
      return Text(
        '正在切换声音…',
        textAlign: TextAlign.center,
        style: TextStyle(color: palette.secondaryInk, fontSize: 12.5),
      );
    }
    if (c._error case final message?) {
      return Column(
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.secondaryInk, fontSize: 12.5),
          ),
          const SizedBox(height: 6),
          FilledButton.icon(
            key: const ValueKey('audio-retry'),
            onPressed: () => c._openChapter(
              c._index,
              restoreHistory: true,
              refreshSource: true,
            ),
            style: FilledButton.styleFrom(
              backgroundColor: palette.ctaFill,
              foregroundColor: palette.ctaOnFill,
            ),
            icon: const Icon(LucideIcons.refresh_cw, size: 16),
            label: const Text('重试'),
          ),
        ],
      );
    }
    if (c._loading || (c._player?.buffering ?? false)) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox.square(
            dimension: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.accentGraphic,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            c._loading ? '正在加载音频…' : '缓冲中…',
            style: TextStyle(color: palette.secondaryInk, fontSize: 12.5),
          ),
        ],
      );
    }
    // 走到这里只可能是「本章播完」：本卡片的渲染条件已限定
    // error / loading / buffering / completed 四种，前三种上面都提前返回了。
    // 原先这里还有个「正在播放 / 已暂停」的分支，永远不可达，已删除。
    // 官方 `v7`「已播完最新章节，去听听其它内容吧」只在**末章**播完时出现。
    return Text(
      c.atLastChapter ? '已播完最新章节，去听听其它内容吧' : '本章已播完',
      textAlign: TextAlign.center,
      style: TextStyle(color: palette.secondaryInk, fontSize: 12.5),
    );
  }
}
