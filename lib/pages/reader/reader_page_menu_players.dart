part of '../reader_page.dart';

extension _ReaderPageMenuPlayers on _ReaderPageState {
  Widget _buildReaderMenuPlayers(
    ReaderThemePreset preset,
  ) => ReaderAudioBridge.buildMenuForBook(
    context,
    bookId: widget.bookId,
    builder: (context, currentBook) {
      final reducedMotion =
          preset.isEink ||
          MediaQuery.disableAnimationsOf(context) ||
          MediaQuery.accessibleNavigationOf(context);
      return Stack(
        alignment: Alignment.bottomLeft,
        children: [
          ReaderEngineSwitch(
            bookId: widget.bookId,
            // 换引擎接续走阅读页自己的起播逻辑：偏好已在面板里写好，这里
            // 只管按它起播。起点仍是当前页第一段，跟随与高亮留在书页上。
            onSwitch: () => _openListening(fromPage: true),
            child: ReaderListenCapsuleHost(
              key: _readerCapsuleKey,
              monochrome: preset.isEink,
              // 只在同一本书里收起菜单；借用别书胶囊时保留回到朗读书籍的跳转。
              onOpenBook: currentBook ? () => _setControlsVisible(false) : null,
            ),
          ),
          IgnorePointer(
            ignoring: currentBook,
            child: ExcludeSemantics(
              excluding: currentBook,
              child: AnimatedSwitcher(
                duration: reducedMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 250),
                child: currentBook
                    ? const SizedBox.shrink()
                    : Padding(
                        key: const ValueKey('reader-listen-entry'),
                        padding: const EdgeInsets.only(right: 16, bottom: 20),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: ReaderListenButton(
                            preset: preset,
                            loading: _openingListening,
                            unavailable: _readerAudioUnavailable,
                            // 默认引擎直接起播：不再弹「听书方式」面板挡在
                            // 起播前面。引擎由设置里存的偏好决定，想换引擎
                            // 去听书胶囊上那个三点（未播放时它就是「选择
                            // 播放引擎」）。起点仍是当前页第一段。
                            onTap: _loading || _error != null
                                ? null
                                : () =>
                                      unawaited(_openListening(fromPage: true)),
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ],
      );
    },
  );

  bool get _readerAudioUnavailable {
    final tones = _readerTones;
    return !widget.localOnly &&
        tones != null &&
        !tones.hasFixedTone &&
        tones.ttsTones.isEmpty &&
        tones.narratorTones.isEmpty;
  }

  void _loadReaderMenuData() {
    unawaited(_loadReaderTones());
  }

  Future<void> _loadReaderTones() async {
    if (widget.localOnly ||
        widget.chapters.isEmpty ||
        _readerTones != null ||
        _readerTonesRequest != null) {
      return;
    }
    final now = DateTime.now();
    if (_readerTonesAttempt != null &&
        now.difference(_readerTonesAttempt!) < const Duration(seconds: 15)) {
      return;
    }
    _readerTonesAttempt = now;
    final request = _readerTonesRequest = BackendRequest();
    try {
      final tones = await ApiClient.instance.withCancellation(
        request,
        () => ApiClient.instance.bookTones(widget.bookId),
      );
      if (mounted && !request.isCancelled) {
        _setState(() => _readerTones = tones);
      }
    } catch (_) {
      // Unknown availability is retryable, not a copyright denial.
    } finally {
      if (identical(_readerTonesRequest, request)) _readerTonesRequest = null;
    }
  }
}
