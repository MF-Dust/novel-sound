import 'package:flutter/widgets.dart';

enum PerformanceEffect { glass, edgeBlur, motion, animatedIcons, shelf3d }

/// The lightweight preset is separate from the normal appearance preferences.
/// Switching it off restores those preferences without rewriting them.
@immutable
class PerformancePreferences {
  const PerformancePreferences({this.enabled = false, this.effects = const {}});
  final bool enabled;
  final Set<PerformanceEffect> effects;

  bool allows(PerformanceEffect effect) => !enabled || effects.contains(effect);
  bool get glass => allows(PerformanceEffect.glass);
  bool get edgeBlur => allows(PerformanceEffect.edgeBlur);
  bool get motion => allows(PerformanceEffect.motion);
  bool get animatedIcons => allows(PerformanceEffect.animatedIcons);
  bool get shelf3d => allows(PerformanceEffect.shelf3d);

  @override
  bool operator ==(Object other) =>
      other is PerformancePreferences &&
      other.enabled == enabled &&
      other.effects.length == effects.length &&
      other.effects.containsAll(effects);
  @override
  int get hashCode => Object.hash(enabled, Object.hashAllUnordered(effects));
}

class PerformanceScope extends InheritedWidget {
  const PerformanceScope({
    super.key,
    required this.preferences,
    this.explicitReduceMotion,
    required super.child,
  });
  final PerformancePreferences preferences;

  /// The app/system accessibility choice before a performance preset makes
  /// MediaQuery.disableAnimations true for page transitions. Null preserves
  /// the existing MediaQuery contract for isolated widgets and other hosts.
  final bool? explicitReduceMotion;

  static bool reduceMotionOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PerformanceScope>()
          ?.explicitReduceMotion ??
      MediaQuery.disableAnimationsOf(context);
  static PerformancePreferences of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PerformanceScope>()
          ?.preferences ??
      const PerformancePreferences();
  @override
  bool updateShouldNotify(PerformanceScope oldWidget) =>
      preferences != oldWidget.preferences ||
      explicitReduceMotion != oldWidget.explicitReduceMotion;
}
