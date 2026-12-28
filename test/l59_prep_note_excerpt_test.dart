// Copyright (c) 2026 Minkail. All rights reserved.

// L59 пункты 1 и 6 (живые артефакты Tedd 2026-12-28):
// 1) PDF «Частичное перепрограммирование клеток» в конце после
//    источников содержал «Примечание о подготовке PDF» про
//    автономные инструменты, HTML без сервера/CDN и ссылки
//    github.com/dev.to/teacherjournal.ru — модель с поиском
//    нахватала источников по формату файла, а не по теме.
// 6) Карточка гистонов: описание «@page { size: A4; margin:
//    18mm… body { margin: 0; color…» (CSS из <style>), а по
//    «Показать текст» — преамбула «В этом интерфейсе я не могу
//    прикрепить готовый бинарный PDF… Сохраните код ниже».

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/file_intent.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';
import 'package:gentech_chat/features/composer/chat_tools.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/message_view.dart';

const String _prepNoteBody = 'Такие подходы описаны в проектах '
    'github.com и github.com. Полностью автономные инструменты '
    'для работы с PDF могут быть собраны в одном HTML-файле без '
    'сервера и внешних CDN, что показано в dev.to. Возможности '
    'редактирования PDF, Markdown и HTML описаны также в '
    'документации github.com. Для учебных материалов особенно '
    'важны автономность и отсутствие внешних зависимостей — на '
    'это указывает teacherjournal.ru.';

const String _reprogrammingDoc = '# Частичное перепрограммирование '
    'клеток\n\n'
    'Частичное перепрограммирование — временная активация '
    'факторов Яманаки без потери клеточной идентичности.\n\n'
    '## 7. Итог\n\n'
    'Частичное перепрограммирование — перспективная, но пока '
    'экспериментальная стратегия. Главные нерешённые проблемы — '
    'безопасность и переносимость результатов на человека.\n\n'
    '## Источники\n\n'
    'Научные работы\n\n'
    '1. Takahashi K., Yamanaka S. Induction of pluripotent stem '
    'cells from mouse embryonic and adult fibroblast cultures '
    'by defined factors. doi.org\n'
    '2. Ocampo A. et al. In Vivo Amelioration of Age-Associated '
    'Hallmarks by Partial Reprogramming. doi.org\n\n'
    '## Примечание о подготовке PDF\n\n'
    '$_prepNoteBody';

String _histonesHtml() {
  final filler = List<String>.generate(
    8,
    (i) => '<p>Абзац $i о механизмах рециклинга, хроматине, '
        'репликации ДНК и возрастных изменениях клеток, которые '
        'исследователи проверяют в культурах и на животных '
        'моделях с контролем безопасности.</p>',
  ).join('\n');
  return '<!doctype html><html lang="ru"><head>'
      '<meta charset="utf-8">'
      '<title>Связь старения с рециклингом гистонов</title>'
      '<style>@page { size: A4; margin: 18mm 18mm 18mm 18mm; } '
      '* { box-sizing: border-box; } '
      'body { margin: 0; color: #1f2933; background: #ffffff; }'
      '</style>'
      '<script>var tracker = "не текст документа";</script>'
      '</head><body>'
      '<h1>Связь старения с рециклингом гистонов</h1>'
      '<p>Гистоны упаковывают ДНК в хроматин, а их своевременная '
      'замена поддерживает доступность генов в делящихся и '
      'неделящихся клетках организма.</p>'
      '$filler'
      '<h2>Источники</h2>'
      '<p>Научные работы о хроматине и старении клеток.</p>'
      '</body></html>';
}

