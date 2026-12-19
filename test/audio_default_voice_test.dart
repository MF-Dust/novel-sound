import 'package:flutter_lucide/flutter_lucide.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/audio_extra.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/pages/settings_page.dart';
import 'package:fqapp/services/audio_tone_catalog.dart';
import 'package:fqapp/widgets/audio/default_voice_sheet.dart';
import 'package:fqapp/widgets/audio/voice_option_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    AudioToneCatalog.instance.resetForTest();
  });

  tearDown(() {
    AudioPreferences.instance.resetForTest();
    AudioToneCatalog.instance.resetForTest();
  });

  group('DefaultVoicePreference', () {
    test('labels and legacy enum migration map to concrete tone ids', () {
      expect(const DefaultVoicePreference.automatic().label, '自动');
      expect(
        const DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音').label,
        '甜美少女音',
      );
      expect(const DefaultVoicePreference.tone(toneId: '1').label, '音色 1');

      const expected = {
        DefaultListeningVoice.automatic: ('', ''),
        DefaultListeningVoice.dialogueUpgraded: ('96', '多角色对话升级版'),
        DefaultListeningVoice.dialogueClassic: ('57', '多角色对话经典版'),
        DefaultListeningVoice.matureUpgraded: ('74', '成熟大叔升级版'),
        DefaultListeningVoice.matureClassic: ('64', '成熟大叔'),
      };
      for (final entry in expected.entries) {
        final migrated = DefaultVoicePreference.fromLegacy(entry.key);
        expect(migrated.normalizedToneId, entry.value.$1);
        expect(migrated.normalizedTitle, entry.value.$2);
      }
    });

    test('decode round-trips versioned JSON and tolerates corrupt input', () {
      const tone = DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音');
      expect(DefaultVoicePreference.decode(tone.toStorageValue()), tone);
      expect(
        DefaultVoicePreference.decode(
          const DefaultVoicePreference.automatic().toStorageValue(),
        ),
        const DefaultVoicePreference.automatic(),
      );
      expect(
        DefaultVoicePreference.decode('{"v":1,"mode":"tone","id":"  "}'),
        const DefaultVoicePreference.automatic(),
      );
      expect(
        DefaultVoicePreference.decode('{"v":1,"mode":"other","id":"1"}'),
        const DefaultVoicePreference.automatic(),
      );
      expect(
        DefaultVoicePreference.decode('{not-json'),
        const DefaultVoicePreference.automatic(),
      );
      expect(
        DefaultVoicePreference.decode('matureClassic'),
        const DefaultVoicePreference.tone(toneId: '64', title: '成熟大叔'),
      );
      expect(DefaultVoicePreference.decode(42), isA<DefaultVoicePreference>());
      expect(
        DefaultVoicePreference.isLegacyStoredValue('matureUpgraded'),
        isTrue,
      );
      expect(
        DefaultVoicePreference.isLegacyStoredValue(tone.toStorageValue()),
        isFalse,
      );
      expect(DefaultVoicePreference.isLegacyStoredValue(42), isFalse);
    });
  });

  group('AudioToneSet.listeningTones', () {
    test('a concrete default tone outside the legacy groups ranks first', () {
      const tones = AudioToneSet(
        ttsTones: [
          AudioTone(id: '96', title: '多角色对话升级版', isMultiTone: true),
          AudioTone(id: '1', title: '甜美少女音'),
          AudioTone(id: '74', title: '成熟大叔音升级版'),
          AudioTone(id: '5', title: '开朗青年音'),
        ],
      );
      final ids = tones
          .listeningTones(
            const DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音'),
          )
          .map((tone) => tone.id);
      expect(ids, ['1', '96', '74']);
    });

    test('a missing concrete default tone falls back without inventing id', () {
      const tones = AudioToneSet(
        ttsTones: [
          AudioTone(id: '96', title: '多角色对话升级版', isMultiTone: true),
          AudioTone(id: '5', title: '开朗青年音'),
          AudioTone(id: '74', title: '成熟大叔音升级版'),
        ],
      );
      final ids = tones
          .listeningTones(
            const DefaultVoicePreference.tone(toneId: '6', title: '温柔淑女音'),
          )
          .map((tone) => tone.id);
      expect(ids, ['96', '74']);
    });

    test('a legacy enum preference is still accepted', () {
      const tones = AudioToneSet(
        ttsTones: [
          AudioTone(id: '96', title: '多角色对话升级版', isMultiTone: true),
          AudioTone(id: '64', title: '成熟大叔音'),
          AudioTone(id: '74', title: '成熟大叔音升级版'),
        ],
      );
      final ids = tones
          .listeningTones(DefaultListeningVoice.matureClassic)
          .map((tone) => tone.id);
      expect(ids, ['64', '96', '74']);
    });
  });

  group('AudioToneCatalog', () {
    test('fresh catalog exposes the known voice family offline', () async {
      final catalog = AudioToneCatalog.instance;
      await catalog.load();
      expect(
        catalog.tones.value.map((tone) => tone.id),
        containsAll(['96', '74', '64', '1', '5', '2', '6']),
      );
      final sweet = catalog.tones.value.singleWhere((tone) => tone.id == '1');
      expect(sweet.title, '甜美少女音');
      expect(sweet.description, '感染力');
      expect(catalog.tones.value.any((tone) => tone.id == '0'), isFalse);
      expect(catalog.tones.value, hasLength(12));
    });

    test('recorded book tones refresh metadata and persist locally', () async {
      final catalog = AudioToneCatalog.instance;
      await catalog.recordTones(const [
        AudioTone(
          id: '96',
          title: '升级版',
          description: '自然流畅',
          badge: '升级',
          isMultiTone: true,
        ),
        AudioTone(id: '1', title: '甜美少女音'),
        AudioTone(id: '999', title: '新音色'),
        AudioTone(id: '0', title: '默认音色'),
        AudioTone(id: '', title: '无效音色'),
      ]);
      expect(catalog.tones.value.take(4).map((tone) => tone.id), [
        '96',
        '1',
        '999',
        '85',
      ]);
      expect(catalog.tones.value.first.title, '升级版');
      expect(catalog.tones.value.first.badge, '升级');
      expect(catalog.tones.value.first.isMultiTone, isTrue);
      expect(catalog.tones.value.any((tone) => tone.id == '0'), isFalse);
      expect(catalog.tones.value.any((tone) => tone.id.isEmpty), isFalse);

      final storage = await SharedPreferences.getInstance();
      expect(storage.getString(AudioToneCatalog.storageKey), isNotNull);

      catalog.resetForTest();
      expect(catalog.tones.value.first.id, '85');
      await catalog.load();
      expect(catalog.tones.value.take(3).map((tone) => tone.id), [
        '96',
        '1',
        '999',
      ]);
      expect(catalog.tones.value.first.title, '升级版');
      expect(
        catalog.tones.value.singleWhere((tone) => tone.id == '74').title,
        '成熟大叔音升级版',
      );
    });

    test('corrupt cache keeps the built-in offline catalog usable', () async {
      SharedPreferences.setMockInitialValues({
        AudioToneCatalog.storageKey: '{not-json',
      });
      final catalog = AudioToneCatalog.instance;
      await catalog.load();
      expect(catalog.tones.value.any((tone) => tone.id == '1'), isTrue);
      expect(catalog.tones.value, hasLength(12));
      expect(catalog.tones.value.first.id, '85');
    });
  });

  group('AudioPreferences default voice persistence', () {
    test(
      'a concrete default voice persists by id with a title cache',
      () async {
        final prefs = AudioPreferences.instance;
        await prefs.setDefaultVoice(
          const DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音'),
        );
        const expected = DefaultVoicePreference.tone(
          toneId: '1',
          title: '甜美少女音',
        );
        expect(prefs.defaultVoice.value, expected);
        final storage = await SharedPreferences.getInstance();
        final saved = storage.getString('audio_default_listening_voice')!;
        expect(saved, contains('"mode":"tone"'));
        expect(saved, contains('"id":"1"'));
        expect(saved, contains('"title":"甜美少女音"'));

        prefs.resetForTest();
        expect(
          prefs.defaultVoice.value,
          const DefaultVoicePreference.automatic(),
        );
        await prefs.load();
        expect(prefs.defaultVoice.value, expected);
      },
    );

    test(
      'legacy enum voice values migrate to concrete tone preferences',
      () async {
        const legacy = {
          DefaultListeningVoice.automatic: (id: '', title: ''),
          DefaultListeningVoice.dialogueUpgraded: (id: '96', title: '多角色对话升级版'),
          DefaultListeningVoice.dialogueClassic: (id: '57', title: '多角色对话经典版'),
          DefaultListeningVoice.matureUpgraded: (id: '74', title: '成熟大叔升级版'),
          DefaultListeningVoice.matureClassic: (id: '64', title: '成熟大叔'),
        };
        for (final entry in legacy.entries) {
          SharedPreferences.setMockInitialValues({
            'audio_default_listening_voice': entry.key.name,
          });
          final prefs = AudioPreferences.instance;
          prefs.resetForTest();
          await prefs.load();
          final expected = entry.value.id.isEmpty
              ? const DefaultVoicePreference.automatic()
              : DefaultVoicePreference.tone(
                  toneId: entry.value.id,
                  title: entry.value.title,
                );
          expect(prefs.defaultVoice.value, expected, reason: entry.key.name);
          final storage = await SharedPreferences.getInstance();
          expect(
            storage.getString('audio_default_listening_voice'),
            expected.toStorageValue(),
            reason: '旧枚举名应迁移写回新格式：${entry.key.name}',
          );
        }
      },
    );

    test(
      'corrupt or wrong-type values do not abort loading other preferences',
      () async {
        SharedPreferences.setMockInitialValues({
          'audio_default_listening_voice': 42,
          'audio_background_playback_enabled': false,
          'audio_rate_engine': 'wsola',
          'audio_rate_locked': true,
          'audio_sleep_at_chapter_end': true,
          'audio_listen_engine': 'system',
        });
        final prefs = AudioPreferences.instance;
        await prefs.load();
        expect(
          prefs.defaultVoice.value,
          const DefaultVoicePreference.automatic(),
        );
        expect(prefs.backgroundPlayback.value, false);
        expect(prefs.rateEngine.value, AudioRateEngine.wsola);
        expect(prefs.rateLocked, true);
        expect(prefs.sleepAtChapterEnd, true);
        expect(prefs.listenEngine.value, ListenEngine.system);

        SharedPreferences.setMockInitialValues({
          'audio_default_listening_voice': false,
          'audio_background_playback_enabled': 'yes',
          'audio_rate_engine': 5,
          'audio_rate_locked': 'true',
          'audio_sleep_at_chapter_end': 1,
          'audio_listen_engine': 7,
        });
        prefs.resetForTest();
        await prefs.load();
        expect(
          prefs.defaultVoice.value,
          const DefaultVoicePreference.automatic(),
        );
        expect(prefs.backgroundPlayback.value, true);
        expect(prefs.rateEngine.value, AudioRateEngine.builtIn);
        expect(prefs.rateLocked, false);
        expect(prefs.sleepAtChapterEnd, false);
        expect(prefs.listenEngine.value, ListenEngine.smart);
      },
    );
  });

  group('default voice picker UI', () {
    testWidgets('body groups voices and keeps a saved tone missing offline', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final selected = const DefaultVoicePreference.tone(
        toneId: '999',
        title: '旧版音色',
      );
      DefaultVoicePreference? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: DefaultVoicePickerBody(
                selected: selected,
                catalog: AudioToneCatalog.instance.tones.value,
                onSelect: (preference) => picked = preference,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('default_voice_automatic')), findsOneWidget);
      expect(find.text('多角色对话'), findsWidgets);
      expect(find.text('单人音色'), findsOneWidget);
      for (final label in ['甜美少女音', '开朗青年音', '清亮青叔音', '温柔淑女音']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.text('旧版音色'), findsOneWidget);
      expect(find.text('已保存'), findsOneWidget);
      expect(find.text('本地暂无音色详情，不可用时自动回退'), findsOneWidget);
      expect(
        find.byKey(const Key('default_voice_fallback_hint')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('default_voice_option_999')),
          matching: find.byIcon(LucideIcons.check),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('default_voice_automatic')));
      expect(picked?.isAutomatic, isTrue);

      picked = null;
      final sweet = find.byKey(const ValueKey('default_voice_option_1'));
      await tester.ensureVisible(sweet);
      await tester.pumpAndSettle();
      await tester.tap(sweet);
      expect(
        picked,
        const DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音'),
      );
    });

    testWidgets('picker sheet returns the chosen concrete voice', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      DefaultVoicePreference? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showDefaultVoicePicker(context: context);
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('default_voice_picker')), findsOneWidget);

      final sweet = find.byKey(const ValueKey('default_voice_option_1'));
      await tester.ensureVisible(sweet);
      await tester.pumpAndSettle();
      await tester.tap(sweet);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('default_voice_picker')), findsNothing);
      expect(
        result,
        const DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音'),
      );
    });

    testWidgets('voice grid collapses to one column at large text scales', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const voices = [
        VoiceOption(id: '1', title: '甜美少女音', description: '感染力'),
        VoiceOption(id: '5', title: '开朗青年音', description: '轻快'),
      ];
      Widget build(TextScaler scaler, double width) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: scaler),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: VoiceOptionGrid(
                  voices: voices,
                  selectedId: '1',
                  onSelect: (_) {},
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(build(const TextScaler.linear(1.5), 260));
      await tester.pumpAndSettle();
      final leftLarge = tester.getTopLeft(
        find.byKey(const ValueKey('voice_option_1')),
      );
      final rightLarge = tester.getTopLeft(
        find.byKey(const ValueKey('voice_option_5')),
      );
      expect(leftLarge.dx, rightLarge.dx);
      expect(rightLarge.dy, greaterThan(leftLarge.dy));

      await tester.pumpWidget(build(TextScaler.noScaling, 360));
      await tester.pumpAndSettle();
      final leftNormal = tester.getTopLeft(
        find.byKey(const ValueKey('voice_option_1')),
      );
      final rightNormal = tester.getTopLeft(
        find.byKey(const ValueKey('voice_option_5')),
      );
      expect(leftNormal.dy, rightNormal.dy);
      expect(rightNormal.dx, greaterThan(leftNormal.dx));
    });

    testWidgets('settings default voice row saves the picked voice', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('听书'));
      await tester.pumpAndSettle();
      expect(find.text('默认音色'), findsOneWidget);

      await tester.tap(find.text('默认音色'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('default_voice_picker')), findsOneWidget);

      final sweet = find.byKey(const ValueKey('default_voice_option_1'));
      await tester.ensureVisible(sweet);
      await tester.pumpAndSettle();
      await tester.tap(sweet);
      await tester.pumpAndSettle();

      const expected = DefaultVoicePreference.tone(toneId: '1', title: '甜美少女音');
      expect(AudioPreferences.instance.defaultVoice.value, expected);
      final storage = await SharedPreferences.getInstance();
      expect(
        storage.getString('audio_default_listening_voice'),
        expected.toStorageValue(),
      );
      expect(find.text('甜美少女音'), findsOneWidget);
    });
  });
}
