// L53: обязательный голос не выбран — кнопка открывает выбор,
// предупреждения нет, отправка не уходит.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import '../lib/core/generation/audio_selection_store.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';
import '../lib/core/generation/model_type_override_store.dart' show ModelTypes;
import '../lib/features/composer/adaptive_chat_input_bar.dart';
import '../lib/models/model_config.dart';

Widget _host(AudioVoiceCapabilities caps, void Function() onSend) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: AdaptiveChatInputBar(
          config: const TextModelConfig(
            supportsAttachments: true,
            supportsWebSearch: true,
          ),
          controller: TextEditingController(text: 'Привет'),
          modelType: ModelTypes.tts,
          audioCapabilities: caps,
          onSend: onSend,
        ),
      ),
    ),
  );
}

AudioVoiceCapabilities _caps(List<String> voices,
        [AudioVoiceRequirement req = AudioVoiceRequirement.required]) =>
    AudioVoiceCapabilities(
      modelId: 'test/tts',
      voices: voices,
      requirement: req,
      formats: const <String>['mp3'],
      providerId: 'polza',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;
  setUp(AudioSelectionStore.reset);
  tearDown(AudioSelectionStore.reset);

  testWidgets('required без голоса: тап открывает чипсы, не отправляет',
      (tester) async {
    var sent = 0;
    await tester.pumpWidget(_host(_caps(['alpha', 'beta']), () => sent++));
    await tester.pump();
    expect(find.textContaining('отправка остановится'), findsNothing);
    await tester.tap(find.byTooltip('Озвучить'));
    await tester.pumpAndSettle();
    expect(sent, 0);
    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('beta'), findsOneWidget);
    await tester.tap(find.text('beta'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Озвучить'));
    await tester.pump();
    expect(sent, 1);
  });

  testWidgets('optional без голоса: отправка сразу', (tester) async {
    var sent = 0;
    await tester.pumpWidget(_host(
        _caps(['alpha'], AudioVoiceRequirement.optional), () => sent++));
    await tester.pump();
    await tester.tap(find.byTooltip('Озвучить'));
    await tester.pump();
    expect(sent, 1);
  });

  testWidgets('список пуст: тап фокусирует ручной ID, ввод разрешает отправку',
      (tester) async {
    var sent = 0;
    await tester.pumpWidget(_host(_caps(const []), () => sent++));
    await tester.pump();
    await tester.tap(find.byTooltip('Озвучить'));
    await tester.pump();
    expect(sent, 0);
    await tester.enterText(
        find.byKey(const ValueKey('l10_voice_id_input')), 'voice-1');
    await tester.pump();
    await tester.tap(find.byTooltip('Озвучить'));
    await tester.pump();
    expect(sent, 1);
  });
}
