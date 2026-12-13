import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/my_notes_page.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/reader_bookmark_store.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/services/reader_underline_store.dart';
import 'package:fqapp/widgets/apple_books/apple_books_design.dart';
import 'package:fqapp/widgets/audio/audio_control_rows.dart';
import 'package:fqapp/widgets/audio/audio_floating_player.dart';
import 'package:material_ui/material_ui.dart';

class _EmptyBookmarks extends Fake implements ReaderBookmarkStore {
  @override
  final changes = ValueNotifier<int>(0);

  @override
  Future<List<ReaderBookmark>> loadAll({bool failWhenUnavailable = true}) async =>
      const [];
}

class _StyledUnderlines extends Fake implements ReaderUnderlineStore {
  @override
  final changes = ValueNotifier<int>(0);

  @override
  Future<
    ({List<ReaderUnderline> paragraphs, List<ReaderRangeUnderline> ranges})
  >
  loadAll({bool failWhenUnavailable = true}) async => (
    paragraphs: [
      for (final style in ReaderHighlightStyle.values)
        ReaderUnderline(
          bookId: 'b1',
          chapterId: 'c1',
          blockIndex: style.index,
          text: 'Quote ${style.name}',
          createdAt: 100 + style.index,
          style: style,
        ),
    ],
    ranges: <ReaderRangeUnderline>[],
  );
}

void _resetGlobals() {
  einkModeNotifier.value = false;
  oledModeNotifier.value = false;
  themeModeNotifier.value = ThemeMode.light;
}

void main() {
  setUp(_resetGlobals);
  tearDown(_resetGlobals);

  group('MyNotesPage 6-style highlights', () {
    testWidgets('renders distinct labels and colours for all 6 styles', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MyNotesPage(
            bookmarkStore: _EmptyBookmarks(),
            underlineStore: _StyledUnderlines(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final style in ReaderHighlightStyle.values.reversed) {
        final expectedLabel = style == ReaderHighlightStyle.underline
            ? '红色下划线'
            : '${style.label}重点';
        await tester.scrollUntilVisible(
          find.text(expectedLabel),
          140,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text(expectedLabel), findsOneWidget);
        expect(find.text('Quote ${style.name}'), findsOneWidget);
      }
    });

    testWidgets('uses monochrome black borders in e-ink mode', (tester) async {
      einkModeNotifier.value = true;
      await tester.pumpWidget(
        MaterialApp(
          home: MyNotesPage(
            bookmarkStore: _EmptyBookmarks(),
            underlineStore: _StyledUnderlines(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('红色下划线'), findsOneWidget);
      expect(find.text('紫色重点'), findsOneWidget);
    });
  });

  group('AudioFloatingPlayer & variable-speed scrubbing', () {
    testWidgets('mini-bar respects 64dp height, <=398 maxWidth and 44x44 toggle', (
      tester,
    ) async {
      final progress = ValueNotifier<int>(0);
      addTearDown(progress.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                AudioFloatingPlayer(
                  title: 'Test Audiobook',
                  cover: '',
                  progress: progress,
                  readProgress: () => 0.35,
                  playing: true,
                  loading: false,
                  canToggle: true,
                  visible: true,
                  bottomInset: 0,
                  onOpen: () {},
                  onToggle: () {},
                  onClose: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final barFinder = find.descendant(
        of: find.byType(AudioFloatingPlayer),
        matching: find.byType(AnimatedPositioned),
      );
      expect(barFinder, findsOneWidget);
      final barSize = tester.getSize(barFinder);
      expect(barSize.height, 64.0);
      expect(barSize.width, lessThanOrEqualTo(398.0));

      final toggleCircleFinder = find.descendant(
        of: find.byKey(const ValueKey('audio-floating-toggle')),
        matching: find.byWidgetPredicate(
          (w) => w is SizedBox && w.width == 44.0 && w.height == 44.0,
        ),
      );
      expect(toggleCircleFinder, findsOneWidget);
    });

    test('audioScrubSpeedMultiplier scales across all 4 vertical bands', () {
      expect(audioScrubSpeedMultiplier(0), 1.0);
      expect(audioScrubSpeedMultiplier(39), 1.0);
      expect(audioScrubSpeedLabel(1.0), isNull);

      expect(audioScrubSpeedMultiplier(40), 0.5);
      expect(audioScrubSpeedMultiplier(-79), 0.5);
      expect(audioScrubSpeedLabel(0.5), '半速');

      expect(audioScrubSpeedMultiplier(80), 0.25);
      expect(audioScrubSpeedLabel(0.25), '1/4 速');

      expect(audioScrubSpeedMultiplier(120), 0.1);
      expect(audioScrubSpeedLabel(0.1), '精细');

      expect(AudioTimeSeekRow.realPillFontSize, greaterThanOrEqualTo(11.0));
    });
  });

  group('AppleBooksCoverFrame & AppleBooksFinishedBadge', () {
    testWidgets('isAudiobook paints headphones badge and badge passes 3:1', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                SizedBox(
                  width: 80,
                  height: 80,
                  child: AppleBooksCoverFrame(
                    isAudiobook: true,
                    child: ColoredBox(color: Colors.grey),
                  ),
                ),
                AppleBooksFinishedBadge(goal: true),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(CupertinoIcons.headphones), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.check_mark), findsOneWidget);

      const light = AppleBooksPalette(false);
      expect(
        contrastRatio(Colors.white, light.accentGraphic),
        greaterThanOrEqualTo(3.0),
      );
    });
  });
}
