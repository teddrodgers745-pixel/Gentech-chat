// L17-typography: собранный дефолт кегля, иерархия реплики
// пользователя и тёплая палитра уровней мышления.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/utils/reasoning_mapper.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/theme.dart';
import 'package:gentech_chat/widgets/message_view.dart';
import 'package:gentech_chat/widgets/thinking_indicator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  tearDown(() {
    GoogleFonts.config.allowRuntimeFetching = true;
    settings.fontSizeN.value = 16;
  });

  test('L17-T-DEFAULT: дефолт кегля 16, интервала 1.5', () {
    // Свежий AppSettings без сохранённых значений: пользовательская
    // настройка и щипок не затронуты, меняется только дефолт.
    final fresh = AppSettings();
    expect(fresh.fontSizeN.value, 16);
    expect(fresh.lineHeight, 1.5);
  });

  testWidgets('L17-T-USER-BUBBLE: реплика мельче и плотнее ответа',
      (tester) async {
    settings.fontSizeN.value = 20;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageView(
            message: ChatMessage(
              id: 'l17_user_msg',
              role: 'user',
              content: 'Вопрос пользователя',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final text = tester.widget<Text>(find.text('Вопрос пользователя'));
    expect(text.style?.fontSize, closeTo(18.8, 0.01));
    expect(text.style?.height, 1.4);
  });

  test('L18-T-COLOR-SCALE: меняющиеся цвета, Medium не зелёный', () {
    // Решение Tedd после L17: у уровней свои различимые цвета,
    // Minimal нейтральный (он задан в капсуле, не в enum),
    // Medium золотой вместо прежнего зелёного.
    expect(ReasoningLevel.low.color, const Color(0xFF38BDF8));
    expect(ReasoningLevel.medium.color, const Color(0xFFFFCA28));
    expect(ReasoningLevel.medium.color, isNot(Colors.green));
    expect(ReasoningLevel.high.color, const Color(0xFFFF8A3D));
    expect(ReasoningLevel.xhigh.color, const Color(0xFFFF6B6B));
    expect(ReasoningLevel.max.color, const Color(0xFFC084FC));
    // Уровни различимы: все цвета шкалы разные.
    final colors = ReasoningLevel.values.map((l) => l.color).toSet();
    expect(colors.length, ReasoningLevel.values.length);
  });

  testWidgets('L18-T-THINKING-DOTS: точки вместо мозга', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ThinkingIndicator(p: palettes.first)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('thinking_dots')), findsOneWidget);
    expect(find.text('🧠'), findsNothing);
    expect(find.textContaining('Думает...'), findsOneWidget);
    // Остановить таймер/анимацию, чтобы тест не висел на pending timers.
    await tester.pumpWidget(const SizedBox());
  });
}
