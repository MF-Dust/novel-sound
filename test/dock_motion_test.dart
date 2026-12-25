import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/dock_auto_hide.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const box = Key('box');

  Future<DockAutoHide> pumpSlide(
    WidgetTester tester, {
    bool reduceMotion = false,
  }) async {
    final hide = DockAutoHide();
    addTearDown(hide.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Align(
            alignment: Alignment.topLeft,
            child: DockAutoHideSlide(
              hide: hide,
              child: const SizedBox(key: box, width: 100, height: 100),
            ),
          ),
        ),
      ),
    );
    return hide;
  }

  double top(WidgetTester tester) => tester.getTopLeft(find.byKey(box)).dy;

  testWidgets('dock slide reverses mid-flight without a jump', (tester) async {
    final hide = await pumpSlide(tester);
    hide.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final before = top(tester);
    expect(before, inExclusiveRange(0, 100));

    hide.value = false;
    await tester.pump();
    expect(top(tester), moreOrLessEquals(before, epsilon: 0.01));
    // Momentum carries on briefly before the spring turns it around.
    await tester.pump(const Duration(milliseconds: 8));
    expect(top(tester), greaterThan(before));
    await tester.pumpAndSettle();
    expect(top(tester), 0);
  });

  testWidgets('dock slide lands at once with reduced motion', (tester) async {
    final hide = await pumpSlide(tester, reduceMotion: true);
    hide.value = true;
    await tester.pump();
    expect(top(tester), 100);
    expect(tester.hasRunningAnimations, isFalse);
  });

  Future<void> pumpDock(
    WidgetTester tester, {
    bool highContrast = false,
    ValueChanged<int>? onSelected,
  }) => tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(highContrast: highContrast),
        child: ShellDock(
          selectedIndex: 0,
          onSelected: onSelected ?? (_) {},
          staticMaterial: false,
        ),
      ),
    ),
  );

  testWidgets('dock tabs respond on press, before release', (tester) async {
    int? selected;
    await pumpDock(tester, onSelected: (i) => selected = i);
    final tab = find.byType(HomePressable).at(1);
    double width() => tester
        .widget<Transform>(
          find.descendant(of: tab, matching: find.byType(Transform)).first,
        )
        .transform
        .entry(0, 0);
    expect(width(), 1);
    final gesture = await tester.startGesture(tester.getCenter(tab));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 120));
    expect(width(), lessThan(0.97));
    expect(selected, isNull);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(width(), 1);
  });

  testWidgets('dock tab exposes one label with its selected state', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpDock(tester);
    final data = tester
        .getSemantics(find.byType(MergeSemantics).first)
        .getSemanticsData();
    expect(data.label.contains('\n'), isFalse);
    expect(data.label, isNotEmpty);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    handle.dispose();
  });

  testWidgets('high contrast dock is opaque with a solid outline', (
    tester,
  ) async {
    await pumpDock(tester, highContrast: true);
    expect(find.byType(BackdropFilter), findsNothing);
    final fill = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byKey(const ValueKey('liquid-dock')),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(fill.color.a, 1);
  });
}
