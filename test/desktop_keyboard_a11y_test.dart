import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/desktop_platform.dart';
import 'package:fqapp/widgets/adaptive_nav_rail.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/desktop_shell_scope.dart';
import 'package:fqapp/widgets/home/home_sheet.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('HomePressable shows keyboard focus ring and activates on Enter/Space', (tester) async {
    var taps = 0;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Scaffold(
          body: HomePressable(
            semanticLabel: '测试卡片',
            onTap: () => taps++,
            child: const SizedBox(width: 120, height: 48, child: Text('卡片')),
          ),
        ),
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(
      tester.any(
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is ShapeDecoration &&
              (w.decoration as ShapeDecoration).shape
                  is RoundedSuperellipseBorder &&
              ((w.decoration as ShapeDecoration).shape
                          as RoundedSuperellipseBorder)
                      .side
                      .width ==
                  2,
        ),
      ),
      isTrue,
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(taps, 2);
  });

  testWidgets('RailNavItem shows keyboard focus ring and activates on Enter', (tester) async {
    var taps = 0;
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(() {
      FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Scaffold(
          body: RailNavItem(
            icon: CupertinoIcons.book,
            label: '主页',
            selected: false,
            progress: 1,
            collapsedWidth: 68,
            expandedWidth: 224,
            palette: const AppleBooksPalette(false),
            onTap: () => taps++,
          ),
        ),
      ),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();

    final container = tester.widget<AnimatedContainer>(
      find.descendant(
        of: find.byType(RailNavItem),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final shape = (container.decoration as ShapeDecoration).shape as RoundedSuperellipseBorder;
    expect(shape.side.width, 2);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('HomeSheetFrame and showAppleBooksSheet share 44x44 close button', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showAppleBooksSheet<void>(
                  context: context,
                  title: '测试面板',
                  maxHeightFactor: 0.7,
                  contentPadding: const EdgeInsets.all(16),
                  builder: (_) => const Text('面板内容'),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('测试面板'), findsOneWidget);
    expect(find.text('面板内容'), findsOneWidget);
    final closeSize = tester.getSize(find.byType(AppleBooksSheetCloseButton));
    expect(closeSize.width, greaterThanOrEqualTo(44));
    expect(closeSize.height, greaterThanOrEqualTo(44));
    expect(find.byIcon(CupertinoIcons.xmark), findsOneWidget);

    await tester.tap(find.byType(AppleBooksSheetCloseButton));
    await tester.pumpAndSettle();
    expect(find.text('测试面板'), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: const Scaffold(
          body: HomeSheetFrame(
            title: '内嵌面板',
            children: [Text('内容')],
          ),
        ),
      ),
    );
    expect(find.byType(AppleBooksSheetCloseButton), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.xmark), findsOneWidget);
  });

  testWidgets('DesktopAppFrame handles Ctrl+1/2/3 and Ctrl+B shortcuts', (tester) async {
    final prevTab = desktopTab.value;
    final prevExpanded = DesktopShellState.sidebarExpanded.value;
    addTearDown(() {
      desktopTab.value = prevTab;
      DesktopShellState.sidebarExpanded.value = prevExpanded;
      DesktopShellState.clearReaderChrome(Object());
    });
    desktopTab.value = 0;
    DesktopShellState.sidebarExpanded.value = true;

    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: DesktopPlatform.navigatorKey,
        theme: AppTheme.createTheme(Brightness.light),
        builder: (context, child) => DesktopAppFrame(child: child ?? const SizedBox()),
        home: const Scaffold(body: Focus(autofocus: true, child: Text('Body'))),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(desktopTab.value, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(desktopTab.value, 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(desktopTab.value, 0);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(DesktopShellState.sidebarExpanded.value, isFalse);
  });

  testWidgets('showAppleBooksSheet works in wide macOS-style window (1280x800)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showAppleBooksSheet<int>(
                  context: context,
                  title: '更多操作',
                  builder: (sheet) => SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          title: const Text('打开详情'),
                          onTap: () => Navigator.pop(sheet, 0),
                        ),
                      ],
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('更多操作'), findsOneWidget);
    expect(find.text('打开详情'), findsOneWidget);

    final itemRect = tester.getRect(find.text('打开详情'));
    expect(itemRect.left, greaterThan(300));
    expect(itemRect.right, lessThan(980));

    // Clicking the transparent side margin dismisses the floating card.
    await tester.tapAt(const Offset(100, 700));
    await tester.pumpAndSettle();
    expect(find.text('更多操作'), findsNothing);
  });

  testWidgets('DetailPage shows back bar in wide window without DesktopAppFrame', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final item = MediaItem(
      id: '999',
      title: '测试书籍',
      cover: '',
      author: '作者',
      badge: '',
      ep: '',
      kind: 'book',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.createTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => DetailPage(
                      item: item,
                      directoryLoader: (bookId, {String tab = ''}) async =>
                          const [],
                    ),
                  ),
                ),
                child: const Text('进入详情'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('进入详情'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('desktop_detail_back')), findsOneWidget);

    await tester.tap(find.byKey(const Key('desktop_detail_back')));
    await tester.pumpAndSettle();
    expect(find.text('进入详情'), findsOneWidget);
  });
}
