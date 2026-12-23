// L14: фиксы по скриншотам живого теста #936.
// - Предупреждения о русском языке в озвучке нет ни в каком случае.
// - Параметры озвучки свёрнуты в компактную строку, раскрываются
//   нажатием «Параметры» (голос/форматы из каталога).
// - Источники поиска свёрнуты в чип «Источники · N».
// - Лимит поисков Polza задан параметром max_uses инструмента.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';
import '../lib/core/generation/model_type_override_store.dart'
    show ModelTypes;
import '../lib/core/models/message_part.dart';
import '../lib/core/search/search_strategy.dart';
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/chat_message.dart';
import '../lib/models/model_config.dart';
import '../lib/services/chat_service.dart';
import '../lib/widgets/message_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(AudioSelectionStore.reset);
  tearDown(AudioSelectionStore.reset);

  testWidgets(
      'L14-TTS-COLLAPSED: строка «Озвучка · голос · формат», форматы '
      'после раскрытия, предупреждения о русском нет', (tester) async {
    AudioSelectionStore.voice = 'nova';
    AudioSelectionStore.responseFormat = 'mp3';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AdaptiveChatInputBar(
              config: const TextModelConfig(
                supportsAttachments: true,
                supportsWebSearch: true,
              ),
              controller: TextEditingController(),
              modelType: ModelTypes.tts,
              audioCapabilities: const AudioVoiceCapabilities(
                modelId: 'openai/tts-1',
                voices: <String>[
                  'alloy', 'ash', 'coral', 'echo', 'fable',
                  'onyx', 'nova', 'sage', 'shimmer',
                ],
                requirement: AudioVoiceRequirement.required,
                formats: <String>[
                  'mp3', 'opus', 'aac', 'flac', 'wav', 'pcm',
                ],
                languages: <String>['en'],
                providerId: 'polza',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Свёрнуто: текущий голос и формат видны, остальные форматы нет.
    expect(find.text('Озвучка'), findsOneWidget);
    expect(find.text('nova'), findsOneWidget);
    expect(find.text('MP3'), findsOneWidget);
    expect(find.text('OPUS'), findsNothing);
    expect(find.text('PCM'), findsNothing);
    // Предупреждения о русском нет даже при language_code без ru.
    expect(find.textContaining('Русский язык'), findsNothing);
    expect(find.textContaining('не поддерживается'), findsNothing);

    await tester.tap(find.text('Параметры'));
    await tester.pumpAndSettle();
    // Раскрыто: все каталожные форматы, wav и pcm — разные чипсы.
    expect(find.text('OPUS'), findsOneWidget);
    expect(find.text('WAV'), findsOneWidget);
    expect(find.text('PCM'), findsOneWidget);
    expect(find.textContaining('Русский язык'), findsNothing);
  });

  testWidgets('L14-SOURCES-COLLAPSED: «Источники · N» раскрывает список',
      (tester) async {
    final msg = ChatMessage(
      id: 'l14-src',
      role: 'assistant',
      content: 'Ответ со ссылками',
      parts: const <MessagePart>[
        TextPart('', sources: <String>[
          'https://rg.ru/a',
          'https://www.forbes.ru/b',
          'https://dzen.ru/c',
        ]),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: MessageView(message: msg)),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Источники · 3'), findsOneWidget);
    expect(find.text('rg.ru'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('l14_sources_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('rg.ru'), findsOneWidget);
    expect(find.text('www.forbes.ru'), findsOneWidget);
    expect(find.text('dzen.ru'), findsOneWidget);
  });

  test('L14-SEARCH-MAX-USES: polza:web_search с явным max_uses', () {
    final tools = ChatService.builtinSearchTools(
      baseUrl: 'https://polza.ai/api/v1',
      model: 'deepseek/deepseek-v4-flash',
      searchEnabled: true,
      mode: SearchMode.provider,
      webSearchSupported: false,
    );
    expect(tools, hasLength(1));
    expect(tools.single['type'], 'polza:web_search');
    expect(
      (tools.single['parameters'] as Map)['max_uses'],
      10,
    );
  });
}
