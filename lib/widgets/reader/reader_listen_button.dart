import 'package:material_ui/material_ui.dart';

import '../../services/reader_preferences.dart';
import 'reader_theme.dart';
import 'package:cupertino_ui/cupertino_ui.dart';

/// The official f7s glyph; playback controls belong to the global capsule.
class ReaderListenButton extends StatelessWidget {
  const ReaderListenButton({
    super.key,
    required this.preset,
    required this.loading,
    required this.unavailable,
    required this.onTap,
  });

  final ReaderThemePreset preset;
  final bool loading;
  final bool unavailable;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final asset = preset.hasDarkBackground
        ? 'listen_dark'
        : switch (preset) {
            ReaderThemePreset.eyeCare ||
            ReaderThemePreset.parchment => 'listen_parchment',
            _ => 'listen_light',
          };
    final reducedMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    return Semantics(
      button: true,
      enabled: !loading && onTap != null,
      label: loading
          ? '正在开始听书'
          : unavailable
          ? '听书，暂无可用资源'
          : '听当前书',
      child: Material(
        color: Colors.transparent,
        shape: CircleBorder(side: BorderSide.none),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: loading ? null : onTap,
          child: SizedBox.square(
            dimension: kReaderActionSize,
            child: ExcludeSemantics(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Ink.image(
                    image: AssetImage('assets/images/reader/$asset.webp'),
                    width: kReaderActionSize,
                    height: kReaderActionSize,
                    fit: BoxFit.contain,
                  ),
                  if (loading)
                    SizedBox.square(
                      dimension: 18,
                      child: reducedMotion
                          ? Icon(
                              CupertinoIcons.hourglass,
                              color: preset.textColor,
                            )
                          : const CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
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
