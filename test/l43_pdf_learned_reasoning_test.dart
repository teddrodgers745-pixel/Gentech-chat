// Copyright (c) 2026 Minkail. All rights reserved.

// L43 (живые тесты Tedd на #1034, 2026-12-26):
// - переход в PDF не работал ни из markdown, ни из HTML; HTML дал
//   зависание и 27 белых листов (detached WebView без software
//   layer рисует пустоту, формат просмотрщика залипал после ошибки);
// - RouterAI уровней каталогом не отдаёт, но ошибка называет их:
//   mistralai/mistral-5-flash, medium и none оба падают, low/high/max
//   поддерживаются (Termux-проверки Tedd). Приложение учится из
//   ошибки, повторяет ближайшим уровнем и запоминает список.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/errors/friendly_error.dart';
import 'package:gentech_chat/core/models/learned_reasoning.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_pdf.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/services/chat_service.dart';

const _routerAiErrorBody =
    '{"error": {"message": "reasoning_effort medium is not supported '
    'for this model, supported values: [<ReasoningEffort.low: '
    "'low'>, <ReasoningEffort.high: 'high'>, "
    "<ReasoningEffort.max: 'max'>]\", \"code\": 400, \"metadata\": "
    '{"provider_name": "Mistral"}}}';

Future<CanvasPdfFonts> _fonts() async {
  Future<pw.Font> load(String name) async => pw.Font.ttf(
      ByteData.sublistView(await File('assets/fonts/$name').readAsBytes()));
  return CanvasPdfFonts(
    regular: await load('NotoSerif-Regular.ttf'),
    bold: await load('NotoSerif-Bold.ttf'),
    italic: await load('NotoSerif-Italic.ttf'),
    mono: await load('NotoSansMono-Regular.ttf'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('L43-LEARNED: уровни RouterAI из ошибки провайдера', () {
    test('парсинг точного тела ошибки даёт [low, high, max]', () {
      expect(parseSupportedReasoningEfforts(_routerAiErrorBody),
          <String>['low', 'high', 'max']);
      expect(parseSupportedReasoningEfforts('обычная ошибка'),
          isEmpty);
    });

    test('ближайший уровень: medium→high, none→low, xhigh→max', () {
      const learned = <String>['low', 'high', 'max'];
      expect(nearestSupportedEffort('medium', learned), 'high');
      // L65: none отклонён (выключить нельзя) — самый низкий.
      expect(nearestSupportedEffort('none', learned), 'low');
      expect(nearestSupportedEffort('off', learned), 'low');
      // Старый сохранённый 'default' мигрирует к ближайшему medium.
      expect(nearestSupportedEffort('default', learned), 'high');
      expect(nearestSupportedEffort('', learned), 'high');
      expect(nearestSupportedEffort('low', learned), 'low');
      expect(nearestSupportedEffort('xhigh', learned), 'max');
      expect(nearestSupportedEffort('medium', const <String>[]), isNull);
    });

    test('UI-уровни: только настоящие, без default', () {
      expect(learnedReasoningUiLevels(const ['low', 'high', 'max']),
          <String>['low', 'high', 'max']);
      expect(learnedReasoningUiLevels(const ['none', 'low']),
          <String>['none', 'low']);
      expect(learnedReasoningUiLevels(const <String>[]), isEmpty);
    });

    test('запоминание по провайдеру+модели, не перетекает', () {
      final s = AppSettings();
      s.rememberReasoningLevels('https://routerai.ru/api/v1',
          'mistralai/mistral-5-flash', const ['low', 'high', 'max']);
      expect(
          s.learnedLevelsFor(
              'https://routerai.ru/api/v1', 'mistralai/mistral-5-flash'),
          <String>['low', 'high', 'max']);
      expect(
          s.learnedLevelsFor(
              'https://polza.ai/api/v1', 'mistralai/mistral-5-flash'),
          isEmpty);
      expect(
          s.learnedLevelsFor(
              'https://routerai.ru/api/v1', 'mistralai/mistral-5-nano'),
          isEmpty);
    });

    test('сырой текст ошибки пользователю не показывается', () {
      final friendly = FriendlyError.fromProviderMessage(
        'reasoning_effort medium is not supported for this model, '
        "supported values: [<ReasoningEffort.low: 'low'>, "
        "<ReasoningEffort.high: 'high'>]",
        prefix: 'Ошибка провайдера',
      );
      expect(friendly.userMessage, isNot(contains('ReasoningEffort')));
      expect(friendly.userMessage, isNot(contains('<')));
      expect(friendly.userMessage, contains('low, high'));
    });

    test('payload: старый default не шлёт параметр, high как есть', () {
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://routerai.ru/api/v1',
          model: 'mistralai/mistral-5-flash',
          reasoningEffort: 'default',
        ),
        isEmpty,
      );
      expect(
        ChatService.reasoningPayloadForTest(
          baseUrl: 'https://routerai.ru/api/v1',
          model: 'mistralai/mistral-5-flash',
          reasoningEffort: 'high',
        ),
        <String, dynamic>{
          'reasoning': <String, dynamic>{'effort': 'high'},
        },
      );
    });
  });

  group('L43-PDF: конвертация markdown и HTML', () {
    const markdown = '# Связь старения с рециклингом гистонов\n\n'
        '## Введение\n\n'
        'Гистоны рециклируются при транскрипции и репликации. '
        'Источник: DOI: 10.1007/s40610-016-0031-9 и '
        'https://pmc.ncbi.nlm.nih.gov/articles/PMC4448683/.\n\n'
        '## Выводы\n\nРециклинг связан со старением клетки.\n';
    const source = GeneratedFileSource(
      title: 'Связь старения с рециклингом гистонов',
      text: markdown,
      type: CanvasDocType.markdown,
      language: 'markdown',
    );

    test('markdown→PDF собирается, обратно markdown исходник', () async {
      final pdf = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'pdf',
        fontsLoader: _fonts,
      );
      expect(pdf.format, 'pdf');
      expect(String.fromCharCodes(pdf.bytes.sublist(0, 5)), '%PDF-');
      expect(pdf.pageCount, greaterThanOrEqualTo(1));
      expect(pdf.fileName, endsWith('.pdf'));
      final back = await buildGeneratedFileData(
        source: source,
        requestedFormat: 'md',
        fontsLoader: _fonts,
      );
      expect(back.format, 'md');
      expect(utf8.decode(back.bytes), markdown);
    });

    test('HTML→PDF печатью, обратно HTML исходник, ошибка честная',
        () async {
      const html = '<!doctype html><html><head><title>Гистоны</title>'
          '</head><body><div class="document"><h1>Гистоны</h1>'
          '<p>Текст.</p></div></body></html>';
      const htmlSource = GeneratedFileSource(
        title: 'Гистоны',
        text: html,
        type: CanvasDocType.html,
        language: 'html',
      );
      final pdf = await buildGeneratedFileData(
        source: htmlSource,
        requestedFormat: 'pdf',
        htmlPdfPrinter: ({required html, required title}) async => (
          bytes: Uint8List.fromList('%PDF-printed\n%%EOF'.codeUnits),
          pageCount: 3,
        ),
      );
      expect(pdf.format, 'pdf');
      expect(pdf.pageCount, 3);
      final back = await buildGeneratedFileData(
        source: htmlSource,
        requestedFormat: 'html',
      );
      // L49-B4: экспорт HTML — тот же документ, но изолированный:
      // CSP в начале head, скриптов/сети нет. Исходник в Canvas
      // при этом не меняется.
      expect(
        utf8.decode(back.bytes),
        '<!doctype html><html><head>'
        '<meta http-equiv="Content-Security-Policy" content="'
        "default-src 'none'; script-src 'none'; "
        "style-src 'unsafe-inline'; img-src data: blob:; "
        "media-src data: blob:; font-src data:; "
        "connect-src 'none'; frame-src 'none'; "
        "form-action 'none'; base-uri 'none'\">"
        '<title>Гистоны</title></head><body>'
        '<div class="document"><h1>Гистоны</h1><p>Текст.</p></div>'
        '</body></html>',
      );
      // Пустая/битая печать не подменяет карточку молча.
      expect(
        () => buildGeneratedFileData(
          source: htmlSource,
          requestedFormat: 'pdf',
          htmlPdfPrinter: ({required html, required title}) async =>
              throw StateError('пустые страницы'),
        ),
        throwsStateError,
      );
    });
  });
}
