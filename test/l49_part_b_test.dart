// Copyright (c) 2026 Minkail. All rights reserved.

// L49 часть B (аудит Астры, пункты 4/7/8):
// 4) HTML preview Canvas/просмотрщика/файла и экспорт HTML не
//    выполняют JS модели, внешние загрузки и file/content закрыты;
// 7) Canvas из готового файла: актуальный PDF страницами без
//    конвертации, устаревший — предложение обновить, отсутствующий
//    собирается заново; «Сделать файлом» не сворачивает обычный
//    длинный ответ;
// 8) модель по connectionId+providerId+modelId: выбор, избранное,
//    параметры, выученные уровни и каталог цен не перетекают
//    между провайдерами одной строки модели.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/generation/active_model_controller.dart';
import 'package:gentech_chat/core/generation/model_type_override_store.dart';
import 'package:gentech_chat/core/generation/user_param_override_store.dart';
import 'package:gentech_chat/core/models/learned_reasoning.dart';
import 'package:gentech_chat/core/models/model_identity.dart';
import 'package:gentech_chat/core/models/param_spec.dart';
import 'package:gentech_chat/core/security/secure_secret_store.dart';
import 'package:gentech_chat/features/canvas/canvas_document.dart';
import 'package:gentech_chat/features/canvas/canvas_screen.dart';
import 'package:gentech_chat/features/canvas/canvas_store.dart';
import 'package:gentech_chat/features/canvas/file_viewer_screen.dart';
import 'package:gentech_chat/features/canvas/generated_file_service.dart';
import 'package:gentech_chat/features/canvas/html_pdf_print.dart';
import 'package:gentech_chat/models/chat.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/models/generated_file.dart';
import 'package:gentech_chat/models/model_entry.dart';
import 'package:gentech_chat/models/preset.dart';
import 'package:gentech_chat/screens/chat_screen.dart' show applyChatModel;
import 'package:gentech_chat/screens/quick_access_sheet.dart';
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

/// Heal L49: Keystore-канал без мока в FakeAsync-зоне testWidgets
/// никогда не отвечает — presets.upsert/settings.load висли до
/// 10-минутного таймаута теста (быстрый доступ). Секреты тестов —
/// в памяти, как в l49_security_a_test.
class _MemorySecretBackend implements SecretBackend {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String name) async => values[name];

  @override
  Future<bool> write(String name, String value) async {
    values[name] = value;
    return true;
  }

  @override
  Future<bool> delete(String name) async {
    values.remove(name);
    return true;
  }
}

class _FakePdfRenderer implements PdfPageRenderer {
  const _FakePdfRenderer();

  static final Uint8List _png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGP4DwQACfsD/fteaysAAAAASUVORK5CYII=');

  @override
  Future<int> pageCount(String path) async => 2;

  @override
  Future<Uint8List> renderPage(String path, int page, int width) async =>
      _png;
}

String _longDocument() {
  final buf = StringBuffer()
    ..writeln('# CRISPR: главные новости 2026 года')
    ..writeln();
  for (var i = 0; i < 12; i++) {
    buf
      ..writeln('Абзац $i про терапию, безопасность, доставку и '
          'стоимость лечения для пациентов разных групп.')
      ..writeln();
  }
  buf.writeln('ФИНАЛЬНЫЙМАРКЕР в самом конце документа.');
  return buf.toString();
}

GeneratedFileMeta _meta({
  required String localPath,
  required String sourceText,
  int sizeBytes = 24576,
}) =>
    GeneratedFileMeta(
      fileName: 'CRISPR-главные-новости.pdf',
      format: 'pdf',
      mimeType: 'application/pdf',
      sizeBytes: sizeBytes,
      pageCount: 2,
      localPath: localPath,
      sourceHash: generatedFileSourceHash(sourceText),
      createdAt: DateTime(2026, 12, 27),
    );

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }
}

const _polzaIdentity = ModelIdentity(
  connectionId: 'polza',
  providerId: 'polza',
  modelId: 'vendor/model-x',
);
const _routerIdentity = ModelIdentity(
  connectionId: 'routerai',
  providerId: 'routerai',
  modelId: 'vendor/model-x',
);

