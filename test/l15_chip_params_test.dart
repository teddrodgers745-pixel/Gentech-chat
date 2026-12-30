// L15: фиксы по скриншоту #939.
// - Пустой экран: подсказки про пальцы нет; сетка стартеров L15
//   заменена четырьмя действиями главной в L67 (см. тест ниже).
// - Параметры медиа: тап по чипсу открывает варианты только этого
//   параметра, выбор сворачивает обратно.
// - Озвучка: чипс формата открывает только форматы, чипс голоса —
//   только голоса.
// ignore_for_file: avoid_relative_lib_imports

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/generation/active_model_controller.dart';
import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/models/active_model_capabilities.dart';
import '../lib/core/models/param_spec.dart';
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/model_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    AudioSelectionStore.reset();
    ActiveModelController.updateSelectedMediaParams(clearNulls: true);
  });
  tearDown(AudioSelectionStore.reset);

  test('L15-EMPTY-STARTERS: главная — четыре действия, без подсказки', () {
    // L67-first-launch: стартеры-подстановки L15 заменены четырьмя
    // равными действиями главной (решение Tedd 2026-12-28); прежних
    // подписей на пустом экране больше нет.
    final src = File('lib/screens/chat_screen.dart').readAsStringSync();
    final actions =
        File('lib/widgets/home_actions.dart').readAsStringSync();
    expect(src.contains('Сведите или разведите два пальца'), isFalse);
    for (final label in <String>[
      'Объясни простыми словами',
      'Напиши письмо',
      'Составь план',
      'Придумай идеи',
    ]) {
      expect(src.contains(label), isFalse, reason: label);
    }
    for (final label in <String>[
      'Исследовать тему',
      'Разобрать документ',
      'Создать PDF',
      'Написать текст',
    ]) {
      expect(actions.contains(label), isTrue, reason: label);
    }
    expect(src.contains('HomeActions('), isTrue);
  });

  testWidgets(
      'L15-MEDIA-CHIP: чипс открывает варианты только своего параметра',
      (tester) async {
    final caps = ActiveModelCapabilities(
      kind: ActiveModelKind.video,
      modelId: 'polza/l15-video',
      normalizedId: 'polza/l15-video',
      params: ModelParameters(
        aspectRatios: const <String>['16:9', '9:16'],
        durations: DurationRange(discrete: const <int>[3, 5, 10]),
        resolutions: const <String>['720p', '1080p'],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: AdaptiveChatInputBar(
              config: const TextModelConfig(),
              capabilities: caps,
              modelType: ModelTypes.video,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Свёрнуто: только текущие значения.
    expect(find.text('16:9'), findsOneWidget);
    expect(find.text('9:16'), findsNothing);
    expect(find.text('1080p'), findsNothing);

    // Тап по пропорциям — только пропорции.
    await tester.tap(find.byKey(const ValueKey('l15_param_ratio')));
    await tester.pumpAndSettle();
    expect(find.text('9:16'), findsOneWidget);
    expect(find.text('10с'), findsNothing);
    expect(find.text('1080p'), findsNothing);

    // Выбор сворачивает обратно.
    await tester.tap(find.text('9:16'));
    await tester.pumpAndSettle();
    expect(find.text('9:16'), findsOneWidget);
    expect(find.text('16:9'), findsNothing);
    expect(ActiveModelController.selectedAspectRatio, '9:16');

    // Тап по длительности — только длительности.
    await tester.tap(find.byKey(const ValueKey('l15_param_duration')));
    await tester.pumpAndSettle();
    expect(find.text('10с'), findsOneWidget);
    expect(find.text('1080p'), findsNothing);
    await tester.tap(find.text('10с'));
    await tester.pumpAndSettle();
    expect(ActiveModelController.selectedDuration, 10);
  });

  testWidgets('L15-TTS-CHIP: формат и голос открываются по отдельности',
      (tester) async {
    AudioSelectionStore.voice = 'nova';
    AudioSelectionStore.responseFormat = 'mp3';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AdaptiveChatInputBar(
              config: const TextModelConfig(),
              controller: TextEditingController(),
              modelType: ModelTypes.tts,
              audioCapabilities: const AudioVoiceCapabilities(
                modelId: 'openai/tts-1',
                voices: <String>['alloy', 'nova', 'sage'],
                requirement: AudioVoiceRequirement.required,
                formats: <String>['mp3', 'opus', 'wav'],
                languages: <String>['en', 'ru'],
                providerId: 'polza',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Тап по формату — только форматы, голосов-вариантов нет.
    await tester.tap(find.text('MP3'));
    await tester.pumpAndSettle();
    expect(find.text('OPUS'), findsOneWidget);
    expect(find.text('alloy'), findsNothing);
    await tester.tap(find.text('OPUS'));
    await tester.pumpAndSettle();
    expect(AudioSelectionStore.responseFormat, 'opus');
    expect(find.text('WAV'), findsNothing);

    // Тап по голосу — только голоса, форматов-вариантов нет.
    await tester.tap(find.text('nova'));
    await tester.pumpAndSettle();
    expect(find.text('alloy'), findsOneWidget);
    expect(find.text('WAV'), findsNothing);
    await tester.tap(find.text('sage'));
    await tester.pumpAndSettle();
    expect(AudioSelectionStore.voice, 'sage');
  });
}
