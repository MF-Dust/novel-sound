// Classic dock regression: concentric geometry (outer capsule vs selection
// backdrop, both continuous-curvature squircles), full icon+label coverage,
// and the draggable highlight that follows the finger and switches pages on
// release.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart'
    show SemanticsAction, SemanticsActionEvent;
import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/app_style_tokens.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/classic_shell_dock.dart';
import 'package:fqapp/widgets/home/home_design.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // dock 外轮廓：56 高全胶囊（圆角 28）；选中背景内缩 4、圆角 24 = 28 − 4。
  // 64 → 56 是 issue #478 的收窄：底部条更矮，宫格多露一截。
  const outerRadius = 28.0;
  const inset = 4.0;
  const innerRadius = outerRadius - inset;

  // 400 宽屏幕：dock 封顶 278 居中（left = 61），内容区宽 270，均分 3 项 = 90。
  const itemWidth = 90.0;
  // 项 i 的背景块 left = 61 + 4(内缩) + i × 90。
  double selectionLeft(int index) => 65 + index * itemWidth;

  Future<void> pumpDock(
    WidgetTester tester, {
    required int selectedIndex,
    Brightness brightness = Brightness.light,
    bool eink = false,
    ValueChanged<int>? onSelected,
    Size size = const Size(400, 900),
    bool settle = true,
    bool disableAnimations = false,
  }) async {
    einkModeNotifier.value = eink;
    addTearDown(() => einkModeNotifier.value = false);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: brightness,
          extensions: const [AppStyleTokens.classic()],
        ),
        home: MediaQuery(
          data: MediaQueryData(
            size: size,
            disableAnimations: disableAnimations,
          ),
          child: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: ClassicShellDock(
              selectedIndex: selectedIndex,
              onSelected: onSelected ?? (_) {},
              overVideo: false,
            ),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    }
  }

  /// 交互用例公共泵：持有可变选中态，切换结果通过 [onSelected] 回传给用例。
  Future<void> pumpInteractiveDock(
    WidgetTester tester, {
    required int initial,
    required ValueChanged<int> onSelected,
    bool disableAnimations = false,
  }) async {
    var selected = initial;
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          return MaterialApp(
            theme: ThemeData(extensions: const [AppStyleTokens.classic()]),
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(400, 900),
                disableAnimations: disableAnimations,
              ),
              child: Scaffold(
                body: const SizedBox.expand(),
                bottomNavigationBar: ClassicShellDock(
                  selectedIndex: selected,
                  onSelected: (index) {
                    selected = index;
                    onSelected(index);
                    setState(() {});
                  },
                  overVideo: false,
                ),
              ),
            ),
          );
        },
      ),
    );
    await tester.pumpAndSettle();
  }

  ShapeDecoration selectionDecoration(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find.byKey(const ValueKey('classic-dock-selection')),
              )
              .decoration
          as ShapeDecoration;

  ShapeDecoration surfaceDecoration(WidgetTester tester) =>
      tester
              .widget<Container>(
                find.byKey(const ValueKey('classic-dock-surface')),
              )
              .decoration!
          as ShapeDecoration;

  // 圆角必须挂在连续曲率形状上：普通 RoundedRectangleBorder 也算「有
  // 圆角」，断言收紧到 RoundedSuperellipseBorder 才能守住 squircle 回归。
  double radiusOf(ShapeDecoration decoration) =>
      (decoration.shape as RoundedSuperellipseBorder).borderRadius
          .resolve(TextDirection.ltr)
          .topLeft
          .x;

  Rect selectionRect(WidgetTester tester) =>
      tester.getRect(find.byKey(const ValueKey('classic-dock-selection')));

  testWidgets('outer capsule nests the selection backdrop concentrically', (
    tester,
  ) async {
    await pumpDock(tester, selectedIndex: 0);

    final dockRect = tester.getRect(
      find.byKey(const ValueKey('classic-dock-surface')),
    );
    final bgRect = selectionRect(tester);

    // 外轮廓 56 高、圆角 28 = 高/2 的全胶囊。
    expect(dockRect.height, 56);
    expect(radiusOf(surfaceDecoration(tester)), outerRadius);

    // 贴边侧（左侧、上下）内缩均匀 4px；右侧是相邻项边界不贴边。
    expect(bgRect.left - dockRect.left, moreOrLessEquals(inset, epsilon: 0.01));
    expect(dockRect.right - bgRect.right, greaterThan(inset));
    expect(bgRect.top - dockRect.top, moreOrLessEquals(inset, epsilon: 0.01));
    expect(
      dockRect.bottom - bgRect.bottom,
      moreOrLessEquals(inset, epsilon: 0.01),
    );

    // 尾项贴边侧（右侧）同样内缩 4px。
    await pumpDock(tester, selectedIndex: 3);
    final lastRect = selectionRect(tester);
    expect(
      dockRect.right - lastRect.right,
      moreOrLessEquals(inset, epsilon: 0.01),
    );
    expect(lastRect.left - dockRect.left, greaterThan(inset));

    // 同心规则：内层圆角 = 外层圆角 − 内缩间距。
    expect(radiusOf(selectionDecoration(tester)), innerRadius);

    // 背景不溢出 dock。
    expect(dockRect.contains(bgRect.topLeft), isTrue);
    expect(dockRect.contains(bgRect.bottomRight), isTrue);

    // clip 必须与 ShapeDecoration 形状一致（连续曲率），防止退化为 ClipRRect。
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('classic-dock-surface')),
        matching: find.byType(ClipRSuperellipse),
      ),
      findsOneWidget,
    );
  });

  testWidgets('selection backdrop wraps the icon and the label', (
    tester,
  ) async {
    await pumpDock(tester, selectedIndex: 1);

    final bgRect = selectionRect(tester);
    final iconRect = tester.getRect(find.byIcon(LucideIcons.library_big));
    final labelRect = tester.getRect(find.text('书架'));

    // 图标与文字完整落在背景内。
    expect(bgRect.contains(iconRect.topLeft), isTrue);
    expect(bgRect.contains(iconRect.bottomRight), isTrue);
    expect(bgRect.contains(labelRect.topLeft), isTrue);
    expect(bgRect.contains(labelRect.bottomRight), isTrue);

    // 上下留白对称且不贴边（内容块居中、四周有余量）。
    final topGap = iconRect.top - bgRect.top;
    final bottomGap = bgRect.bottom - labelRect.bottom;
    expect(topGap, greaterThan(inset));
    expect(bottomGap, greaterThan(inset));
    expect(topGap, moreOrLessEquals(bottomGap, epsilon: 1.5));
  });

  testWidgets('tapping a destination slides the highlight over', (
    tester,
  ) async {
    var selected = 1;
    await pumpInteractiveDock(
      tester,
      initial: 1,
      onSelected: (i) => selected = i,
    );

    await tester.tap(find.text('首页'));
    expect(selected, 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final traveling = selectionRect(tester).left;
    expect(traveling, lessThan(selectionLeft(1) - 10));
    expect(traveling, greaterThan(selectionLeft(0) + 10));
    await tester.pumpAndSettle();

    expect(selected, 0);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
    expect(
      selectionDecoration(tester).color,
      HomePalette.accent.withValues(alpha: .12),
    );
  });

  testWidgets('page-side selection changes slide the highlight too', (
    tester,
  ) async {
    await pumpDock(tester, selectedIndex: 1);
    await pumpDock(tester, selectedIndex: 0, settle: false);

    await tester.pump(const Duration(milliseconds: 60));
    final traveling = selectionRect(tester).left;
    expect(traveling, lessThan(selectionLeft(1) - 10));
    expect(traveling, greaterThan(selectionLeft(0) + 10));
    await tester.pumpAndSettle();
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
  });

  testWidgets('spring converges over ~290ms, not within the first frames', (
    tester,
  ) async {
    var selected = 1;
    await pumpInteractiveDock(
      tester,
      initial: 1,
      onSelected: (i) => selected = i,
    );
    await tester.tap(find.text('首页'));
    await tester.pump(); // 启动弹簧
    for (var i = 0; i < 7; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final traveling = selectionRect(tester).left;
    expect(traveling, greaterThan(selectionLeft(0) + 4));
    expect(traveling, lessThan(selectionLeft(1) - 10));
    await tester.pumpAndSettle();
    expect(selected, 0);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
  });

  testWidgets('rapid successive switches restart the spring without error', (
    tester,
  ) async {
    var selected = 0;
    await pumpInteractiveDock(
      tester,
      initial: 0,
      onSelected: (i) => selected = i,
    );
    await tester.tap(find.text('书架')); // -> 1，启动弹簧
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60)); // 仍在途中
    await tester.tap(find.text('我的')); // -> 2，弹簧活跃时再次 _settleTo
    await tester.pump(); // 若重复 start 活跃 Ticker，此处抛异常
    await tester.pumpAndSettle();
    expect(selected, 2);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(2), epsilon: 1),
    );
  });

  testWidgets('system reduce-motion snaps the highlight without travel', (
    tester,
  ) async {
    var selected = 1;
    await pumpInteractiveDock(
      tester,
      initial: 1,
      onSelected: (i) => selected = i,
      disableAnimations: true,
    );
    await tester.tap(find.text('首页'));
    await tester.pump();
    expect(selected, 0);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
  });

  testWidgets('dragging the dock tracks the finger and switches on release', (
    tester,
  ) async {
    var selected = 1;
    await pumpInteractiveDock(
      tester,
      initial: 1,
      onSelected: (i) => selected = i,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('书架')),
    );
    await gesture.moveBy(const Offset(-60, 0));
    await tester.pump();

    final tracking = selectionRect(tester);
    expect(tracking.left, moreOrLessEquals(selectionLeft(1) - 60, epsilon: 1));
    expect(selected, 1);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, 0);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
  });

  testWidgets('short drag springs back without switching', (tester) async {
    var selected = 1;
    await pumpInteractiveDock(
      tester,
      initial: 1,
      onSelected: (i) => selected = i,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('书架')),
    );
    await gesture.moveBy(const Offset(-15, 0));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveBy(const Offset(-15, 0));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(selected, 1);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(1), epsilon: 1),
    );
  });

  testWidgets('drag release rebounds past the resting position then settles', (
    tester,
  ) async {
    var selected = 1;
    await pumpInteractiveDock(
      tester,
      initial: 1,
      onSelected: (i) => selected = i,
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('书架')),
    );
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump();
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(1) - 30, epsilon: 1),
    );
    await gesture.up();
    await tester.pump();
    expect(selectionRect(tester).left, lessThan(selectionLeft(1)));
    var maxLeft = selectionRect(tester).left;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final left = selectionRect(tester).left;
      if (left > maxLeft) maxLeft = left;
    }
    expect(maxLeft, greaterThan(selectionLeft(1) + 2));
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(1), epsilon: 1),
    );
  });

  testWidgets('dragging across several tabs lands on the far tab', (
    tester,
  ) async {
    var selected = 2;
    await pumpInteractiveDock(
      tester,
      initial: 2,
      onSelected: (i) => selected = i,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('我的')),
    );
    await gesture.moveBy(const Offset(-200, 0));
    await tester.pump();
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
    expect(selected, 2);

    await gesture.up();
    await tester.pump();
    expect(selected, 0);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
    await tester.pumpAndSettle();
    expect(selected, 0);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
  });

  testWidgets('a fling advances one tab without passing halfway', (
    tester,
  ) async {
    var selected = 1;
    await pumpInteractiveDock(
      tester,
      initial: 1,
      onSelected: (i) => selected = i,
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('书架')),
    );
    await gesture.moveBy(
      const Offset(-20, 0),
      timeStamp: const Duration(milliseconds: 16),
    );
    await gesture.moveBy(
      const Offset(-20, 0),
      timeStamp: const Duration(milliseconds: 32),
    );
    await gesture.up(timeStamp: const Duration(milliseconds: 32));
    await tester.pumpAndSettle();
    expect(selected, 0);
    expect(
      selectionRect(tester).left,
      moreOrLessEquals(selectionLeft(0), epsilon: 1),
    );
  });

  testWidgets('dock caps its width and centers on wide screens', (
    tester,
  ) async {
    await pumpDock(tester, selectedIndex: 0, size: const Size(800, 900));

    final dockRect = tester.getRect(
      find.byKey(const ValueKey('classic-dock-surface')),
    );
    expect(dockRect.width, moreOrLessEquals(278, epsilon: 0.01));
    expect(dockRect.center.dx, moreOrLessEquals(400, epsilon: 0.01));

    final bgRect = selectionRect(tester);
    expect(bgRect.width, moreOrLessEquals(itemWidth, epsilon: 0.01));
    expect(bgRect.left - dockRect.left, moreOrLessEquals(inset, epsilon: 0.01));
    expect(
      bgRect.center.dx,
      moreOrLessEquals(tester.getRect(find.text('首页')).center.dx, epsilon: 1),
    );
  });

  testWidgets('eink keeps the same geometry with white-on-black selection', (
    tester,
  ) async {
    await pumpDock(tester, selectedIndex: 0, eink: true);

    final bgRect = selectionRect(tester);
    final dockRect = tester.getRect(
      find.byKey(const ValueKey('classic-dock-surface')),
    );
    // 同心几何在 eink 下不变。
    expect(bgRect.height, 56 - 2 * inset);
    expect(bgRect.top - dockRect.top, inset);
    expect(radiusOf(selectionDecoration(tester)), innerRadius);

    // 黑底上的图标与文字一起反白。
    expect(selectionDecoration(tester).color, Colors.black);
    expect(
      tester.widget<Icon>(find.byIcon(LucideIcons.house)).color,
      Colors.white,
    );
    expect(tester.widget<Text>(find.text('首页')).style!.color, Colors.white);
  });

  testWidgets('dark glass surface uses the stronger accent tint', (
    tester,
  ) async {
    await pumpDock(tester, selectedIndex: 1, brightness: Brightness.dark);

    expect(
      selectionDecoration(tester).color,
      HomePalette.accent.withValues(alpha: .20),
    );
    // 深色玻璃下选中文字用 accent。
    expect(
      tester.widget<Text>(find.text('书架')).style!.color,
      HomePalette.accent,
    );
  });

  testWidgets('入口 Semantics 注册 tap 激活动作，屏幕阅读器双击可切换', (tester) async {
    // PR #320 审查遗留：手势在子级 GestureDetector 上，外层 Semantics 只标
    // button/selected 时 TalkBack 能读出但双击无法激活，须显式补 onTap。
    final handle = tester.ensureSemantics();
    try {
      var selected = -1;
      await pumpInteractiveDock(
        tester,
        initial: 0,
        onSelected: (index) => selected = index,
      );

      const labels = ['首页', '书架', '我的'];
      for (final label in labels) {
        // widget 级：入口的 Semantics 必须显式持有 onTap。
        final semantics = tester.widget<Semantics>(
          find
              .ancestor(of: find.text(label), matching: find.byType(Semantics))
              .first,
        );
        expect(
          semantics.properties.onTap,
          isNotNull,
          reason: '$label 缺少语义激活动作',
        );
        // 节点级：合并后的语义节点带 tap 动作。
        final node = tester.getSemantics(find.bySemanticsLabel(label));
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
          reason: label,
        );
      }

      // 模拟屏幕阅读器双击：执行语义 tap 动作应真的切换选中项。
      final shelfNode = tester.getSemantics(find.bySemanticsLabel('书架'));
      tester.binding.performSemanticsAction(
        SemanticsActionEvent(
          type: SemanticsAction.tap,
          viewId: tester.view.viewId,
          nodeId: shelfNode.id,
        ),
      );
      await tester.pumpAndSettle();
      expect(selected, 1);
    } finally {
      handle.dispose();
    }
  });
}
