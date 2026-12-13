// Ported from Wenku8_Flutter@ebcd7f1, lib/pages.dart:_readerBottomControls /
// _readerAction and lib/reader_chrome.dart. Six reader actions and an optional
// AI action use the upstream dock; progress scrubs within the current chapter.
// fqapp's listening/video controls remain separate, above this dock.
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../services/reader_preferences.dart';
import '../wenku/wenku_ui.dart';
import 'reader_chapter_progress.dart';
import 'reader_chrome.dart';
import 'reader_menu_capsule.dart';
import 'reader_theme.dart';

class ReaderControls extends StatelessWidget {
  const ReaderControls({
    super.key,
    required this.preferences,
    required this.chapterIndex,
    required this.chapterTitle,
    this.fraction,
    this.fractionListenable,
    required this.animation,
    required this.previewing,
    required this.onPrevious,
    required this.onNext,
    required this.onPreview,
    required this.onCommitted,
    required this.onPreviewChanged,
    required this.onDirectory,
    required this.onBookmarks,
    required this.onAppearance,
    required this.onOperations,
    required this.onFind,
    required this.onNight,
    this.onAi,
    this.aiLabel = 'AI 校对',
    this.onMore,
  });

  final ReaderPreferences preferences;
  final int chapterIndex;
  final String chapterTitle;
  final double? fraction;
  final ValueListenable<double?>? fractionListenable;
  final Animation<double> animation;
  final bool previewing;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final ValueChanged<double> onPreview;
  final ValueChanged<double> onCommitted;
  final ValueChanged<bool> onPreviewChanged;
  final VoidCallback onDirectory;
  final VoidCallback onBookmarks;
  final VoidCallback onAppearance;
  final VoidCallback onOperations;
  final VoidCallback? onFind;
  final VoidCallback onNight;
  final VoidCallback? onAi;
  final String aiLabel;

  /// Modern capsule overflow; receives the button context to anchor the menu.
  final ValueChanged<BuildContext>? onMore;

  @override
  Widget build(BuildContext context) {
    final preset = preferences.themePreset;
    final dockAnimation = animation.drive(
      CurveTween(curve: const Interval(0, .90)),
    );
    final progressAnimation = animation.drive(
      CurveTween(curve: const Interval(.10, 1)),
    );
    Widget buildProgress(double? value) => ReaderChapterProgress(
      key: ValueKey(('reader-chapter-progress', chapterIndex)),
      preset: preset,
      fraction: value,
      chapterLabel: chapterTitle,
      onPreview: onPreview,
      onCommitted: onCommitted,
      onPreviewChanged: onPreviewChanged,
      onPrevious: onPrevious,
      onNext: onNext,
    );
    final progressChild = fractionListenable != null
        ? ValueListenableBuilder<double?>(
            valueListenable: fractionListenable!,
            builder: (context, value, _) => buildProgress(value),
          )
        : buildProgress(fraction);
    final modern = !preferences.useClassicBottomBar;
    return Theme(
      data: preset.theme(Theme.of(context)),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ReaderChromeLayer(
                    animation: progressAnimation,
                    interactionThreshold: 0,
                    maintainSize: true,
                    slide: const Offset(0, 1.28),
                    curve: WenkuMotion.settle,
                    scaleFrom: .90,
                    clip: false,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: modern ? 620 : DockLayout.widthFor(5) - 24,
                      ),
                      child: progressChild,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (modern)
                    Visibility(
                      visible: !previewing,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: ReaderChromeLayer(
                        animation: dockAnimation,
                        interactionThreshold: 0,
                        maintainSize: true,
                        slide: const Offset(0, 1),
                        curve: WenkuMotion.settle,
                        scaleFrom: .96,
                        clip: false,
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: ReaderMenuCapsule(
                            preset: preset,
                            onDirectory: onDirectory,
                            onAppearance: onAppearance,
                            onFind: onFind,
                            onBookmarks: onBookmarks,
                            onMore: onMore,
                          ),
                        ),
                      ),
                    )
                  else
                    Visibility(
                      visible: !previewing,
                      maintainSize: true,
                      maintainAnimation: true,
                      maintainState: true,
                      child: ReaderChromeLayer(
                        animation: dockAnimation,
                        interactionThreshold: 0,
                        maintainSize: true,
                        slide: const Offset(0, 1),
                        curve: WenkuMotion.settle,
                        scaleFrom: .96,
                        clip: false,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: DockLayout.widthFor(onAi == null ? 6 : 7),
                          ),
                          child: LiquidGlass(
                            key: const ValueKey('reader-liquid-dock'),
                            radius: DockLayout.heightOf(context) / 2,
                            thickness: 16,
                            tintColor: preset.panelColor,
                            padding: const EdgeInsets.symmetric(
                              horizontal: DockLayout.horizontalInset,
                            ),
                            child: Row(
                              children: [
                                _DockAction(
                                  key: const ValueKey('reader-catalogue-entry'),
                                  icon: CupertinoIcons.list_bullet,
                                  label: '目录',
                                  onPressed: onDirectory,
                                ),
                                _DockAction(
                                  key: const ValueKey('reader-bookmarks-entry'),
                                  icon: CupertinoIcons.bookmark,
                                  label: '书签',
                                  onPressed: onBookmarks,
                                ),
                                _DockAction(
                                  key: const ValueKey('reader-settings'),
                                  icon: CupertinoIcons.textformat,
                                  label: '外观',
                                  onPressed: onAppearance,
                                ),
                                _DockAction(
                                  key: const ValueKey(
                                    'reader-operations-entry',
                                  ),
                                  icon: CupertinoIcons.slider_horizontal_3,
                                  label: '操作',
                                  onPressed: onOperations,
                                ),
                                _DockAction(
                                  key: const ValueKey('reader-find-entry'),
                                  icon: CupertinoIcons.search,
                                  label: '查找',
                                  onPressed: onFind,
                                ),
                                if (onAi != null)
                                  _DockAction(
                                    key: const ValueKey('reader-ai'),
                                    icon: CupertinoIcons.sparkles,
                                    label: aiLabel,
                                    onPressed: onAi,
                                  ),
                                _DockAction(
                                  key: const ValueKey('reader-night-entry'),
                                  icon: preset.isDark
                                      ? CupertinoIcons.sun_max
                                      : CupertinoIcons.moon,
                                  label: preset.isDark ? '日间' : '夜读',
                                  onPressed: onNight,
                                ),
                              ],
                            ),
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
}

class _DockAction extends StatelessWidget {
  const _DockAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      child: JellyTapSurface(
        onTap: onPressed,
        child: SizedBox(
          height: DockLayout.heightOf(context),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ArchiveIcon(
                  icon,
                  size: DockLayout.iconSize,
                  color: onPressed == null
                      ? Theme.of(context).disabledColor
                      : null,
                ),
                const SizedBox(height: DockLayout.labelGap),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: DockLayout.labelFontSize,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.1,
                        height: 1.15,
                        color: onPressed == null
                            ? Theme.of(context).disabledColor
                            : null,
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
