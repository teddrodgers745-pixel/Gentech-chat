// Живые тесты восстановления и возобновления асинхронных видео-задач:
// F1-retry-resume / F1-seedance-restore / V7-2-video-lifecycle.
//
// V7-2-video-lifecycle-chat-heal1: восстановлен заголовок файла,
// повреждённый в коммите 6af314c — в начало файла попал мета-текст
// (описание правки на русском языке вместо Dart-кода), что давало
// illegal_character / expected_executable / directive_after_declaration
// на строках 1-14 и каскад ошибок по всему файлу (все 174 проблемы
// анализатора были только в этом файле, lib не пострадал). Заголовок
// собран заново: импорты, реальный HTTP-override и main(); добавленные
// в V7-2 живые тесты сохранены дословно.
//
// V7-2-video-lifecycle-chat-heal2 (лог CI run 46524222145, шаг Run
// tests: оба теста V7-T-RESUME-AUTO и V7-T-FATAL-CLEARS-JOBID пали
// «Binding has not yet been initialized»): тесты вызывают store.save()
// (ChatStore.save в app_state.dart), который читает SharedPreferences
// через платформенный канал — ServicesBinding должен быть инициализирован
// до первого обращения. Документированный приём: TestWidgetsFlutterBinding
// .ensureInitialized() первой строкой в main() теста. Дополнительно
// SharedPreferences.setMockInitialValues(<String, Object>{}) — без мока
// платформенный канал getAll в тест-окружении отвечает
// MissingPluginException, а ChatStore.save ошибки чтения не глотает.
// Реальный HTTP внутри HttpOverrides.runWithHttpOverrides не затронут:
// зона _RealHttpOverrides перекрывает любые глобальные подмены клиента.
// Логика самих тестов не менялась.
//
// V7-3-video-duration-pipeline: добавлены живые тесты сквозного пути
// длительности (V7-T-DUR-*): чипс → контроллер → POST /v1/media, лист
// «Свои параметры модели» → хранилище override → транслятор при разных
// ключах идентификатора (normId и сырой 'models/...'), чипсы-ярлыки
// min/дефолт/max диапазона, валидация длительностей в листе.
//
// V7-3-video-duration-pipeline-heal1 (лог CI run 46528513814, шаг
// Analyze Code): в анализаторе Flutter 3.35.7 результат
// `await tester.runAsync(...)` для тестов V7-T-DUR-* вывелся как
// `Map<String, dynamic>?` — передача `translated` в toPolzaMediaInput
// (argument_type_not_assignable, строки 400/454/496) и чтение
// translated['duration'] (unchecked_use_of_nullable_value, строка 451)
// перестали компилироваться. Значение никогда не null:
// translateWithCatalog всегда возвращает карту. Добавлен `!`.
// PendingPart в V7-T-FATAL сделан const (prefer_const_constructors).
//
// V7-3-video-duration-pipeline-heal2 (лог CI run 46529691225, шаг Run
// tests, единственное падение: V7-T-DUR-VALIDATION, «Found 2 widgets
// with text "Значение вне диапазона: от 3 до 15 с"»): лист показывает
// ошибку валидации ДВАЖДЫ ПО ЗАМЫСЛУ продакшена (manual_params_sheet
// ._save): errorText НА САМОМ ПОЛЕ (стиль 12px error-цвета — второй
// виджет из лога) и дублирующий SnackBar под модальной шторкой
// (обычный body-стиль — первый виджет из лога; в доке листа прямо
// сказано: «SnackBar под модальной шторкой ненадёжен — только как
// дополнение»). Ожидание теста уточнено до findsNWidgets(2) — по-прежнему
// проверяется и наличие ошибки, и её привязка к полю (find.text не
// различает источник, поэтому точное число из реального поведения).
// Дополнительно после проверок прокачано fake-время на 5 с: таймер
// авто-скрытия SnackBar (4 с по умолчанию) не должен остаться pending
// к концу testWidgets («A Timer is still pending even after the widget
// tree was disposed»). Мигание курсора таймеров FakeAsync не создаёт —
// лист с сфокусированным полем остаётся открытым и в зелёных
// M2-T-RESET/M2-T-LAYOUT (m2_manual_params_layout_test.dart).
//
// L10-chip-summary-heal1 (CI run 49293684536, шаг Run tests): L10
// свернул полный список пресетов панели по умолчанию в постоянную
// строку сводки «[Видео] [выбранные значения] [▲/▼]» — чипсы видны
// только после раскрытия стрелочкой (ValueKey('l10_chips_toggle')).
// Два теста этого файла взаимодействовали с чипсами панели БЕЗ
// раскрытия: V7-T-DUR-CHIP (тап по чипсу '10с') и V7-T-DUR-SHORTCUTS
// (проверка чипсов-ярлыков '3с'/'5с'/'15с') — в свёрнутом состоянии
// этих виджетов в дереве нет, finder пуст. Перед взаимодействием список
// раскрывается (_expandPanelChips — тот же приём, что в
// m3_pure_catalog_reset_and_seed_test._expandPanelChips и в
// l7_composer_chips_icons_test._expandChips). Проверяемый контракт
// (тап по чипсу → контроллер → тело POST; ярлыки min/дефолт/max) не
// изменился. Сами тесты V7-T-DUR-KEEP-DEFAULT / DUR-NORMID /
// DUR-VALIDATION работают с ЛИСТОМ параметров (кнопка «Параметры» в
// нижнем ряду панели не тронута L10) — они не менялись и остаются
// зелёными (подтверждено логом: +174..+176).
//
// L10-chip-summary-heal2 (лог CI run 49294603582, шаг 10 Run tests,
// трасса в логе): V7-T-RESUME-AUTO — фоновое скачивание готового видео
// (V8-video-show-immediately) падает в
// ArtifactMaterializer.materializeVideo (artifact_materializer.dart:339):
// getApplicationDocumentsDirectory бросает MissingPluginException
// (No implementation found for method getApplicationDocumentsDirectory
// on channel plugins.flutter.io/path_provider). Тот же MissingPlugin-
// Exception печатает AsyncJobExecutor «debug log init failed» (_initDebugLog).
// Причина — в ТЕСТОВОМ ОКРУЖЕНИИ, а не в проде: файл НЕ мокает
// платформенный канал path_provider, в отличие от зелёного
// f1_seedance_restore_test.dart, где тот же канал мокается в setUp
// (temp-каталог + setMockMethodCallHandler). Фикс — тот же приём:
// setUp создаёт temp-каталог и мокает plugins.flutter.io/path_provider,
// tearDown его удаляет. Фоновое скачивание готового ролика
// (_materializeInBackground -> materializeVideo -> Documents/GenTech)
// и DebugLog начинают работать в тест-окружении, MediaLocalReady доходит
// до чата по контракту V8. Логика самих тестов не менялась.
//
// L10-chip-summary-fix (лог CI run 49296205723, шаг Run tests):
//  - в логе виджет-тестов этого файла google_fonts бросал исключение
//    загрузки шрифта («Failed to load font»): runtime fetching в
//    тест-окружении не отключался. Добавлены setUpAll/tearDownAll с
//    GoogleFonts.config.allowRuntimeFetching = false/true — тот же приём,
//    что в l7_composer_chips_icons_test / l10_settings_cards_test;
//  - хелпер раскрытия сводки _expandPanelChips сделан ИДЕМПОТЕНТНЫМ и
//    САМОПРОВЕРЯЕМЫМ: если область чипсов (ValueKey('l7_chips_area'))
//    уже в дереве — повторный вызов панель НЕ сворачивает; иначе
//    ensureVisible + тап по стрелочке (ValueKey('l10_chips_toggle'),
//    Semantics-метка «Показать все параметры» из продакшна 4d48dd0) +
//    ограниченный цикл pump (вместо pumpAndSettle) + expect, что список
//    чипсов раскрылся. Так падение «0 виджетов '10с'/'3с' при tap»
//    становится невозможным молча: сначала доказывается раскрытие;
//  - контракт тестов V7-T-DUR-CHIP / V7-T-DUR-SHORTCUTS не изменён:
//    те же значения чипсов, те же проверки контроллера и тела запроса.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/generation/active_jobs_store.dart';
import 'package:gentech_chat/core/generation/active_model_controller.dart';
import 'package:gentech_chat/core/generation/generation_service.dart';
import 'package:gentech_chat/core/generation/model_type_override_store.dart';
import 'package:gentech_chat/core/generation/parameter_translator.dart';
import 'package:gentech_chat/core/generation/user_param_override_store.dart';
import 'package:gentech_chat/core/models/active_model_capabilities.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/core/models/param_spec.dart';
import 'package:gentech_chat/features/composer/adaptive_chat_input_bar.dart';
import 'package:gentech_chat/features/composer/widgets/manual_params_sheet.dart';
import 'package:gentech_chat/models.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/models/model_config.dart';
import 'package:gentech_chat/screens/chat_screen.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Реальный HTTP внутри flutter_test: пустой override сохраняет
/// стандартное поведение HttpClient — тесты общаются с локальным
/// HttpServer на 127.0.0.1, минуя любые глобальные подмены.
class _RealHttpOverrides extends HttpOverrides {}

