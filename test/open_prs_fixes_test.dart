import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/desktop_app_frame.dart';
import 'package:fqapp/widgets/missing_text_chapters.dart';
import 'package:fqapp/widgets/reader/reader_find_panel.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('DesktopTabs.back returns along recent visit order without loops', () {
    final tabs = DesktopTabs();
    addTearDown(tabs.dispose);
    tabs.value = 1;
    tabs.value = 2;
    tabs.value = 1;
    expect(tabs.value, 1);
    tabs.back();
    expect(tabs.value, 2);
    tabs.back();
    expect(tabs.value, 0);
    tabs.back();
    expect(tabs.value, 0);
  });

  test(
    'ReaderFindPanel.navigationStep maps Enter / Shift+Enter on desktop',
    () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const enter = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.enter,
        logicalKey: LogicalKeyboardKey.enter,
        timeStamp: Duration.zero,
      );
      expect(ReaderFindPanel.navigationStep(enter), 1);
      const up = KeyUpEvent(
        physicalKey: PhysicalKeyboardKey.enter,
        logicalKey: LogicalKeyboardKey.enter,
        timeStamp: Duration.zero,
      );
      expect(ReaderFindPanel.navigationStep(up), isNull);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(ReaderFindPanel.navigationStep(enter), isNull);
    },
  );

  testWidgets('ReaderFindPanel shows desktop up/down arrows when idle', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ReaderFindPanel(
            paragraphs: [ReaderFindParagraph(start: 0, text: '示例正文')],
            preset: ReaderThemePreset.light,
          ),
        ),
      ),
    );
    final prev = find.byKey(const ValueKey('reader-find-previous'));
    final next = find.byKey(const ValueKey('reader-find-next'));
    expect(prev, findsOneWidget);
    expect(next, findsOneWidget);
    expect(tester.widget<IconButton>(prev).onPressed, isNull);
    expect(tester.widget<IconButton>(next).onPressed, isNull);
  });

  testWidgets('MissingTextChapters lists gaps and fires single/batch retries', (
    tester,
  ) async {
    Chapter? single;
    var allCalls = 0;
    final chapters = [
      Chapter(itemId: 'c2', title: '第2章', volumeName: ''),
      Chapter(itemId: 'c4', title: '第4章', volumeName: ''),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MissingTextChapters(
            chapters: chapters,
            onRetry: (c) => single = c,
            onRetryAll: () => allCalls++,
          ),
        ),
      ),
    );
    expect(find.text('查看缺失章节（2）'), findsOneWidget);
    await tester.tap(find.text('查看缺失章节（2）'));
    await tester.pumpAndSettle();
    expect(find.text('第2章'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('retry-missing-text-c4')));
    expect(single?.itemId, 'c4');
    await tester.tap(find.text('补下载缺章'));
    expect(allCalls, 1);
  });
}
