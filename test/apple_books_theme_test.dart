import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/home/home_masthead.dart';
import 'package:fqapp/widgets/home/home_rank_shelf.dart';
import 'package:fqapp/widgets/home/home_reading_row.dart';
import 'package:fqapp/widgets/settings/settings_widgets.dart';
import 'package:fqapp/widgets/shelf/book_collection_tiles.dart';
import 'package:fqapp/widgets/shell_dock.dart';
import 'package:fqapp/widgets/wenku/archive_shelf.dart';
import 'package:fqapp/widgets/wenku/src/archive_shelf_entry.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrapWithTheme(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool einkMode = false,
  bool oledMode = false,
}) {
  return MaterialApp(
    theme: AppTheme.createTheme(
      brightness,
      einkMode: einkMode,
      oledMode: oledMode,
    ),
    home: Scaffold(body: Center(child: child)),
  );
}

MediaItem _sampleBook({
  String id = '12345',
  String title = '山河枕',
  String author = '墨书白',
  String source = 'fanqie',
  String intro = '',
}) {
  return MediaItem(
    id: id,
    title: title,
    cover: '',
    author: author,
    badge: '',
    ep: '',
    kind: 'book',
    intro: intro,
    source: source,
  );
}

void main() {
  group('AppleBooksPalette 4-mode invariants', () {
    test('light mode matches Apple Books iOS/macOS tokens', () {
      const palette = AppleBooksPalette(false, eink: false, oled: false);

      expect(palette.canvas, Colors.white);
      expect(palette.groupedCanvas, const Color(0xFFF2F2F7));
      expect(palette.sidebar, const Color(0xFFF5F5F7));
      expect(palette.surface, Colors.white);
      expect(palette.secondarySurface, const Color(0xFFF2F2F7));
      expect(palette.ink, const Color(0xFF1C1C1E));
      expect(palette.secondaryInk, const Color(0xFF6E6E73));
      expect(palette.tertiaryInk, const Color(0xFF8E8E93));
      expect(palette.separator, const Color(0x1F3C3C43));
      expect(palette.accent, const Color(0xFFE85D04));
      expect(palette.ctaFill, const Color(0xFF1C1C1E));
      expect(palette.ctaOnFill, Colors.white);
    });

    test('dark mode matches Apple Books dark tokens', () {
      const palette = AppleBooksPalette(true, eink: false, oled: false);

      expect(palette.canvas, Colors.black);
      expect(palette.groupedCanvas, Colors.black);
      expect(palette.sidebar, const Color(0xFF1C1C1E));
      expect(palette.surface, const Color(0xFF1C1C1E));
      expect(palette.secondarySurface, const Color(0xFF2C2C2E));
      expect(palette.ink, const Color(0xFFF5F5F7));
      expect(palette.secondaryInk, const Color(0xFF98989D));
      expect(palette.separator, const Color(0x2E545458));
      expect(palette.accent, const Color(0xFFFF8A3D));
      expect(palette.ctaFill, Colors.white);
      expect(palette.ctaOnFill, const Color(0xFF1C1C1E));
    });

    test(
      'OLED mode uses pure black canvas and elevated near-black surfaces',
      () {
        const palette = AppleBooksPalette(true, eink: false, oled: true);

        expect(palette.canvas, Colors.black);
        expect(palette.surface, const Color(0xFF121214));
        expect(palette.secondarySurface, const Color(0xFF1C1C1F));
        expect(palette.separator, const Color(0xFF2C2C2E));
      },
    );

    test('e-ink mode forces pure black-on-white regardless of dark flag', () {
      for (final dark in [false, true]) {
        final palette = AppleBooksPalette(dark, eink: true, oled: true);

        expect(palette.canvas, Colors.white);
        expect(palette.groupedCanvas, Colors.white);
        expect(palette.sidebar, Colors.white);
        expect(palette.surface, Colors.white);
        expect(palette.secondarySurface, Colors.white);
        expect(palette.ink, Colors.black);
        expect(palette.secondaryInk, Colors.black);
        expect(palette.tertiaryInk, Colors.black);
        expect(palette.separator, Colors.black);
        expect(palette.accent, Colors.black);
        expect(palette.ctaFill, Colors.black);
        expect(palette.ctaOnFill, Colors.white);
      }
    });
  });

  group('AppleBooksCoverFrame & AppleBooksProgressBadge', () {
    testWidgets(
      'light mode renders ClipRSuperellipse, two-layer shadows, and dark pill badge',
      (tester) async {
        final prevEink = einkModeNotifier.value;
        einkModeNotifier.value = false;
        addTearDown(() => einkModeNotifier.value = prevEink);

        await tester.pumpWidget(
          _wrapWithTheme(
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 80,
                  height: 112,
                  child: AppleBooksCoverFrame(
                    child: ColoredBox(color: Colors.orange),
                  ),
                ),
                SizedBox(height: 8),
                AppleBooksProgressBadge(label: '42%'),
              ],
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byType(AppleBooksCoverFrame),
            matching: find.byType(ClipRSuperellipse),
          ),
          findsOneWidget,
        );

        final shadowBoxes = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(AppleBooksCoverFrame),
                matching: find.byType(DecoratedBox),
              ),
            )
            .where((box) {
              final dec = box.decoration;
              return dec is ShapeDecoration &&
                  dec.shadows != null &&
                  dec.shadows!.isNotEmpty;
            })
            .toList();
        expect(shadowBoxes, hasLength(1));
        final shadowDec = shadowBoxes.single.decoration as ShapeDecoration;
        expect(shadowDec.shadows, hasLength(2));

        final badgeBox = tester.widget<DecoratedBox>(
          find.descendant(
            of: find.byType(AppleBooksProgressBadge),
            matching: find.byType(DecoratedBox),
          ),
        );
        final badgeDec = badgeBox.decoration as ShapeDecoration;
        expect(badgeDec.color, const Color(0xB81C1C1E));
        final badgeShape = badgeDec.shape as RoundedSuperellipseBorder;
        expect(badgeShape.side, BorderSide.none);

        final badgeText = tester.widget<Text>(find.text('42%'));
        expect(badgeText.style?.color, Colors.white);
      },
    );

    testWidgets(
      'e-ink mode disables cover shadows and renders black-on-white 1px bordered badge',
      (tester) async {
        final prevEink = einkModeNotifier.value;
        einkModeNotifier.value = true;
        addTearDown(() => einkModeNotifier.value = prevEink);

        await tester.pumpWidget(
          _wrapWithTheme(
            const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 80,
                  height: 112,
                  child: AppleBooksCoverFrame(
                    child: ColoredBox(color: Colors.orange),
                  ),
                ),
                SizedBox(height: 8),
                AppleBooksProgressBadge(label: '42%'),
              ],
            ),
            einkMode: true,
          ),
        );

        final shadowBoxes = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byType(AppleBooksCoverFrame),
                matching: find.byType(DecoratedBox),
              ),
            )
            .where((box) {
              final dec = box.decoration;
              return dec is ShapeDecoration &&
                  dec.shadows != null &&
                  dec.shadows!.isNotEmpty;
            })
            .toList();
        expect(shadowBoxes, isEmpty);

        final badgeBox = tester.widget<DecoratedBox>(
          find.descendant(
            of: find.byType(AppleBooksProgressBadge),
            matching: find.byType(DecoratedBox),
          ),
        );
        final badgeDec = badgeBox.decoration as ShapeDecoration;
        expect(badgeDec.color, Colors.white);
        final badgeShape = badgeDec.shape as RoundedSuperellipseBorder;
        expect(
          badgeShape.side,
          const BorderSide(color: Colors.black, width: 1),
        );

        final badgeText = tester.widget<Text>(find.text('42%'));
        expect(badgeText.style?.color, Colors.black);
      },
    );
  });

  group('HomeMasthead & HomeContinueRow', () {
    testWidgets(
      'HomeMasthead renders 什锦铺 and search button without SHIJINPU / STORY ARCHIVE',
      (tester) async {
        var searchTapped = 0;

        await tester.pumpWidget(
          _wrapWithTheme(HomeMasthead(onSearch: () => searchTapped++)),
        );

        expect(find.text('什锦铺'), findsOneWidget);
        expect(find.text('SHIJINPU / STORY ARCHIVE'), findsNothing);
        expect(find.textContaining('STORY ARCHIVE'), findsNothing);

        final searchBtn = find.byKey(const Key('home_search_button'));
        expect(searchBtn, findsOneWidget);

        await tester.tap(searchBtn);
        await tester.pumpAndSettle();
        expect(searchTapped, 1);
      },
    );

    testWidgets(
      'HomeContinueRow renders title and detail without CONTINUE / and handles close tap',
      (tester) async {
        var opened = 0;
        var dismissed = 0;

        final now = ReadingNow(
          item: _sampleBook(title: '将进酒'),
          verb: '继续阅读',
          detail: '读到 第32章',
          progress: 0.45,
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            HomeContinueRow(
              now: now,
              onOpen: () => opened++,
              onDismiss: () => dismissed++,
            ),
          ),
        );

        expect(find.text('将进酒'), findsOneWidget);
        expect(find.text('继续阅读 · 读到 第32章'), findsOneWidget);
        expect(find.text('45%'), findsOneWidget);
        expect(find.textContaining('CONTINUE /'), findsNothing);

        await tester.tap(find.byIcon(CupertinoIcons.xmark));
        await tester.pumpAndSettle();
        expect(dismissed, 1);
        expect(opened, 0);

        await tester.tap(find.text('将进酒'));
        await tester.pumpAndSettle();
        expect(opened, 1);
      },
    );
  });

  group('SettingsGroupCard & ShelfNovelRow', () {
    testWidgets(
      'SettingsGroupCard renders with RoundedSuperellipseBorder shape',
      (tester) async {
        await tester.pumpWidget(
          _wrapWithTheme(
            const Padding(
              padding: EdgeInsets.all(16),
              child: SettingsGroupCard(
                children: [
                  SettingsRow(title: '外观设置', value: '浅色'),
                  SettingsRow(title: '阅读偏好'),
                ],
              ),
            ),
          ),
        );

        final cardMaterial = tester.widget<Material>(
          find.descendant(
            of: find.byType(SettingsGroupCard),
            matching: find.byType(Material),
          ),
        );
        expect(cardMaterial.shape, isA<RoundedSuperellipseBorder>());
        final shape = cardMaterial.shape as RoundedSuperellipseBorder;
        expect(
          shape.borderRadius,
          BorderRadius.circular(SettingsGroupCard.radius),
        );
        expect(find.text('外观设置'), findsOneWidget);
        expect(find.text('阅读偏好'), findsOneWidget);
      },
    );

    testWidgets(
      'ShelfNovelRow renders book title and progress without FQ- archive file code',
      (tester) async {
        var tapped = 0;

        await tester.pumpWidget(
          _wrapWithTheme(
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ShelfNovelRow(
                item: _sampleBook(id: '98765', title: '诡秘之主'),
                meta: '爱潜水的乌贼',
                progress: '已读 68%',
                onTap: () => tapped++,
              ),
            ),
          ),
        );

        expect(
          find.descendant(
            of: find.byType(Expanded),
            matching: find.text('诡秘之主'),
          ),
          findsOneWidget,
        );
        expect(find.text('爱潜水的乌贼'), findsOneWidget);
        expect(find.text('已读 68%'), findsOneWidget);
        expect(find.textContaining('FQ-'), findsNothing);
        expect(find.textContaining('SQ-'), findsNothing);

        await tester.tap(find.byType(ShelfNovelRow));
        await tester.pumpAndSettle();
        expect(tapped, 1);
      },
    );
  });

  group('HomeRankShelf Cover Flow', () {
    List<MediaItem> sampleBooks() => [
      _sampleBook(id: '101', title: '第一卷·山河枕', intro: '少年将军与长嫂的乱世家国。'),
      _sampleBook(id: '102', title: '第二卷·将进酒', intro: '浪荡败类纨绔攻对决睚眦必报美人受。'),
      _sampleBook(id: '103', title: '第三卷·诡秘之主', intro: '蒸汽与机械的浪潮之中，谁能触及非凡。'),
    ];

    testWidgets(
      'renders phone Cover Flow with #1, title, and advances to book #2 on next tap',
      (tester) async {
        final prevEink = einkModeNotifier.value;
        einkModeNotifier.value = false;
        addTearDown(() => einkModeNotifier.value = prevEink);

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final books = sampleBooks();
        await tester.pumpWidget(
          _wrapWithTheme(HomeRankShelf(books: books, onOpen: (_) {})),
        );
        await tester.pumpAndSettle();

        expect(find.text('#1'), findsOneWidget);
        expect(find.text('第一卷·山河枕'), findsWidgets);
        final prevBtn = find.byKey(const Key('home_rank_previous'));
        final nextBtn = find.byKey(const Key('home_rank_next'));
        expect(prevBtn, findsOneWidget);
        expect(nextBtn, findsOneWidget);

        await tester.tap(nextBtn);
        await tester.pumpAndSettle();

        expect(find.text('第二卷·将进酒'), findsWidgets);
        expect(find.text('第一卷·山河枕'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('renders cleanly in wide mode (~960px)', (tester) async {
      final prevEink = einkModeNotifier.value;
      einkModeNotifier.value = false;
      addTearDown(() => einkModeNotifier.value = prevEink);

      tester.view.physicalSize = const Size(960, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapWithTheme(HomeRankShelf(books: sampleBooks(), onOpen: (_) {})),
      );
      await tester.pumpAndSettle();

      expect(find.text('#1 排行榜'), findsOneWidget);
      expect(find.text('01 / 03'), findsOneWidget);
      expect(find.text('查看详情'), findsOneWidget);
      expect(find.byKey(const Key('home_rank_previous')), findsOneWidget);
      expect(find.byKey(const Key('home_rank_next')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders cleanly and steps in e-ink mode', (tester) async {
      final prevEink = einkModeNotifier.value;
      einkModeNotifier.value = true;
      addTearDown(() => einkModeNotifier.value = prevEink);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrapWithTheme(
          HomeRankShelf(books: sampleBooks(), onOpen: (_) {}),
          einkMode: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('#1'), findsOneWidget);
      expect(find.text('第一卷·山河枕'), findsWidgets);

      await tester.tap(find.byKey(const Key('home_rank_next')));
      await tester.pumpAndSettle();

      expect(find.text('第二卷·将进酒'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('ArchiveFileCarousel Cover Flow', () {
    List<ArchiveShelfEntry> sampleEntries() => [
      ArchiveShelfEntry(
        item: _sampleBook(
          id: '2001',
          title: '雪中悍刀行',
          source: 'fanqie',
          intro: '江湖是一张珠帘。',
        ),
        read: true,
        fraction: 0.35,
        chapterLabel: '第35章',
        sourceLabel: '番茄',
      ),
      ArchiveShelfEntry(
        item: _sampleBook(
          id: '2002',
          title: '庆余年',
          source: 'shuqi',
          intro: '积善之家，必有余庆。',
        ),
        read: true,
        fraction: 0.62,
        chapterLabel: '第62章',
        sourceLabel: '书旗',
      ),
      ArchiveShelfEntry(
        item: _sampleBook(
          id: '2003',
          title: '剑来',
          source: 'fanqie',
          intro: '大千世界，无奇不有。',
        ),
        sourceLabel: '番茄',
      ),
    ];

    testWidgets(
      'renders focused title and 1 / 3 scrubber in narrow mode without FQ-/SQ- codes',
      (tester) async {
        final prevEink = einkModeNotifier.value;
        einkModeNotifier.value = false;
        addTearDown(() => einkModeNotifier.value = prevEink);

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapWithTheme(
            ArchiveFileCarousel(
              entries: sampleEntries(),
              onOpen: (_) {},
              directReading: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('雪中悍刀行'), findsWidgets);
        expect(find.text('1 / 3'), findsOneWidget);
        expect(find.textContaining('FQ-'), findsNothing);
        expect(find.textContaining('SQ-'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders wide info panel with ValueKey(archive-shelf-wide-open), 1 / 3 scrubber, and no FQ-/SQ- codes',
      (tester) async {
        final prevEink = einkModeNotifier.value;
        einkModeNotifier.value = false;
        addTearDown(() => einkModeNotifier.value = prevEink);

        tester.view.physicalSize = const Size(960, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapWithTheme(
            ArchiveFileCarousel(
              entries: sampleEntries(),
              onOpen: (_) {},
              directReading: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('archive-shelf-wide-title')),
          findsOneWidget,
        );
        expect(find.text('雪中悍刀行'), findsWidgets);
        expect(find.text('1 / 3'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('archive-shelf-wide-open')),
          findsOneWidget,
        );
        expect(find.textContaining('FQ-'), findsNothing);
        expect(find.textContaining('SQ-'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('ShellDock', () {
    testWidgets(
      'renders liquid-dock segments in light mode and calls onSelected(1) on tap',
      (tester) async {
        final prevEink = einkModeNotifier.value;
        einkModeNotifier.value = false;
        addTearDown(() => einkModeNotifier.value = prevEink);

        int? selected;
        await tester.pumpWidget(
          _wrapWithTheme(
            ShellDock(
              selectedIndex: 0,
              onSelected: (index) => selected = index,
              staticMaterial: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('liquid-dock')), findsOneWidget);
        expect(find.text('首页'), findsOneWidget);
        expect(find.text('书架'), findsOneWidget);
        expect(find.text('我的'), findsOneWidget);

        await tester.tap(find.text('书架'));
        await tester.pumpAndSettle();

        expect(selected, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders liquid-dock cleanly in e-ink mode without blur and handles tap',
      (tester) async {
        final prevEink = einkModeNotifier.value;
        einkModeNotifier.value = true;
        addTearDown(() => einkModeNotifier.value = prevEink);

        int? selected;
        await tester.pumpWidget(
          _wrapWithTheme(
            ShellDock(
              selectedIndex: 0,
              onSelected: (index) => selected = index,
              staticMaterial: false,
            ),
            einkMode: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('liquid-dock')), findsOneWidget);
        expect(find.text('首页'), findsOneWidget);
        expect(find.text('书架'), findsOneWidget);
        expect(find.text('我的'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('liquid-dock')),
            matching: find.byType(BackdropFilter),
          ),
          findsNothing,
        );

        await tester.tap(find.text('书架'));
        await tester.pumpAndSettle();

        expect(selected, 1);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