Future<void> _resetGlobals() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  await presets.load();
  settings
    ..baseUrl = ''
    ..apiKey = ''
    ..model = ''
    ..reasoningLevel = '';
  settings.reasoningByModel.clear();
  settings.learnedReasoningLevels.clear();
}

Future<void> _seedTwoPresets() async {
  await presets.upsert(Preset(
    id: 'p-polza',
    name: 'Polza пресет',
    providerId: 'polza',
    baseUrl: 'https://polza.ai/api/v1',
    apiKey: 'polza-key',
    model: 'vendor/model-x',
  ));
  await presets.upsert(Preset(
    id: 'p-router',
    name: 'RouterAI пресет',
    providerId: 'routerai',
    baseUrl: 'https://routerai.ru/api/v1',
    apiKey: 'router-key',
    model: 'vendor/model-x',
  ));
  await presets.setActive('p-polza');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() {
    secureSecrets.debugSetBackend(_MemorySecretBackend());
    secureSecrets.debugClearMemory();
  });

  group('L49-B4: HTML не выполняет код модели', () {
    test('изоляция: скрипты, обработчики, сеть и file/content вырезаны',
        () {
      final out = isolateHtmlDocument(
        '<html><head><title>T</title>'
        '<meta http-equiv="Content-Security-Policy" '
        'content="script-src *">'
        '<script>alert(1)</script></head>'
        '<body onload="alert(2)">'
        '<h1 onclick="alert(3)">Заголовок</h1>'
        '<img src="https://tracker.example/x.png">'
        '<img src="file:///etc/passwd">'
        '<div style="background:url(https://tracker.example/bg.png)">'
        'x</div>'
        '<svg onload="alert(4)"><script>alert(5)</script>'
        '<a xlink:href="javascript:alert(6)"><text>x</text></a></svg>'
        '<iframe src="https://tracker.example"></iframe>'
        '<a href="https://example.com/ok">источник</a>'
        '<img src="data:image/png;base64,iVBORw0KGgo=">'
        '</body></html>',
      );
      final low = out.toLowerCase();
      expect(low, isNot(contains('<script')));
      expect(low, isNot(contains('onload')));
      expect(low, isNot(contains('onclick')));
      expect(low, isNot(contains('tracker.example')));
      expect(low, isNot(contains('file:///')));
      expect(low, isNot(contains('javascript:')));
      expect(low, isNot(contains('<iframe')));
      expect(low, isNot(contains('script-src *')));
      expect(out, contains("script-src 'none'"));
      expect(out, contains("default-src 'none'"));
      expect(out, contains('https://example.com/ok'));
      expect(out, contains('data:image/png'));
    });

    test('экспортируемый HTML санитизируется так же', () async {
      final data = await buildGeneratedFileData(
        source: const GeneratedFileSource(
          title: 'Страница',
          text: '<html><head><script>alert(1)</script></head>'
              '<body><p onmouseover="alert(2)">Текст</p>'
              '<img src="content://media/1"></body></html>',
          type: CanvasDocType.html,
          language: 'html',
        ),
        requestedFormat: 'html',
      );
      final out = utf8.decode(data.bytes).toLowerCase();
      expect(out, isNot(contains('<script')));
      expect(out, isNot(contains('onmouseover')));
      expect(out, isNot(contains('content://')));
      expect(out, contains("script-src 'none'"));
      expect(out, contains('текст'));
    });
  });

  group('L49-B7: карточка файла и Canvas из готового файла', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('l49b_');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => tmp.path);
      await _resetGlobals();
    });

    tearDown(() async {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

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
                chatId: 'c49',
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
        'обычный длинный ответ + «Сделать файлом»: ответ целиком, '
        'компактная карточка ниже без повторения', (tester) async {
      final content = _longDocument();
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm49a',
          role: 'assistant',
          content: content,
          generatedFile: _meta(
            localPath: '${tmp.path}/ready.pdf',
            sourceText: content.trim(),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('document_file_card')),
          findsNothing);
      expect(find.byKey(const ValueKey('document_file_excerpt')),
          findsNothing);
      expect(find.byKey(const ValueKey('generated_file_card')),
          findsOneWidget);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsWidgets);
    });

    testWidgets('файл запрошен сразу: карточка как раньше',
        (tester) async {
      final content = _longDocument();
      await pumpMessage(
        tester,
        ChatMessage(
          id: 'm49b',
          role: 'assistant',
          content: content,
          requestedFileFormat: 'pdf',
          generatedFile: _meta(
            localPath: '${tmp.path}/ready.pdf',
            sourceText: content.trim(),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('document_file_card')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('generated_file_card')),
          findsNothing);
      expect(find.textContaining('ФИНАЛЬНЫЙМАРКЕР'), findsNothing);
    });

    Future<void> pumpCanvas(
      WidgetTester tester, {
      required GeneratedFileMeta meta,
      required List<String> printed,
      required List<GeneratedFileMeta> metas,
    }) async {
      final store = CanvasStore(_FakeBackend());
      final doc = await store.openOrCreate(
        chatId: 'c49',
        messageId: 'm49',
        candidate: canvasCandidateFor(_longDocument(), force: true)!,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: CanvasScreen(
            document: doc,
            store: store,
            generatedFile: meta,
            onMetaChanged: metas.add,
            pdfRenderer: const _FakePdfRenderer(),
            htmlPdfPrinter: ({required html, required title}) async {
              printed.add(html);
              return (
                bytes: Uint8List.fromList(
                    '%PDF-1.4 fake\n%%EOF'.codeUnits),
                pageCount: 2,
              );
            },
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets(
        'актуальный PDF: настоящие страницы без новой конвертации',
        (tester) async {
      final pdfFile = File('${tmp.path}/ready.pdf');
      final bytes =
          Uint8List.fromList('%PDF-1.4 ready\n%%EOF'.codeUnits);
      await tester.runAsync(() => pdfFile.writeAsBytes(bytes));
      final printed = <String>[];
      final metas = <GeneratedFileMeta>[];
      await pumpCanvas(
        tester,
        meta: _meta(
          localPath: pdfFile.path,
          sourceText: _longDocument().trim(),
          sizeBytes: bytes.length,
        ),
        printed: printed,
        metas: metas,
      );
      await _pumpUntilFound(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(find.byKey(const ValueKey('file_viewer_pdf_page_0')),
          findsOneWidget);
      expect(printed, isEmpty,
          reason: 'актуальный файл не печатается заново');
      expect(find.textContaining('PDF ·'), findsOneWidget);
    });

    testWidgets(
        'устаревший PDF: честная метка и предложение обновить',
        (tester) async {
      final pdfFile = File('${tmp.path}/stale.pdf');
      await tester.runAsync(() => pdfFile.writeAsBytes(
          Uint8List.fromList('%PDF-1.4 stale\n%%EOF'.codeUnits)));
      final printed = <String>[];
      final metas = <GeneratedFileMeta>[];
      await pumpCanvas(
        tester,
        meta: _meta(localPath: pdfFile.path, sourceText: 'старый текст'),
        printed: printed,
        metas: metas,
      );
      await _pumpUntilFound(tester, find.text('Обновить'));
      // Heal L49: текст SnackBar находится ещё в анимации входа
      // (центр ниже экрана, tap мимо — CI #1056). Ждём конец
      // анимации, а не тапаем по невидимой кнопке.
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('файл устарел'), findsOneWidget);
      expect(printed, isEmpty,
          reason: 'устаревший файл сам не пересобирается молча');
      await tester.tap(find.text('Обновить'));
      // Страница устаревшего PDF уже на экране: ждать надо саму
      // пересборку (реальный IO), а не появление страницы.
      for (var i = 0; i < 60 && (printed.isEmpty || metas.isEmpty); i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      await _pumpUntilFound(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(printed, hasLength(1));
      expect(metas, isNotEmpty);
      expect(find.textContaining('файл устарел'), findsNothing);
    });

    testWidgets('отсутствующий PDF собирается заново', (tester) async {
      final printed = <String>[];
      final metas = <GeneratedFileMeta>[];
      await pumpCanvas(
        tester,
        meta: _meta(
          localPath: '${tmp.path}/missing.pdf',
          sourceText: _longDocument().trim(),
        ),
        printed: printed,
        metas: metas,
      );
      await _pumpUntilFound(
          tester, find.byKey(const ValueKey('file_viewer_pdf_page_0')));
      expect(printed, hasLength(1));
      expect(metas, isNotEmpty);
    });
  });

  group('L49-B8: идентичность модели по подключению', () {
    setUp(() async {
      await _resetGlobals();
    });

    test('параметры и тип не перетекают между провайдерами', () async {
      final params = UserParamOverrideStore();
      await params.save(
        'vendor/model-x',
        ModelParameters(aspectRatios: const <String>['16:9']),
        identity: _polzaIdentity,
      );
      expect(
        (await params.loadForModel('vendor/model-x',
                identity: _polzaIdentity))
            ?.aspectRatios,
        <String>['16:9'],
      );
      expect(
        await params.loadForModel('vendor/model-x',
            identity: _routerIdentity),
        isNull,
      );

      final types = ModelTypeOverrideStore.instance;
      await types.save('vendor/model-x', ModelTypes.video,
          identity: _polzaIdentity);
      expect(
        await types.loadOverride('vendor/model-x',
            identity: _polzaIdentity),
        ModelTypes.video,
      );
      expect(
        await types.loadOverride('vendor/model-x',
            identity: _routerIdentity),
        isNull,
      );
    });

    test('legacy override мигрирует первому подключению и не '
        'достаётся второму', () async {
      final params = UserParamOverrideStore();
      // Запись до L49: по одной строке модели, без провайдера.
      await params.save(
        'vendor/model-x',
        ModelParameters(aspectRatios: const <String>['9:16']),
      );
      expect(
        (await params.loadForModel('vendor/model-x',
                identity: _polzaIdentity))
            ?.aspectRatios,
        <String>['9:16'],
        reason: 'настройки не теряются при обновлении',
      );
      expect(
        await params.loadForModel('vendor/model-x',
            identity: _routerIdentity),
        isNull,
        reason: 'legacy-запись захвачена первым подключением',
      );
      // Сброс scoped удаляет и legacy: воскреснуть нечему.
      await params.save(
        'vendor/model-y',
        ModelParameters(aspectRatios: const <String>['1:1']),
      );
      await params.clear('vendor/model-y', identity: _routerIdentity);
      expect(
        await params.loadForModel('vendor/model-y',
            identity: _polzaIdentity),
        isNull,
      );

      final types = ModelTypeOverrideStore.instance;
      await types.save('vendor/model-x', ModelTypes.video);
      expect(
        await types.loadOverride('vendor/model-x',
            identity: _routerIdentity),
        ModelTypes.video,
      );
      expect(
        await types.loadOverride('vendor/model-x',
            identity: _polzaIdentity),
        isNull,
      );
    });

    test('legacy выбор reasoning мигрирует первому подключению',
        () async {
      await _seedTwoPresets();
      settings.reasoningByModel['vendor/model-x'] = 'max';
      expect(
        settings.reasoningForModel('vendor/model-x',
            identity: _routerIdentity),
        'max',
      );
      expect(
        settings.reasoningForModel('vendor/model-x',
            identity: _polzaIdentity),
        isNull,
      );
      expect(settings.reasoningByModel.containsKey('vendor/model-x'),
          isFalse);
    });

    test('выученные уровни и выбор reasoning — по тройке', () async {
      await _seedTwoPresets();
      settings.rememberReasoningLevels(
        'https://routerai.ru/api/v1',
        'vendor/model-x',
        const <String>['low', 'high', 'max'],
        identity: _routerIdentity,
      );
      expect(
        settings.learnedLevelsFor(
            'https://routerai.ru/api/v1', 'vendor/model-x',
            identity: _routerIdentity),
        <String>['low', 'high', 'max'],
      );
      expect(
        settings.learnedLevelsFor(
            'https://polza.ai/api/v1', 'vendor/model-x',
            identity: _polzaIdentity),
        isEmpty,
      );

      // Активен Polza-пресет: выбор уровня принадлежит ему.
      settings.setReasoningLevel('high');
      expect(settings.reasoningForModel('vendor/model-x'), 'high');
      await presets.setActive('p-router');
      expect(settings.reasoningForModel('vendor/model-x'), isNull,
          reason: 'та же модель RouterAI не наследует выбор Polza');
      await presets.setActive('p-polza');
      expect(settings.reasoningForModel('vendor/model-x'), 'high');
    });

    test('каталог маршрута не перехватывается чужим пресетом',
        () async {
      await _seedTwoPresets();
      expect(
        ModelTypeOverrideStore.resolveConnectionId(
          baseUrl: 'https://routerai.ru/api/v1',
          apiKey: 'router-key',
        ),
        'routerai',
      );
      expect(
        ModelTypeOverrideStore.resolveConnectionId(
          baseUrl: 'https://polza.ai/api/v1',
          apiKey: 'polza-key',
        ),
        'preset:p-polza',
      );
      expect(activeModelIdentity().providerId, 'polza');
      await presets.setActive('p-router');
      expect(activeModelIdentity().connectionId, 'preset:p-router');
      expect(activeModelIdentity().providerId, 'routerai');
    });

    test('избранное: одна модель двух провайдеров — две записи', () {
      final entries = ModelEntry.listFromJson(<dynamic>[
        <String, dynamic>{
          'id': 'vendor/model-x',
          'isFavorite': true,
          'connectionId': 'polza',
          'providerId': 'polza',
        },
        <String, dynamic>{
          'id': 'vendor/model-x',
          'isFavorite': true,
          'connectionId': 'routerai',
          'providerId': 'routerai',
        },
        <String, dynamic>{
          'id': 'vendor/model-x',
          'isFavorite': true,
          'connectionId': 'polza',
          'providerId': 'polza',
        },
      ]);
      expect(entries, hasLength(2));
    });

    test('чат хранит тройку; чужая модель не подставляется', () async {
      await _seedTwoPresets();
      final chat = Chat(
        id: 'c49',
        modelId: 'vendor/model-x',
        modelConnectionId: 'routerai',
        modelProviderId: 'routerai',
      );
      final restored = Chat.fromJson(chat.toJson());
      expect(restored.modelConnectionId, 'routerai');
      expect(restored.modelProviderId, 'routerai');

      final controller = ActiveModelController(presetController: presets);
      addTearDown(controller.dispose);
      // Активен Polza-пресет с той же строкой модели: открытие
      // RouterAI-чата не меняет подключение молча.
      expect(await applyChatModel(chat, controller), isFalse);
      expect(presets.active?.id, 'p-polza');
    });

    testWidgets(
        'быстрый доступ: две записи одной модели, выбор — свой пресет',
        (tester) async {
      await _seedTwoPresets();
      settings
        ..baseUrl = 'https://polza.ai/api/v1'
        ..apiKey = 'polza-key'
        ..model = '';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (_) => const QuickAccessSheet(),
                ),
                child: const Text('открыть'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('открыть'));
      await tester.pumpAndSettle();
      // Вечер 2026-12-31: человеческое имя вместо сырого id,
      // провайдер и пресет в подписи различимы.
      expect(find.text('Model X'), findsNWidgets(2));
      expect(find.textContaining('Polza пресет'), findsOneWidget);
      expect(find.textContaining('RouterAI пресет'), findsOneWidget);
      await tester.tap(find.textContaining('RouterAI пресет'));
      await tester.pumpAndSettle();
      expect(presets.active?.id, 'p-router',
          reason: 'выбран именно RouterAI-пресет, а не первый '
              'с той же строкой модели');
    });

    test('legacy learned по хосту не отдаётся чужому провайдеру', () {
      settings.learnedReasoningLevels[
          learnedReasoningKey(
              'https://routerai.ru/api/v1', 'vendor/model-x')] =
          const <String>['low', 'high'];
      expect(
        settings.learnedLevelsFor(
            'https://routerai.ru/api/v1', 'vendor/model-x',
            identity: _routerIdentity),
        <String>['low', 'high'],
      );
      expect(
        settings.learnedLevelsFor(
            'https://polza.ai/api/v1', 'vendor/model-x',
            identity: _polzaIdentity),
        isEmpty,
      );
    });
  });
}
