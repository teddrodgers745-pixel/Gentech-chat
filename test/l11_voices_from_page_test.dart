// L11-voices-from-page: голоса TTS RouterAI со страницы модели.
//
// Приёмка:
//  - L11-VOICE-T-PARSE: HTML с «Доступные значения: Zephyr, Puck, Kore.»
//    парсится в [Zephyr, Puck, Kore] в исходном порядке; строка
//    response_format («mp3, pcm») не подменяет голоса;
//  - L11-VOICE-T-CHIPS: TTS RouterAI без голосов каталога → панель
//    подтягивает голоса со страницы модели, показывает чипы, тап
//    выбирает голос (ручной ввод не обязателен);
//  - L11-VOICE-T-OFFLINE: страница недоступна, кэша нет → честный
//    ручной ввод ID, без краша и без выдуманных голосов;
//  - L11-VOICE-T-CACHE: голоса из SharedPreferences (после сброса
//    памяти) показываются чипами офлайн; сетевой сбой при обновлении
//    не стирает прежний кэш.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/generation/routerai_voice_page_service.dart';
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/model_config.dart';

String _pageHtml(String voices) =>
    '<html><body><table>'
    '<tr><td>voice</td><td>array</td><td>—</td>'
    '<td>Голос синтеза речи. Доступные значения: $voices.</td></tr>'
    '</table></body></html>';

AudioVoiceCapabilities _routerAiTtsCaps(String modelId) {
  return AudioVoiceCapabilities(
    modelId: modelId,
    requirement: AudioVoiceRequirement.required,
    formats: const <String>['pcm'],
    docsUrl:
        'https://routerai.ru/docs/guides/overview/multimodal/text-to-speech',
    providerId: 'routerai',
  );
}