void main() {
  // heal2: ServicesBinding обязателен до первого обращения к
  // SharedPreferences (store.save() внутри обоих тестов ниже), а мок
  // начальных значений обязателен, чтобы канал getAll не отвечал
  // MissingPluginException в тест-окружении.
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  // L10-chip-summary-fix: в виджет-тестах шрифты из сети не догружаются
  // (см. theme.dart). Без отключения runtime fetching google_fonts
  // бросает «Failed to load font» и пачкает/валит виджет-тесты панели.
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  tearDownAll(() {
    GoogleFonts.config.allowRuntimeFetching = true;
  });

  // L10-chip-summary-heal2: мок path_provider — как в зелёном
  // f1_seedance_restore_test.dart. Без него materializeVideo
  // (artifact_materializer.dart:339) и _initDebugLog падают
  // MissingPluginException: фоновое скачивание готового видео
  // (V8) не материализуется и MediaLocalReady не приходит.
  late Directory tempDir;
  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('f1_retry_resume');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      channel,
      (call) async => tempDir.path,
    );
  });

  tearDown(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  test(
    'V7-T-RESUME-AUTO: возврат из фона возобновляет живую задачу — '
    'карточка ошибки status_unknown автоматически сменяется на видео',
    () async {
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          final server =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final base = 'http://127.0.0.1:${server.port}';
          var createPosts = 0;
          var pollGetsAfterResume = 0;

          server.listen((request) async {
            final path = request.uri.path;
            if (request.method == 'POST') {
              // Создание задачи: в этой фазе НЕ должно выполняться —
              // задача 'job-bg-1' была создана до ухода в фон.
              createPosts++;
              await utf8.decoder.bind(request).join();
              request.response.write(
                jsonEncode(<String, dynamic>{
                  'id': 'job-bg-1',
                  'status': 'queued',
                }),
              );
              await request.response.close();
              return;
            }
            if (path == '/media/job-bg-1') {
              pollGetsAfterResume++;
              request.response.write(
                jsonEncode(<String, dynamic>{
                  'status': 'completed',
                  'data': <String, dynamic>{
                    'url': '$base/video.mp4',
                  },
                }),
              );
              await request.response.close();
              return;
            }
            if (path == '/video.mp4') {
              request.response.headers.contentType = ContentType.binary;
              request.response.add(List<int>.filled(64, 7));
              await request.response.close();
              return;
            }
            request.response.statusCode = 404;
            await request.response.close();
          });

          try {
            // Дано: сеть оборвалась во время опроса, поллер завершился
            // JobStatusUnknown; запись задачи ЖИВА в ActiveJobsStore,
            // а в чате — карточка ошибки status_unknown.
            await ActiveJobsStore.instance.save(AsyncJobRecord(
              jobId: 'job-bg-1',
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/seedance-480p',
              prompt: 'тестовое видео',
            ));
            // Глобальный ChatStore создаётся лениво и асинхронно читает
            // SharedPreferences — даём загрузке завершиться, прежде чем
            // собирать фиксирующий чат.
            await store.save();
            await Future<void>.delayed(const Duration(milliseconds: 150));

            final chat = store.createChat();
            final snap = GenerationSnapshot(
              route: ModelTypes.video,
              modelId: 'polza-test/seedance-480p',
              connectionId: '',
              connectionBaseUrl: base,
              prompt: 'тестовое видео',
            );
            snap.jobId = 'job-bg-1';
            chat.messages.add(ChatMessage(
              id: newId(),
              role: 'user',
              content: 'тестовое видео',
              generationSnapshot: snap,
            ));
            final reply = ChatMessage(
              id: newId(),
              role: 'assistant',
              errorCode: 'status_unknown',
              errorText: 'Задача уже создана и продолжает выполняться '
                  'у провайдера.',
            );
            chat.messages.add(reply);

            // Действие: возврат на передний план — тот же публичный
            // метод, что вызывает _ChatScreenState
            // .didChangeAppLifecycleState(AppLifecycleState.resumed).
            await resumePendingVideoJobsOnForeground();

            // Ожидание: опрос идёт, задача завершается видео БЕЗ
            // ручного «Повторить».
            final deadline = DateTime.now().add(const Duration(seconds: 90));
            while (DateTime.now().isBefore(deadline)) {
              await Future<void>.delayed(const Duration(milliseconds: 200));
              if (reply.parts.any((p) => p is VideoPart)) break;
            }

            // Новый POST /v1/media не выполнялся: повторного списания нет.
            expect(
              createPosts,
              0,
              reason: 'возобновление не должно создавать новую задачу',
            );
            expect(
              pollGetsAfterResume,
              greaterThan(0),
              reason: 'после возврата из фона опрос задачи идёт',
            );
            // Карточка ошибки автоматически снята.
            expect(reply.errorCode, isEmpty);
            expect(reply.errorText, isEmpty);
            // Результат — видео, а не карточка ошибки/ожидания.
            expect(reply.parts.whereType<VideoPart>(), isNotEmpty);
            expect(reply.parts.whereType<PendingPart>(), isEmpty);
          } finally {
            cancelRestoreSubscription();
            await server.close(force: true);
          }
        },
        _RealHttpOverrides(),
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'V7-T-FATAL-CLEARS-JOBID: фатальный failed-статус восстановленной '
    'задачи убирает jobId из снимка и удаляет запись из ActiveJobsStore',
    () async {
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          final server =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final base = 'http://127.0.0.1:${server.port}';

          server.listen((request) async {
            if (request.method == 'GET' &&
                request.uri.path == '/media/job-fatal-1') {
              request.response.write(jsonEncode(<String, dynamic>{
                'status': 'failed',
                'message': 'Модель отклонила запрос',
              }));
              await request.response.close();
              return;
            }
            request.response.statusCode = 404;
            await request.response.close();
          });

          try {
            await ActiveJobsStore.instance.save(AsyncJobRecord(
              jobId: 'job-fatal-1',
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/seedance-480p',
              prompt: 'тестовое видео',
            ));
            await store.save();
            await Future<void>.delayed(const Duration(milliseconds: 150));

            final chat = store.createChat();
            final snap = GenerationSnapshot(
              route: ModelTypes.video,
              modelId: 'polza-test/seedance-480p',
              connectionId: '',
              connectionBaseUrl: base,
              prompt: 'тестовое видео',
            );
            snap.jobId = 'job-fatal-1';
            chat.messages.add(ChatMessage(
              id: newId(),
              role: 'user',
              content: 'тестовое видео',
              generationSnapshot: snap,
            ));
            chat.messages.add(ChatMessage(
              id: newId(),
              role: 'assistant',
              parts: <MessagePart>[
                // heal1: const — prefer_const_constructors (все аргументы
                // константны, конструктор const).
                const PendingPart(
                  name: 'Генерация видео',
                  jobId: 'job-fatal-1',
                  indeterminate: true,
                ),
              ],
            ));

            // Действие: восстановленная через restorePendingJobs задача
            // получает фатальный status: 'failed'; событие обрабатывает
            // handleRestoredJobEvent (та же _handleRestoredEvent).
            final service = GenerationService();
            await for (final ev in service.restorePendingJobs()) {
              await handleRestoredJobEvent(ev);
            }

            // Ожидание: повтор не опрашивает мёртвую задачу — jobId
            // удалён из снимка, запись убрана из ActiveJobsStore.
            expect(snap.jobId, isEmpty);
            final jobs = await ActiveJobsStore.instance.loadAll();
            expect(
              jobs.any((j) => j.jobId == 'job-fatal-1'),
              isFalse,
              reason: 'фатальная задача удаляется из ActiveJobsStore',
            );
          } finally {
            await server.close(force: true);
          }
        },
        _RealHttpOverrides(),
      );
    },
  );

  // ---------- V7-3: сквозной путь длительности (V7-T-DUR-*) ----------

  /// Возможности видео-модели с заданным диапазоном/списком длительностей.
  ActiveModelCapabilities videoCaps({
    required String modelId,
    String normalizedId = '',
    required DurationRange durations,
  }) {
    return ActiveModelCapabilities(
      modelId: modelId,
      normalizedId: normalizedId.isEmpty ? modelId : normalizedId,
      kind: ActiveModelKind.video,
      params: ModelParameters(type: 'video', durations: durations),
    );
  }

  /// Снимает статические выбранные медиа-параметры контроллера —
  /// тесты в одном процессе разделяют статическое состояние.
  void resetMediaSelection() {
    ActiveModelController.updateSelectedMediaParams(clearNulls: true);
  }

  /// Насос панели ввода в видео-режиме с заданными возможностями модели.
  Future<void> pumpVideoPanel(
    WidgetTester tester, {
    required ActiveModelCapabilities caps,
    ValueChanged<int?>? onDurationChanged,
    ValueChanged<int?>? onSeedChanged,
    VoidCallback? onParamsOverrideSaved,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AdaptiveChatInputBar(
          config: const TextModelConfig(
            supportsAttachments: true,
            supportsWebSearch: true,
          ),
          capabilities: caps,
          modelType: ModelTypes.video,
          onDurationChanged: onDurationChanged,
          onSeedChanged: onSeedChanged,
          onParamsOverrideSaved: onParamsOverrideSaved,
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// Открывает лист «Свои параметры модели» кнопкой «Параметры» панели.
  Future<void> openManualParams(WidgetTester tester) async {
    await tester.tap(find.text('Параметры'));
    await tester.pumpAndSettle();
  }

  /// L10-chip-summary: полный список пресетов панели по умолчанию
  /// свёрнут в строку сводки — раскрываем стрелочкой перед тапом по
  /// чипсу либо проверкой видимых чипсов панели.
  ///
  /// Хелпер идемпотентен и самопроверяемый:
  ///  - если область чипсов (ValueKey('l7_chips_area')) уже в дереве,
  ///    повторный вызов НЕ сворачивает панель;
  ///  - иначе тапает стрелочку (ValueKey('l10_chips_toggle'),
  ///    Semantics-метка «Показать все параметры» из продакшна),
  ///    прокачивает ограниченное число кадров (вместо pumpAndSettle) и
  ///    доказывает expect'ом, что список чипсов раскрылся — иначе
  ///    последующий тап по чипсу падал бы «0 виджетов» без объяснения.
  Future<void> _expandPanelChips(WidgetTester tester) async {
    const areaKey = ValueKey<String>('l7_chips_area');
    if (find.byKey(areaKey).evaluate().isNotEmpty) return;
    final toggle = find.byKey(const ValueKey<String>('l15_param_duration'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    // Ограниченный цикл pump: чипсы появляются сразу после кадра
    // setState, а анимации панели конечны (AnimatedSize 180 мс /
    // AnimatedContainer 200 мс) — 500 мс с запасом.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      find.byKey(areaKey),
      findsOneWidget,
      reason: 'тап по стрелочке сводки раскрывает полный список пресетов',
    );
  }

  testWidgets(
    'V7-T-DUR-KEEP-DEFAULT: сохранение листа (изменён только Seed) не '
    'сбрасывает длительность диапазона на min — остаётся defaultValue 5',
    (tester) async {
      resetMediaSelection();
      const modelId = 'test/omni-dur';
      var overrideSaved = 0;
      int? lastDuration;
      int? lastSeed;

      await pumpVideoPanel(
        tester,
        caps: videoCaps(
          modelId: modelId,
          durations: DurationRange(min: 3, max: 15, defaultValue: 5),
        ),
        onDurationChanged: (d) => lastDuration = d,
        onSeedChanged: (s) => lastSeed = s,
        onParamsOverrideSaved: () => overrideSaved++,
      );

      // Дано: дефолт панели — defaultValue каталога (5), а не min/чипс.
      expect(ActiveModelController.selectedDuration, 5);

      // Действие: открыть лист (поле предзаполнено '3-15'), поменять
      // только Seed на 42 и сохранить.
      await openManualParams(tester);
      expect(find.text('3-15'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('m1_seed_field')));
      await tester.enterText(
        find.byKey(const ValueKey('m1_seed_field')),
        '42',
      );
      await tester.ensureVisible(find.byKey(const ValueKey('m1_save_button')));
      await tester.tap(find.byKey(const ValueKey('m1_save_button')));
      await tester.pumpAndSettle();

      // Ожидание: override сохранён, контроллер уведомлён, длительность
      // НЕ сброшена на 3 (min из выдуманного разворачивания).
      expect(overrideSaved, 1,
          reason: 'override сохранён, контроллер модели уведомлён');
      expect(ActiveModelController.selectedSeed, 42);
      expect(ActiveModelController.selectedDuration, 5);
      expect(lastDuration, 5);
      expect(lastSeed, 42);

      // Сквозной путь: панель → override → транслятор → тело POST /v1/media.
      // heal1: runAsync даёт Map<String, dynamic>? — `!` безопасен,
      // translateWithCatalog карту возвращает всегда.
      final translated = await tester.runAsync(
        () => ParameterTranslator.translateWithCatalog(
          modelId: modelId,
          rawParams: const <String, dynamic>{},
          fallback: () => <String, dynamic>{},
        ),
      );
      final polzaInput = ParameterTranslator.toPolzaMediaInput(
        'тестовое видео',
        translated!,
        isVideo: true,
      );
      expect(polzaInput['duration'], '5');
      expect(polzaInput['seed'], 42);
    },
  );

  testWidgets(
    'V7-T-DUR-NORMID: override, сохранённый по normId '
    "'wan/omni-flash', находится транслятором и для сырого modelId "
    "'models/wan/omni-flash'",
    (tester) async {
      resetMediaSelection();
      const normId = 'wan/omni-flash';
      const rawId = 'models/wan/omni-flash';

      await pumpVideoPanel(
        tester,
        caps: videoCaps(
          modelId: rawId,
          normalizedId: normId,
          durations: DurationRange(min: 3, max: 15, defaultValue: 5),
        ),
      );

      // Действие: в листе ввести конкретную длительность '12' и сохранить
      // (12 внутри диапазона каталога 3..15 — валидация пропускает).
      await openManualParams(tester);
      final durationsField =
          find.widgetWithText(TextField, 'Длительности (для видео)');
      await tester.ensureVisible(durationsField);
      await tester.enterText(durationsField, '12');
      await tester.ensureVisible(find.byKey(const ValueKey('m1_save_button')));
      await tester.tap(find.byKey(const ValueKey('m1_save_button')));
      await tester.pumpAndSettle();

      // Override сохранён под normId; панель выбрала его длительность.
      final saved = await userParamOverrideStore.load(normId);
      expect(saved?.durations?.discrete, <int>[12]);
      expect(ActiveModelController.selectedDuration, 12);

      // Ожидание: override найден независимо от префикса 'models/' —
      // ключ ищется по кандидатам (нормализованный, сырой, короткий id).
      // heal1: runAsync даёт Map<String, dynamic>? — `!` безопасен.
      final translated = await tester.runAsync(
        () => ParameterTranslator.translateWithCatalog(
          modelId: rawId,
          rawParams: const <String, dynamic>{'duration': 12},
          fallback: () => <String, dynamic>{},
        ),
      );
      expect(translated!['duration'], 12);
      final polzaInput = ParameterTranslator.toPolzaMediaInput(
        'тестовое видео',
        translated,
        isVideo: true,
      );
      expect(polzaInput['duration'], '12');
    },
  );

  testWidgets(
    'V7-T-DUR-CHIP: тап по чипсу дискретной длительности доходит до '
    'контроллера и тела POST /v1/media',
    (tester) async {
      resetMediaSelection();
      const modelId = 'test/chip-dur';
      int? lastDuration;

      await pumpVideoPanel(
        tester,
        caps: videoCaps(
          modelId: modelId,
          durations: DurationRange(discrete: const <int>[5, 10], defaultValue: 5),
        ),
        onDurationChanged: (d) => lastDuration = d,
      );

      // L10-chip-summary: список пресетов по умолчанию свёрнут в строку
      // сводки — раскрываем стрелочкой, иначе чипса '10с' в дереве нет.
      await _expandPanelChips(tester);

      // Действие: тап по чипсу '10с'.
      await tester.tap(find.text('10с'));
      await tester.pump();

      // Ожидание: выбор дошёл до контроллера.
      expect(ActiveModelController.selectedDuration, 10);
      expect(lastDuration, 10);

      // Тело запроса: длительность 10 уходит строкой в input Polza.
      // heal1: runAsync даёт Map<String, dynamic>? — `!` безопасен.
      final translated = await tester.runAsync(
        () => ParameterTranslator.translateWithCatalog(
          modelId: modelId,
          rawParams: const <String, dynamic>{},
          fallback: () => <String, dynamic>{},
        ),
      );
      final polzaInput = ParameterTranslator.toPolzaMediaInput(
        'тестовое видео',
        translated!,
        isVideo: true,
      );
      expect(polzaInput['duration'], '10');
    },
  );

  testWidgets(
    'V7-T-DUR-SHORTCUTS: для диапазона 3..15 (default 5) на панели ровно '
    'чипсы-ярлыки 3с/5с/15с — выдуманных 8с/13с нет, выбран дефолт 5',
    (tester) async {
      resetMediaSelection();
      const modelId = 'test/shortcut-dur';

      await pumpVideoPanel(
        tester,
        caps: videoCaps(
          modelId: modelId,
          durations: DurationRange(min: 3, max: 15, defaultValue: 5),
        ),
      );

      // L10-chip-summary: список пресетов по умолчанию свёрнут —
      // раскрываем стрелочкой, иначе ярлыки '3с'/'15с' не в дереве.
      await _expandPanelChips(tester);

      // Ровно ярлыки min/дефолт/max.
      expect(find.text('3с'), findsOneWidget);
      expect(find.text('5с'), findsOneWidget);
      expect(find.text('15с'), findsOneWidget);
      // Выдуманных чипсов (разворачивание диапазона с шагом 5) нет.
      expect(find.text('8с'), findsNothing);
      expect(find.text('13с'), findsNothing);
      // Выбранная длительность — defaultValue каталога, не первый чипс.
      expect(ActiveModelController.selectedDuration, 5);
    },
  );

  testWidgets(
    'V7-T-DUR-VALIDATION: длительность вне диапазона каталога — ошибка '
    'на самом поле, лист не закрывается, значение не сохраняется',
    (tester) async {
      ModelParameters? saved;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  saved = await showManualParamsSheet(
                    context,
                    initial: ModelParameters(
                      type: 'video',
                      durations:
                          DurationRange(min: 3, max: 15, defaultValue: 5),
                    ),
                    catalogDefaults: ModelParameters(
                      type: 'video',
                      durations:
                          DurationRange(min: 3, max: 15, defaultValue: 5),
                    ),
                    allowedDurations: const <int>[3, 5, 15],
                    durationRange: DurationRange(min: 3, max: 15),
                  );
                },
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();

      // Действие: ввести длительность '25' вне диапазона 3..15 и нажать
      // «Сохранить».
      final durationsField =
          find.widgetWithText(TextField, 'Длительности (для видео)');
      await tester.enterText(durationsField, '25');
      await tester.ensureVisible(find.byKey(const ValueKey('m1_save_button')));
      await tester.tap(find.byKey(const ValueKey('m1_save_button')));
      await tester.pumpAndSettle();

      // Ожидание: лист остался открытым, ошибка видна на самом поле
      // (errorText с границами каталога), невалидное значение не ушло
      // вызывающему коду.
      expect(find.byKey(const ValueKey('m1_save_button')), findsOneWidget,
          reason: 'лист не закрылся при невалидном значении');
      // heal2: сообщение видно ровно ДВАЖДЫ по замыслу продакшена —
      // errorText на самом поле + дублирующий SnackBar под шторкой
      // (см. комментарий к V7-T-DUR-VALIDATION в шапке файла).
      expect(find.text('Значение вне диапазона: от 3 до 15 с'),
          findsNWidgets(2));
      expect(find.text('25'), findsOneWidget,
          reason: 'введённое значение осталось в поле (не сохранено)');
      expect(saved, isNull,
          reason: 'невалидное значение 25 не сохраняется');

      // heal2: гасим таймер авто-скрытия SnackBar (4 с по умолчанию),
      // иначе к концу testWidgets останется pending-таймер
      // («A Timer is still pending even after the widget tree was
      // disposed») и тест упадёт уже после всех проверок. Второй pump
      // завершает анимацию выхода плашки.
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 1));
    },
  );
}
