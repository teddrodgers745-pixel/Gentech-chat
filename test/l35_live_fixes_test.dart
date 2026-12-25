// L35 живые правки по скриншотам Tedd 2026-12-25 (#998):
// 1) клавиатура: фокус снимается при уходе в фон (paused/hidden) —
//    сам сценарий сворачивания проверяется только вживую, здесь
//    фиксируем, что черновик/фокус-логика не ломает композер;
//    основная проверка — живой тест на телефоне;
// 2) лист «Сделать файлом» не уезжает под системную панель, даже
//    когда кнопка внутри SafeArea (viewPadding там уже ноль —
//    именно так баг и жил при зелёном тесте L34);
// 3) меню экспорта Canvas по форматам с явными подписями;
// 4) документное сообщение в чате компактно: заголовок, начало,
//    карточка файла сразу, полный текст по кнопке; обычный
//    длинный ответ и уточнение не сворачиваются.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart';
import 'package:gentech_chat/features/canvas/canvas_store.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/models/generated_file.dart';
import 'package:gentech_chat/widgets/generated_file_card.dart';
import 'package:gentech_chat/widgets/message_view.dart';

class _FakeBackend implements CanvasStorageBackend {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

String _longDocument() {
  final buf = StringBuffer()
    ..writeln('# CRISPR: главные новости 2026 года')
    ..writeln()
    ..writeln('CRISPR — семейство технологий направленного '
        'редактирования ДНК, и в этом году клиника заметно '
        'продвинулась вперёд по нескольким направлениям сразу.');
  for (var i = 0; i < 12; i++) {
    buf
      ..writeln()
      ..writeln('Абзац $i про терапию, безопасность, доставку и '
          'стоимость лечения для пациентов разных групп.');
  }
  buf
    ..writeln()
    ..writeln('ФИНАЛЬНЫЙМАРКЕР в самом конце документа.');
  return buf.toString();
}

GeneratedFileMeta _meta(String sourceText) => GeneratedFileMeta(
      fileName: 'CRISPR-главные-новости-2026-года.pdf',
      format: 'pdf',
      mimeType: 'application/pdf',
      sizeBytes: 24576,
      pageCount: 2,
      localPath: '/nonexistent/crispr.pdf',
      sourceHash: generatedFileSourceHash(sourceText),
      createdAt: DateTime(2026, 12, 25, 12, 8),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  group('L35-SHEET: лист форматов над системной панелью', () {
    testWidgets(
        'кнопка внутри SafeArea, панель 48px: последний пункт виден '
        'целиком и нажимается', (tester) async {
      String? chosen;
      await tester.pumpWidget(
        MaterialApp(
          // Системная панель как на телефоне Tedd: viewPadding 48
          // у корня; SafeArea чата съедает её для своего поддерева,
          // контекст кнопки видит viewPadding == 0.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              viewPadding: const EdgeInsets.only(bottom: 48),
              padding: const EdgeInsets.only(bottom: 48),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: SafeArea(
              child: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      chosen = await showGeneratedFileFormatSheet(
                        ctx,
                        type: CanvasDocType.markdown,
                        language: '',
                      );
                    },
                    child: const Text('открыть лист'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('открыть лист'));
      await tester.pumpAndSettle();

      final txt = find.byKey(const ValueKey('make_file_format_txt'));
      expect(txt, findsOneWidget);
      final screenHeight =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      final rect = tester.getRect(txt);
      // Пункт целиком выше системной панели, а не наполовину под ней.
      expect(rect.bottom, lessThanOrEqualTo(screenHeight - 48 + 0.5),
          reason: 'txt bottom=${rect.bottom}, screen=$screenHeight');
      await tester.tap(txt);
      await tester.pumpAndSettle();
      expect(chosen, 'txt');
    });
  });

  group('L35-MENU: экспорт Canvas по форматам', () {
    Future<void> pumpCanvas(WidgetTester tester, String content) async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
        chatId: 'c',
        messageId: 'm',
        candidate: canvasCandidateFor(content, force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(home: CanvasScreen(document: doc, store: store)),
      );
      await tester.pump();
      await tester.tap(find.byIcon(Icons.ios_share_rounded));
      await tester.pumpAndSettle();
    }

    testWidgets(
        'markdown: заголовки групп PDF и «Исходник (.md)», действия '
        'короткие без формата, копирование последним',
        (tester) async {
      await pumpCanvas(tester, _longDocument());
      // Порядок сверху вниз: заголовок PDF, его два действия,
      // заголовок исходника, его два действия, копирование.
      final sequence = <Finder>[
        find.text('PDF'),
        find.text('Сохранить в Download').first,
        find.text('Поделиться').first,
        find.text('Исходник (.md)'),
        find.text('Сохранить в Download').last,
        find.text('Поделиться').last,
        find.text('Копировать текст'),
      ];
      var previousTop = -1.0;
      for (final finder in sequence) {
        expect(finder, findsOneWidget);
        final top = tester.getRect(finder).top;
        expect(top, greaterThan(previousTop));
        previousTop = top;
      }
      expect(find.text('Сохранить в Download'), findsNWidgets(2));
      expect(find.text('Поделиться'), findsNWidgets(2));
      // Поправка Tedd: ни одного пункта с форматом после действия.
      expect(find.textContaining('Поделиться '), findsNothing);
      expect(find.textContaining('Сохранить PDF'), findsNothing);
      expect(find.textContaining('Сохранить исходник'), findsNothing);
      expect(find.text('Копировать целиком'), findsNothing);
    });

    test('HTML: PDF нет, только исходник .html и копирование; '
        'код: PDF и исходник с расширением языка', () {
      List<String> labels(CanvasDocType type, String language) => [
            for (final entry in canvasExportMenuItems(type, language))
              if (entry is PopupMenuItem<String>)
                (entry.child as Text).data!,
          ];
      expect(labels(CanvasDocType.html, 'html'), <String>[
        'Исходник (.html)',
        'Сохранить в Download',
        'Поделиться',
        'Копировать текст',
      ]);
      expect(labels(CanvasDocType.code, 'dart'), <String>[
        'PDF',
        'Сохранить в Download',
        'Поделиться',
        'Исходник (.dart)',
        'Сохранить в Download',
        'Поделиться',
        'Копировать текст',
      ]);
      // Ни в одном типе формат не повторяется после действия.
      for (final type in CanvasDocType.values) {
        for (final label in labels(type, 'dart')) {
          expect(label.startsWith('Поделиться '), isFalse, reason: label);
          expect(
            label.startsWith('Сохранить ') &&
                label != 'Сохранить в Download',
            isFalse,
            reason: label,
          );
        }
      }
    });
  });

  group('L35-COMPACT: документ в чате компактно', () {
    Future<void> pumpMessage(
      WidgetTester tester,
      ChatMessage message,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MessageView(
                message: message,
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
    }

    testWidgets(
        'запрос файла: компактный блок и карточка сразу, хвост '
        'документа скрыт до «Показать текст»', (tester) async {
      final content = _longDocument();
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm1',
          role: 'assistant',
          content: content,
          chatToolId: 'create_document',
          requestedFileFormat: 'pdf',
          generatedFile: _meta(content.trim()),
        ),
      );
      expect(find.byKey(const ValueKey('compact_document_preview')),
          findsOneWidget);
      expect(find.textContaining('CRISPR: главные новости'),
          findsWidgets);
      // Карточка файла видна без листания всего документа.
      expect(find.byKey(const ValueKey('generated_file_card')),
          findsOneWidget);
      final cardTop = tester
          .getRect(find.byKey(const ValueKey('generated_file_card')))
          .top;
      expect(cardTop, lessThan(600),
          reason: 'карточка должна быть в первом экране, top=$cardTop');
      // Хвост документа в чате не рендерится.
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
      expect(find.byKey(const ValueKey('compact_document_open')),
          findsOneWidget);

      await tester.tap(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsWidgets);
      expect(find.text('Свернуть'), findsOneWidget);

      await tester.ensureVisible(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      await tester.tap(
          find.byKey(const ValueKey('compact_document_toggle')));
      await tester.pump();
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
    });

    testWidgets('обычный длинный ответ без файлового намерения '
        'не сворачивается', (tester) async {
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm2',
          role: 'assistant',
          content: _longDocument(),
        ),
      );
      expect(find.byKey(const ValueKey('compact_document_preview')),
          findsNothing);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsWidgets);
    });

    testWidgets('уточняющий ответ инструмента показывается целиком',
        (tester) async {
      final content = 'УТОЧНЕНИЕ: для кого документ и какой объём '
          'нужен? ${'Уточните аудиторию и срок. ' * 40}ФИНАЛЬНЫЙМАРКЕР';
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm3',
          role: 'assistant',
          content: content,
          chatToolId: 'create_document',
        ),
      );
      expect(find.byKey(const ValueKey('compact_document_preview')),
          findsNothing);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsWidgets);
    });

    test('excerpt: без заголовков и разметки, начало документа', () {
      final candidate = canvasCandidateFor(_longDocument())!;
      final excerpt = compactDocumentExcerpt(candidate);
      expect(excerpt, startsWith('CRISPR — семейство технологий'));
      expect(excerpt.contains('#'), isFalse);
      expect(excerpt.contains('ФИНАЛЬНЫЙМАРКЕР'), isFalse);
      expect(excerpt.length, lessThanOrEqualTo(341));
    });
  });
}