Widget _composerHost(AudioVoiceCapabilities caps) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AdaptiveChatInputBar(
          config: const TextModelConfig(
            supportsAttachments: true,
            supportsWebSearch: true,
          ),
          modelType: ModelTypes.tts,
          audioCapabilities: caps,
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // google_fonts в виджет-тестах не должен ходить в сеть (как в L10).
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    RouterAiVoicePageService.clearMemoryCache();
    RouterAiVoicePageService.baseUrl =
        RouterAiVoicePageService.defaultBaseUrl;
    RouterAiVoicePageService.clientFactory = null;
    AudioSelectionStore.reset();
  });

  tearDown(() {
    RouterAiVoicePageService.clearMemoryCache();
    RouterAiVoicePageService.baseUrl =
        RouterAiVoicePageService.defaultBaseUrl;
    RouterAiVoicePageService.clientFactory = null;
    AudioSelectionStore.reset();
  });

  test(
      'L11-VOICE-T-PARSE: HTML со строкой voice «Доступные значения: '
      'Zephyr, Puck, Kore.» даёт голоса в исходном порядке', () {
    final html = '<html><body><table>'
        '<tr><td>response_format</td>'
        '<td>Формат ответа. Доступные значения: mp3, pcm.</td></tr>'
        '<tr><td>voice</td><td>array</td><td>—</td>'
        '<td>Голос синтеза речи. Доступные значения: '
        'Zephyr, Puck, Kore.</td></tr>'
        '</table></body></html>';

    expect(
      RouterAiVoicePageService.parseVoicesFromHtml(html),
      <String>['Zephyr', 'Puck', 'Kore'],
    );
    expect(
      RouterAiVoicePageService.parseVoicesFromHtml(
        '<p>Доступные значения: Zephyr, Puck, Kore.</p>',
      ),
      <String>['Zephyr', 'Puck', 'Kore'],
    );
  });

  testWidgets(
      'L11-VOICE-T-CHIPS: TTS RouterAI без голосов каталога — голоса '
      'со страницы показываются чипами и тап выбирает голос',
      (tester) async {
    const modelId = 'google/gemini-3.1-flash-tts-preview';
    final caps = _routerAiTtsCaps(modelId);
    expect(caps.voices, isEmpty);

    Uri? requested;
    RouterAiVoicePageService.clientFactory = () => MockClient(
          (request) async {
            requested = request.url;
            return http.Response(
              _pageHtml('Zephyr, Puck, Kore'),
              200,
              headers: const <String, String>{
                'content-type': 'text/html; charset=utf-8',
              },
            );
          },
        );

    await tester.pumpWidget(_composerHost(caps));
    await tester.pumpAndSettle();

    expect(requested, isNotNull);
    expect(
      requested.toString(),
      'https://routerai.ru/models/google/gemini-3.1-flash-tts-preview',
    );
    // L14: параметры озвучки раскрываются нажатием.
    await tester.tap(find.text('Выбрать голос'));
    await tester.pumpAndSettle();
    expect(find.text('Zephyr'), findsOneWidget);
    expect(find.text('Puck'), findsOneWidget);
    expect(find.text('Kore'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('l10_voice_id_input')),
      findsNothing,
    );

    await tester.tap(find.text('Puck'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(AudioSelectionStore.voice, 'Puck');

    final params = caps.requestParameters(
      voice: AudioSelectionStore.voice,
      format: 'pcm',
    );
    expect(params['voice'], 'Puck');
    expect(params['voice_contract'], 'required');
  });

  testWidgets(
      'L11-VOICE-T-OFFLINE: страница недоступна и кэша нет — честный '
      'ручной ввод ID, без краша и выдуманных голосов',
      (tester) async {
    final caps = _routerAiTtsCaps('google/gemini-offline-tts-preview');
    RouterAiVoicePageService.clientFactory = () => MockClient(
          (_) async {
            throw const SocketException('offline');
          },
        );

    await tester.pumpWidget(_composerHost(caps));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final input = find.byKey(const ValueKey('l10_voice_id_input'));
    expect(input, findsOneWidget);
    expect(find.textContaining('ID голоса'), findsWidgets);
    expect(find.text('Zephyr'), findsNothing);
    expect(find.text('Puck'), findsNothing);
    expect(find.text('Kore'), findsNothing);

    await tester.enterText(input, 'manual-voice-id');
    await tester.pump();
    expect(AudioSelectionStore.voice, 'manual-voice-id');
  });

  testWidgets(
      'L11-VOICE-T-CACHE: голоса из SharedPreferences показываются '
      'чипами офлайн после сброса памяти', (tester) async {
    const modelId = 'google/gemini-cache-tts-preview';
    final caps = _routerAiTtsCaps(modelId);
    var networkCalls = 0;
    RouterAiVoicePageService.clientFactory = () => MockClient(
          (_) async {
            networkCalls++;
            return http.Response(
              _pageHtml('Zephyr, Puck, Kore'),
              200,
              headers: const <String, String>{
                'content-type': 'text/html; charset=utf-8',
              },
            );
          },
        );

    await tester.pumpWidget(_composerHost(caps));
    await tester.pumpAndSettle();
    // L14: параметры озвучки раскрываются нажатием.
    await tester.tap(find.text('Выбрать голос'));
    await tester.pumpAndSettle();
    expect(find.text('Puck'), findsOneWidget);
    expect(networkCalls, 1);

    // Имитируем перезапуск приложения и офлайн: память очищена,
    // сеть бросает ошибку, а SharedPreferences сохранил кэш.
    RouterAiVoicePageService.clearMemoryCache();
    RouterAiVoicePageService.clientFactory = () => MockClient(
          (_) async {
            networkCalls++;
            throw const SocketException('offline');
          },
        );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(_composerHost(caps));
    await tester.pumpAndSettle();

    // L14: параметры озвучки раскрываются нажатием.
    await tester.tap(find.text('Выбрать голос'));
    await tester.pumpAndSettle();
    expect(networkCalls, 1);
    expect(find.text('Zephyr'), findsOneWidget);
    expect(find.text('Puck'), findsOneWidget);
    expect(find.text('Kore'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('l10_voice_id_input')),
      findsNothing,
    );
  });

  test(
      'L11-VOICE-T-CACHE-SERVICE: кэш переживает сброс памяти, а '
      'сетевой сбой при обновлении не стирает прежние голоса', () async {
    const modelId = 'google/gemini-cache-service-tts-preview';
    var networkCalls = 0;
    RouterAiVoicePageService.clientFactory = () => MockClient(
          (_) async {
            networkCalls++;
            return http.Response(
              _pageHtml('Zephyr, Puck, Kore'),
              200,
              headers: const <String, String>{
                'content-type': 'text/html; charset=utf-8',
              },
            );
          },
        );

    final first = await RouterAiVoicePageService.voicesForModel(modelId);
    expect(first, <String>['Zephyr', 'Puck', 'Kore']);
    expect(networkCalls, 1);

    RouterAiVoicePageService.clearMemoryCache();
    RouterAiVoicePageService.clientFactory = () => MockClient(
          (_) async {
            networkCalls++;
            throw const SocketException('offline');
          },
        );

    final cached = await RouterAiVoicePageService.voicesForModel(modelId);
    expect(cached, <String>['Zephyr', 'Puck', 'Kore']);
    expect(networkCalls, 1);

    final afterFailedRefresh = await RouterAiVoicePageService.voicesForModel(
      modelId,
      forceRefresh: true,
    );
    expect(afterFailedRefresh, <String>['Zephyr', 'Puck', 'Kore']);
    expect(networkCalls, 2);

    RouterAiVoicePageService.clearMemoryCache();
    final stillCached =
        await RouterAiVoicePageService.voicesForModel(modelId);
    expect(stillCached, <String>['Zephyr', 'Puck', 'Kore']);
    expect(networkCalls, 2);
  });
}
