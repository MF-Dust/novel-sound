// flutter test benchmark/recent_reading_test.dart -r expanded
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/widgets/mine/mine_recent_reading.dart';
import 'package:fqapp/widgets/shelf/shelf_cover_image.dart';

void main() {
  testWidgets('open 500 recent books', (tester) async {
    final history = List.generate(
      500,
      (i) => <String, dynamic>{
        'id': '$i',
        'title': 'Book $i',
        'kind': 'book',
        'cover': '',
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showMineRecentReadingSheet(context, history, (_) {}),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    final samples = <int>[];
    for (var i = 0; i < 6; i++) {
      await tester.tap(find.text('Open'));
      final timer = Stopwatch()..start();
      await tester.pump();
      await tester.pumpAndSettle();
      timer.stop();
      if (i > 0) samples.add(timer.elapsedMicroseconds);
      final covers = find.byType(ShelfCoverImage, skipOffstage: false);
      if (i == 0) debugPrint('mounted covers: ${covers.evaluate().length}');
      expect(find.text('Book 0'), findsWidgets);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
    }
    samples.sort();
    debugPrint('median open: ${samples[2]} us');
  });
}
