// L12-voice-sheet: большой список голосов TTS не занимает весь экран
// простынёй чипсов (живой тест #928: Gemini 30, MiniMax English_*,
// Deepgram 239). В панели — выбранный голос и кнопка «Все голоса (N)»,
// шторка со списком всех голосов каталога и поиском по имени; выбор
// закрывает шторку и сохраняется тем же путём (AudioSelectionStore).
// Малые списки (<=6) остаются чипсами.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/model_config.dart';

Widget _host(List<String> voices) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AdaptiveChatInputBar(
          config: const TextModelConfig(
            supportsAttachments: true,
            supportsWebSearch: true,
          ),
          controller: TextEditingController(),
          modelType: ModelTypes.tts,
          audioCapabilities: AudioVoiceCapabilities(
            modelId: 'google/gemini-tts',
            voices: voices,
            requirement: AudioVoiceRequirement.required,
            formats: const <String>['pcm'],
            providerId: 'routerai',
          ),
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(AudioSelectionStore.reset);
  tearDown(AudioSelectionStore.reset);

  testWidgets('L12-VOICE-SHEET-T-BIG: 30 голосов — нет простыни чипсов, '
      'шторка открывается, поиск фильтрует, выбор сохраняется',
      (tester) async {
    final voices = <String>[
      'Zephyr', 'Puck', 'Charon', 'Kore', 'Fenrir',
      for (var i = 6; i <= 30; i++) 'Voice$i',
    ];
    AudioSelectionStore.voice = 'Charon';
    await tester.pumpWidget(_host(voices));
    await tester.pump();

    // L14: панель свёрнута — компактная строка с текущим голосом,
    // параметры раскрываются нажатием «Параметры».
    expect(find.text('Charon'), findsOneWidget);
    expect(find.text('Charon (30)'), findsNothing);
    expect(find.text('Параметры'), findsOneWidget);
    await tester.tap(find.text('Параметры'));
    await tester.pumpAndSettle();
    // Простыни нет: голоса вне выбранного не рендерятся чипсами.
    expect(find.text('Zephyr'), findsNothing);
    expect(find.text('Voice30'), findsNothing);
    // L13: ОДНА кнопка выбора голоса (текущий + счётчик), дубля
    // «Все голоса» нет.
    expect(find.text('Charon (30)'), findsOneWidget);
    expect(find.text('Все голоса (30)'), findsNothing);

    await tester.tap(find.text('Charon (30)'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('l12_voice_search')), findsOneWidget);
    expect(find.text('Zephyr'), findsOneWidget);

    // Поиск фильтрует по имени.
    await tester.enterText(
        find.byKey(const ValueKey('l12_voice_search')), 'fenr');
    await tester.pumpAndSettle();
    expect(find.text('Fenrir'), findsOneWidget);
    expect(find.text('Zephyr'), findsNothing);

    // Выбор закрывает шторку и сохраняется.
    await tester.tap(find.byKey(const ValueKey('l12_voice_option_Fenrir')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('l12_voice_search')), findsNothing);
    expect(AudioSelectionStore.voice, 'Fenrir');
    expect(find.text('Fenrir (30)'), findsOneWidget);
  });

  testWidgets('L12-VOICE-SHEET-T-SMALL: малый список остаётся чипсами',
      (tester) async {
    await tester.pumpWidget(_host(const <String>['eve', 'ara', 'rex']));
    await tester.pump();
    // L14: сначала свёрнуто, чипсы голосов — после «Параметры».
    expect(find.text('eve'), findsNothing);
    await tester.tap(find.text('Параметры'));
    await tester.pumpAndSettle();
    expect(find.text('eve'), findsOneWidget);
    expect(find.text('ara'), findsOneWidget);
    expect(find.textContaining('Выбрать голос'), findsNothing);
    await tester.tap(find.text('ara'));
    await tester.pump();
    expect(AudioSelectionStore.voice, 'ara');
  });
}