const String _histonesPreamble = 'В этом интерфейсе я не могу '
    'прикрепить готовый бинарный PDF, поэтому подготовил '
    'полностью свёрстанный документ под формат A4. Сохраните код '
    'ниже как histones.html и откройте его в браузере.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L59-1: примечание о подготовке файла вырезается', () {
    test('живой текст: примечание в конце срезано, итог и '
        'источники по теме на месте', () {
      final stripped = stripModelFilePreamble(_reprogrammingDoc);
      expect(stripped, contains('## 7. Итог'));
      expect(stripped, contains('экспериментальная стратегия'));
      expect(stripped, contains('## Источники'));
      expect(stripped, contains('Takahashi K., Yamanaka S.'));
      expect(stripped, contains('Ocampo A. et al.'));
      expect(stripped, isNot(contains('Примечание о подготовке')));
      expect(stripped, isNot(contains('teacherjournal.ru')));
      expect(stripped, isNot(contains('автономные инструменты')));
      expect(stripped, isNot(contains('dev.to')));
    });

    test('кандидат Canvas и печатный PDF тоже без примечания', () {
      final candidate =
          canvasCandidateFor(_reprogrammingDoc, force: true)!;
      expect(candidate.text, isNot(contains('Примечание о подготовке')));
      expect(candidate.text, contains('Takahashi K.'));
      final html = markdownToPrintHtml(
        title: candidate.title,
        text: _reprogrammingDoc,
      );
      expect(html, contains('7. Итог'));
      expect(html, contains('Takahashi K.'));
      expect(html, isNot(contains('teacherjournal.ru')));
    });

    test('варианты: жирная строка, начало документа, без заголовка',
        () {
      const boldTail = '# Тема\n\nОсновной текст документа.\n\n'
          '**Примечание о подготовке PDF.** $_prepNoteBody';
      final boldStripped = stripFilePrepNote(boldTail);
      expect(boldStripped, contains('Основной текст документа.'));
      expect(boldStripped, isNot(contains('teacherjournal.ru')));

      const headNote = '## Примечание о подготовке PDF\n\n'
          '$_prepNoteBody\n\n'
          '# Настоящий документ\n\nТекст по теме документа.';
      final headStripped = stripFilePrepNote(headNote);
      expect(headStripped, startsWith('# Настоящий документ'));
      expect(headStripped, contains('Текст по теме документа.'));
      expect(headStripped, isNot(contains('teacherjournal.ru')));

      const noHeading = '# Тема\n\nОсновной текст документа.\n\n'
          '$_prepNoteBody';
      final noHeadingStripped = stripFilePrepNote(noHeading);
      expect(noHeadingStripped, contains('Основной текст документа.'));
      expect(noHeadingStripped, isNot(contains('teacherjournal.ru')));
    });

    test('обычный текст про PDF в содержательной части не режется',
        () {
      const normal = '# Как устроен PDF\n\n'
          'Формат PDF создан Adobe, Word умеет экспортировать '
          'документы в PDF одной кнопкой.\n\n'
          '## Примечание о подготовке PDF к печати\n\n'
          'Поля страницы и встроенные шрифты влияют на то, как '
          'документ выглядит на бумаге.\n\n'
          '## Итог\n\n'
          'PDF удобен для обмена документами между системами.';
      expect(stripModelFilePreamble(normal), normal);
    });

    test('HTML: примечание в конце тела срезано из кандидата и '
        'печатной копии', () {
      final html = _histonesHtml().replaceFirst(
        '</body>',
        '<h2>Примечание о подготовке PDF</h2>'
            '<p>$_prepNoteBody</p></body>',
      );
      final candidate = canvasCandidateFor('```html\n$html\n```')!;
      expect(candidate.type, CanvasDocType.html);
      expect(candidate.text, contains('Источники'));
      expect(candidate.text, isNot(contains('teacherjournal.ru')));
      final printed = prepareHtmlForPdfPrint(html);
      expect(printed, contains('Источники'));
      expect(printed, isNot(contains('teacherjournal.ru')));
    });

    test('инструкции: источники только по теме, служебных '
        'примечаний не писать', () {
      final instruction = kChatTools
          .firstWhere((t) => t.id == 'create_document')
          .instruction;
      expect(instruction, contains('источники только по теме документа'));
      expect(
        instruction,
        contains('Служебных примечаний о подготовке файла'),
      );
      for (final format in const <String>['pdf', 'docx', 'file']) {
        final note = fileIntentInstructionNote(format);
        expect(
          note,
          contains('источники только по теме документа'),
          reason: format,
        );
        expect(
          note,
          contains('Служебных примечаний о подготовке файла'),
          reason: format,
        );
      }
    });
  });

  group('L59-6: описание карточки и раскрытый текст', () {
    test('HTML с @page/style: человеческий отрывок без CSS, '
        'скриптов и дубля заголовка', () {
      final content = '$_histonesPreamble\n\n```html\n'
          '${_histonesHtml()}\n```';
      final candidate = canvasCandidateFor(content, force: true)!;
      expect(candidate.type, CanvasDocType.html);
      expect(candidate.title, 'Связь старения с рециклингом гистонов');
      final excerpt = compactDocumentExcerpt(candidate);
      expect(excerpt, startsWith('Гистоны упаковывают ДНК'));
      expect(excerpt, isNot(contains('@page')));
      expect(excerpt, isNot(contains('margin')));
      expect(excerpt, isNot(contains('box-sizing')));
      expect(excerpt, isNot(contains('не текст документа')));
      expect(
        excerpt,
        isNot(contains('Связь старения с рециклингом гистонов')),
      );
    });

    test('раскрытый текст HTML: чистый документ без преамбулы '
        'и CSS', () {
      final content = '$_histonesPreamble\n\n```html\n'
          '${_histonesHtml()}\n```';
      final candidate = canvasCandidateFor(content, force: true)!;
      final expanded = expandedDocumentText(candidate);
      expect(expanded, contains('Гистоны упаковывают ДНК'));
      expect(expanded, contains('Источники'));
      expect(expanded, isNot(contains('В этом интерфейсе')));
      expect(expanded, isNot(contains('Сохраните код ниже')));
      expect(expanded, isNot(contains('@page')));
      expect(expanded, isNot(contains('<style')));
    });

    test('markdown: разметка, код и дубль заголовка не в отрывке',
        () {
      const candidate = CanvasCandidate(
        type: CanvasDocType.markdown,
        language: '',
        title: 'Гистоны и старение',
        text: '# Гистоны и старение\n\n'
            'Гистоны и старение\n\n'
            'Первый **важный** абзац про '
            '[гистоны](https://example.com) и хроматин.\n\n'
            '```css\n@page { margin: 18mm; }\n```\n\n'
            'Второй абзац документа.',
      );
      final excerpt = compactDocumentExcerpt(candidate);
      expect(excerpt, startsWith('Первый важный абзац'));
      expect(excerpt, isNot(contains('@page')));
      expect(excerpt, isNot(contains('**')));
      expect(excerpt, isNot(contains('example.com')));
    });

    test('код: в описании только ведущий комментарий, без кода',
        () {
      const withComment = CanvasCandidate(
        type: CanvasDocType.code,
        language: 'dart',
        title: 'Код · dart',
        text: '// Считает сумму списка чисел.\n'
            'void main() { print(1 + 2); }',
      );
      expect(
        compactDocumentExcerpt(withComment),
        'Считает сумму списка чисел.',
      );
      const noComment = CanvasCandidate(
        type: CanvasDocType.code,
        language: 'dart',
        title: 'Код · dart',
        text: 'void main() { print(1 + 2); }',
      );
      expect(compactDocumentExcerpt(noComment), isEmpty);
    });

    test('раскрытый markdown без преамбулы модели', () {
      final content = '$_histonesPreamble\n\n'
          '# Гистоны и старение\n\n'
          '${'Основной текст документа про гистоны и хроматин. ' * 20}';
      final candidate = canvasCandidateFor(content, force: true)!;
      final expanded = expandedDocumentText(candidate);
      expect(expanded, startsWith('# Гистоны и старение'));
      expect(expanded, isNot(contains('В этом интерфейсе')));
      expect(expanded, isNot(contains('Сохраните код ниже')));
    });

    testWidgets('карточка гистонов: excerpt без CSS, по '
        '«Показать текст» преамбулы нет', (tester) async {
      final content = '$_histonesPreamble\n\n```html\n'
          '${_histonesHtml()}\n```';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(
                message: ChatMessage(
                  id: 'l59-histones',
                  role: 'assistant',
                  content: content,
                  chatToolId: 'create_document',
                  requestedFileFormat: 'pdf',
                ),
                chatId: 'c1',
                onOpenCanvas: () {},
                onMakeFile: (_) async {},
                onRebuildFile: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump();

      expect(find.byKey(const ValueKey('document_file_card')),
          findsOneWidget);
      final excerptText = tester.widget<Text>(
        find.byKey(const ValueKey('document_file_excerpt')),
      );
      expect(excerptText.data, startsWith('Гистоны упаковывают ДНК'));
      expect(excerptText.data, isNot(contains('@page')));
      expect(find.textContaining('В этом интерфейсе'), findsNothing);

      await tester.ensureVisible(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      await tester.tap(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      expect(find.text('Скрыть текст'), findsOneWidget);
      expect(find.textContaining('Гистоны упаковывают ДНК'),
          findsWidgets);
      expect(find.textContaining('В этом интерфейсе'), findsNothing);
      expect(find.textContaining('Сохраните код ниже'), findsNothing);
      expect(find.textContaining('@page'), findsNothing);
    });
  });
}
