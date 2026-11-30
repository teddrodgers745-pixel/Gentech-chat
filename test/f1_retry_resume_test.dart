// Copyright (c) 2026 Minkail. All rights reserved.
//
// F1-retry-resume: повтор после сетевой ошибки ОПРОСА возобновляет
// ТУ ЖЕ задачу (тот же jobId) — без нового POST /v1/media и без новой
// резервации. Запись задачи переживает сетевую ошибку (не удаляется
// из ActiveJobsStore) и подхватывается restorePendingJobs/resumeJob.
//
// F1-fix-tests-heal1: TestWidgetsFlutterBinding (нужен для мока канала
// path_provider — JSONL-лог задачи) подменяет ГЛОБАЛЬНЫЕ HttpOverrides
// заглушкой HttpClient: любой HTTP-запрос возвращал бы 400 и не ходил
// бы в сеть. Поэтому тесты с живыми локальными HttpServer выполняются
// в зоне с настоящими HttpOverrides — HttpOverrides.runWithHttpOverrides
// (зона приоритетнее глобального override). Без этого POST /media
// возвращал 400, не доходя до тестового сервера, и тест висел на
// `await created.future` до таймаута.
//
// F1-fix-tests-2: фикстура F1-T-NETWORK-POLL-KEEPS-RECORD больше не
// отвечает 404 на GET-опросы. Гонка «первый опрос vs server.close»
// давала недетерминизм: если опрос успевал достучаться до живого
// сервера, все пути опроса получали 404, что исполнитель КОРРЕКТНО
// трактует как фатальную ошибку «Задача не найдена (404/405)» (запись
// удаляется) — а тест требует транзиентный сценарий «сеть рвётся»
// (JobStatusUnknown, запись жива). Теперь опрос вообще не отвечает:
// соединение принимается, ответа нет до force-close — исполнитель
// гарантированно получает сетевую ошибку опроса.
//
// F1-fix-tests-2-heal1: в предыдущей версии обработчика использовался
// несуществующий конструктор `Completer<void>.never()` (его нет в
// dart:async, падала зелёная сборка на flutter analyze). Правильный
// идиом «будущее, которое никогда не завершится» — незаполняемый
// комплитер: незавершённый Completer ждётся вечно, соединение висит
// открытым до force-close сервера тестом.
//
// F1-fix-tests-2-heal2: зона с настоящими HttpOverrides сама по себе
// НЕ спасала: настоящий HttpClient нельзя создать внутри зоны с
// HttpOverrides через factory HttpClient() — factory вызывает
// HttpOverrides.current.createHttpClient(), то есть рекурсию. Прежняя
// версия кэшировала клиент полем `final HttpClient _client =
// HttpClient()` — поле инициализировалось при конструировании
// _RealHttpOverrides как АРГУМЕНТА runWithHttpOverrides, то есть ещё
// ДО входа в нашу зону и ПОД глобальной заглушкой TestWidgetsFlutterBinding
// (binding ставит HttpOverrides.global = _MockHttpOverrides в момент
// ensureInitialized; заглушка отвечает 400 на всё). В результате
// «настоящая» зона раздавала всем запросам заглушку: каждый
// POST/GET завершался 400 с пустым телом, тестовый сервер не
// достигался, исполнитель бесконечно считал задачу «в процессе», и
// оба теста падали по TimeoutException после 2 минут.
//
// F1-fix-tests-3: в Dart 3.9 (Flutter 3.35.7) у статического
// HttpOverrides.global УДАЛЁН ГЕТТЕР — остался только сеттер
// («no getter» в dart:io API; чтение доступно лишь через zone-aware
// HttpOverrides.current, у которого наоборот нет сеттера). Прежний
// `final saved = HttpOverrides.global` падал на flutter analyze:
// undefined_getter 'global'. Клиент стал создаваться через
// runWithHttpOverrides с подклассом, который наследует БАЗОВУЮ
// реализацию HttpOverrides.createHttpClient — по документации dart:io
// она возвращает НАСТОЯЩИЙ HttpClient (не заглушку и не рекурсию
// factory). Такой способ не зависит ни от состояния global, ни от
// порядка инициализации binding.
//
// F1-fix-tests-3-heal1: fix-tests-3 кэшировал ЕДИНСТВЕННЫЙ настоящий
// HttpClient статически и раздавал его всем http.Client() зоны. Это
// ломало ПОСЛЕДОВАТЕЛЬНОСТЬ тестов файла: исполнитель генерации
// владеет своим клиентом и в finally делает client.close()
// (AsyncJobExecutor.run и .resume) — а его клиент был ОБЩИМ
// закэшированным. Первый же тест (F1-T-RESUME-SAME-JOB) закрывал кэш
// в самом конце, и во втором тесте (F1-T-NETWORK-POLL-KEEPS-RECORD)
// POST /media выполнялся уже на ЗАКРЫТОМ клиенте: запрос навсегда не
// доходил до тестового сервера (в логе упавшего шага только
// '[PolzaVideo] create: ...', ни одного 'AsyncJobExecutor CREATE ...'),
// created.future не завершался, и фикстура падала по TimeoutException
// (2 минуты). Таймауты запросов (60 с) не спасали: не-polza путь
// _createJob перебирает 5 резервных путей, по 60 с на каждый —
// суммарно дольше таймаута теста.
//
// Исправление: кэш удалён. Каждый HttpClient() внутри зоны получает
// СОБСТВЕННЫЙ настоящий клиент: _RealHttpOverrides.createHttpClient
// делегирует базовой реализации dart:io (super.createHttpClient) —
// она конструирует настоящий клиент НАПРЯМУЮ, без рекурсии factory
// HttpClient() (рекурсия возникает только при вызове factory ВНУТРИ
// createHttpClient; super.createHttpClient её не выполняет — это
// подтверждено тем, что именно через базовую реализацию был создан
// кэшированный клиент, на котором зелёно прошёл F1-T-RESUME-SAME-JOB
// в fix-tests-3). Владельцы (исполнители) продолжают закрывать
// только свои клиенты — общий закрываемый ресурс исчез вместе с кэшем.
//
// J4-dns-poll: бюджет транзиентных повторов опроса поднят с 3 (~12 с
// выдержки) до 12 повторов с капом паузы 8 с (~84 с выдержки) —
// временная потеря сети/DNS на 30–60 с больше не убивает опрос живой
// задачи. Новые проверки: J4-T-DNS-BLIP-FAST (каркас опроса, сжатые
// паузы), J4-T-DNS-BLIP (живой ImagesApiExecutor против локального
// сервера, сеть «рвётся» на ~30 с и возвращается), J4-T-REAL-FAILURE
// (failed-статус показывается карточкой ошибки и повторами не
// проглатывается). Приёмка J4-T-RESUME («Повторить» продолжает опрос
// ТОГО ЖЕ jobId без нового POST) доказана существующим
// F1-T-RESUME-SAME-JOB — после правки он обязан остаться зелёным.
//
// J4-fix-tests-1: тайминги F1-T-NETWORK-POLL-KEEPS-RECORD пересчитаны
// под новый бюджет: сдача опроса после непрерывного сбоя сети теперь
// наступает примерно через 84 с на фазу (12 повторов, паузы
// 2/4/6/8·9 с), фаз две (сдача + повтор по сохранённому jobId) —
// ожидание поднято с 90 до 200 с, таймаут теста с 2 до 6 минут.
//
// V7-video-lifecycle: жизненный цикл видео-задачи. Новые проверки:
// V7-T-NO-DOUBLE-POLLER (restorePendingJobs не запускает второй
// параллельный поллер для задачи, которая уже опрашивается в текущем
// процессе — AsyncJobExecutor.isJobActive) и V7-T-429-KEEPS-JOB
// (429/503 при опросе УЖЕ созданной задачи — транзиентные сбои
// опроса: запись НЕ удаляется из ActiveJobsStore, задача завершается
// GenCompleted; раньше 429 давал фатальный RateLimited и удаление
// оплаченной задачи, а 400 — фатальный исход, 408/5xx — бесконечный
// indeterminate-прогресс до JobTimeout).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gentech_chat/core/generation/active_jobs_store.dart';
import 'package:gentech_chat/core/generation/async_job_executor.dart';
import 'package:gentech_chat/core/generation/generation_event.dart';
import 'package:gentech_chat/core/generation/generation_request.dart';
import 'package:gentech_chat/core/generation/generation_service.dart';
import 'package:gentech_chat/core/generation/images_api_executor.dart';
import 'package:gentech_chat/core/generation/media_status_poller.dart';
import 'package:gentech_chat/core/generation/model_type_override_store.dart'
    show ModelTypes;
import 'package:gentech_chat/core/models/gen_error.dart';

/// HttpOverrides зоны с живыми локальными HttpServer: каждый
/// `HttpClient()` внутри зоны получает СОБСТВЕННЫЙ настоящий клиент
/// через базовую реализацию dart:io — [super.createHttpClient]
/// конструирует настоящий клиент напрямую (не заглушку binding и не
/// рекурсию factory HttpClient(), которая шла бы через
/// HttpOverrides.current).
///
/// F1-fix-tests-3-heal1: раньше здесь кэшировался единственный
/// статический HttpClient, созданный в main() до инициализации
/// binding, и ВСЕ http.Client() зоны разделяли его. Исполнитель
/// генерации владеет своим клиентом и в finally вызывает
/// client.close(): закрывался ОБЩИЙ кэшированный HttpClient, и все
/// запросы СЛЕДУЮЩЕГО теста файла выполнялись на закрытом клиенте —
/// POST /media навсегда не доходил до тестового сервера, и фикстура
/// F1-T-NETWORK-POLL-KEEPS-RECORD падала по TimeoutException
/// (2 минуты). Кэш удалён: свежий настоящий клиент на каждый
/// HttpClient(), владелец закрывает только свой.
class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  // F1-fix-tests-3-heal1: предварительное создание клиента ДО
  // TestWidgetsFlutterBinding.ensureInitialized() больше не требуется —
  // каждый HttpClient() в зоне с _RealHttpOverrides получает
  // собственный настоящий клиент (см. комментарий у класса).
  // Раньше здесь вызывался _RealHttpOverrides.createRealHttpClient().
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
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
    'F1-T-RESUME-SAME-JOB: повтор возобновляет тот же jobId '
    'БЕЗ нового POST /media (без новой резервации)',
    () async {
      // Живой локальный сервер: нужен настоящий HttpClient (зона с
      // реальными HttpOverrides), а не заглушка binding (400 на всё).
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          final server =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final base = 'http://127.0.0.1:${server.port}';
          var createPosts = 0;
          var pollGets = 0;

          server.listen((request) async {
            final path = request.uri.path;
            if (request.method == 'POST') {
              // Создание новой задачи (в этой проверке его быть НЕ должно).
              createPosts++;
              await utf8.decoder.bind(request).join();
              request.response.write(
                jsonEncode(<String, dynamic>{
                  'id': 'job-f1-77',
                  'status': 'queued',
                }),
              );
              await request.response.close();
              return;
            }
            if (path == '/media/job-f1-77') {
              // Опрос ТОЙ ЖЕ задачи: только GET, никаких повторных созданий.
              pollGets++;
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
            // Задача «уже создана раньше»: запись живёт в ActiveJobsStore
            // (сеть оборвалась во время ОПРОСА, запись не удалялась).
            await ActiveJobsStore.instance.save(AsyncJobRecord(
              jobId: 'job-f1-77',
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/seedance-480p',
              prompt: 'тестовое видео',
            ));

            final events = <GenerationEvent>[];
            final service = GenerationService();
            await for (final ev in service.resumeJob(
              'job-f1-77',
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/seedance-480p',
              prompt: 'тестовое видео',
            )) {
              events.add(ev);
            }

            // Новая задача НЕ создаётся: POST /media не выполнялся вовсе,
            // повторного списания нет.
            expect(
              createPosts,
              0,
              reason:
                  'повтор после сетевой ошибки не должен делать POST /media',
            );
            // Опрос идёт по ТОМУ ЖЕ jobId.
            expect(pollGets, greaterThan(0));
            final progress = events.whereType<GenProgress>().toList();
            expect(progress, isNotEmpty);
            expect(progress.first.jobId, 'job-f1-77');
            // Задача завершается тем же jobId (видео материализовано/ссылка).
            final completed = events.whereType<GenCompleted>().toList();
            expect(completed, isNotEmpty);
            expect(completed.first.jobId, 'job-f1-77');
            // После завершения запись убрана из хранилища.
            final jobsAfter = await ActiveJobsStore.instance.loadAll();
            expect(jobsAfter.any((j) => j.jobId == 'job-f1-77'), isFalse);
          } finally {
            await server.close(force: true);
          }
        },
        _RealHttpOverrides(),
      );
    },
    // Загрузка видео в артефакт и опрос по сети: запас на CI-машину.
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'F1-T-NETWORK-POLL-KEEPS-RECORD: сетевая ошибка опроса -> '
    'JobStatusUnknown с jobId, запись жива в ActiveJobsStore',
    () async {
      // Живой локальный сервер: нужен настоящий HttpClient (зона с
      // реальными HttpOverrides), а не заглушка binding (400 на всё).
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          final server =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final base = 'http://127.0.0.1:${server.port}';
          var createPosts = 0;
          final created = Completer<void>();
          StreamSubscription<GenerationEvent>? sub;

          server.listen((request) async {
            if (request.method == 'POST') {
              createPosts++;
              await utf8.decoder.bind(request).join();
              request.response.write(
                jsonEncode(<String, dynamic>{
                  'id': 'job-f1-88',
                  'status': 'queued',
                }),
              );
              await request.response.close();
              if (!created.isCompleted) created.complete();
              return;
            }
            // Сеть «рвётся» СРАЗУ после создания задачи: на GET-опросы
            // ответа НЕТ ВООБЩЕ (соединение принято, ответ не отправляется,
            // до force-close сервера ниже). Так исполнитель гарантированно
            // получает сетевую ошибку опроса, а не HTTP-ответ —
            // детерминированно, без гонки с server.close.
            //
            // F1-fix-tests-2-heal1: `Completer<void>.never()` не существует
            // в dart:async — незавершённый комплитер даёт то же поведение
            // «future, которое никогда не завершится».
            final never = Completer<void>();
            await never.future;
          });

          final events = <GenerationEvent>[];
          final service = GenerationService();
          final done = Completer<void>();
          try {
            sub = service.generate(GenerationRequest(
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/seedance-480p',
              messages: <Map<String, dynamic>>[
                <String, dynamic>{'role': 'user', 'content': 'тестовое видео'},
              ],
              stream: false,
              parameters: const <String, dynamic>{},
              routeHint: ModelTypes.video,
            )).listen(
              events.add,
              onDone: () {
                if (!done.isCompleted) done.complete();
              },
              onError: (Object _) {
                if (!done.isCompleted) done.complete();
              },
            );

            // Задача создана на сервере (ровно ОДИН POST), после чего
            // «рвётся сеть»: опрос больше не достукивается до провайдера
            // (DNS-подобный сбой — сервер недоступен, ответы не приходят).
            await created.future;
            await server.close(force: true);

            // J4-fix-tests-1: транзиентные повторы — паузы 2/4/6/8 с
            // (кап 8 с) на 12 повторов, сдача опроса ≈ 84 с после
            // начала сбоя. Ожидание поднято с 90 до 200 с.
            await done.future
                .timeout(const Duration(seconds: 200), onTimeout: () {});

            expect(
              createPosts,
              1,
              reason: 'ровно одна задача создана — двойной оплаты нет',
            );
            final failures = events.whereType<GenerationFailure>().toList();
            expect(failures, hasLength(1));
            final failure = failures.single;
            // Ошибка типизирована: задача ЖИВА у провайдера, «Повторить»
            // продолжит опрос той же задачи.
            expect(failure.error, isA<JobStatusUnknown>());
            expect(failure.jobId, 'job-f1-88');
            // Запись задачи ПЕРЕЖИЛА сетевую ошибку: не удалена из
            // ActiveJobsStore — восстановится и повтором (resumeJob),
            // и после перезапуска приложения (restorePendingJobs).
            final jobs = await ActiveJobsStore.instance.loadAll();
            expect(jobs.any((j) => j.jobId == 'job-f1-88'), isTrue);

            // Повтор по сохранённому jobId не создаёт новую задачу.
            final server2 =
                await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
            final base2 = 'http://127.0.0.1:${server2.port}';
            var createPosts2 = 0;
            server2.listen((request) async {
              if (request.method == 'POST') {
                createPosts2++;
                await utf8.decoder.bind(request).join();
              }
              request.response.write(
                jsonEncode(<String, dynamic>{
                  'status': 'completed',
                  'data': <String, dynamic>{
                    'url': '$base2/video.mp4',
                  },
                }),
              );
              await request.response.close();
            });
            try {
              final events2 = <GenerationEvent>[];
              final service2 = GenerationService();
              await for (final ev in service2.resumeJob(
                'job-f1-88',
                baseUrl: base,
                apiKey: 'fixture-key',
                model: 'polza-test/seedance-480p',
                prompt: 'тестовое видео',
              )) {
                events2.add(ev);
              }
              expect(createPosts2, 0,
                  reason: 'повтор не должен создавать новую задачу');
              expect(
                events2
                    .whereType<GenProgress>()
                    .any((e) => e.jobId == 'job-f1-88'),
                isTrue,
              );
            } finally {
              await server2.close(force: true);
            }
          } finally {
            await sub?.cancel();
          }
        },
        _RealHttpOverrides(),
      );
    },
    // J4-fix-tests-1: две фазы транзиентных повторов (сдача ≈ 84 с +
    // повтор по сохранённому jobId ≈ 84 с) — против дефолтных 30 с на
    // тест явный запас, чтобы не мигать на CI.
    timeout: const Timeout(Duration(minutes: 6)),
  );

  test(
    'F1-T-POLLER-TRANSIENT-RETRIES: сетевые сбои опроса '
    'переживаются БЕЗ создания новой задачи',
    () async {
      var calls = 0;
      final poller = MediaStatusPoller<String>(
        interval: const Duration(milliseconds: 1),
        maxAttempts: 3,
        maxTransientRetries: 2,
        transientBackoffBase: const Duration(milliseconds: 1),
        isCancelled: () => false,
      );
      final events = <String>[];
      // Каркас опроса сам НЕ останавливает стрим после успешной попытки:
      // «ещё выполняется» — тоже результат попытки, и опрос продолжается
      // до maxAttempts. Останавливать опрос обязан вызывающий код (как
      // AsyncJobExecutor._watch / ImagesApiExecutor._pollMediaState —
      // по готовому URL или фатальному коду); иначе первый же ответ
      // «в процессе» обрывал бы опрос, и живая задача умирала бы с
      // JobTimeout. Поэтому стрим потребляется как в исполнителе:
      // первый готовый ответ — остановка опроса.
      await for (final res in poller.poll((attempt) async {
        calls++;
        if (calls <= 2) {
          // Транзиентный сетевой сбой (DNS/обрыв): задача жива,
          // повторять надо ОПРОС, а не создавать новую задачу.
          throw const PollTransientFailure("Failed host lookup: 'polza.ai'");
        }
        return 'done-$attempt';
      })) {
        events.add(res);
        break;
      }

      // Оба сбоя пережиты ВНУТРИ первой логической попытки:
      // задача не пересоздавалась (номер попытки остался 1),
      // опрос дошёл до ответа.
      expect(events, <String>['done-1']);
      expect(calls, 3);

      // Исчерпание транзиентных повторов -> PollTransientFailure наружу:
      // исполнитель обязан отдать JobStatusUnknown и СОХРАНИТЬ запись
      // задачи (никаких новых POST /v1/media).
      var hardCalls = 0;
      final hardPoller = MediaStatusPoller<String>(
        interval: const Duration(milliseconds: 1),
        maxAttempts: 3,
        maxTransientRetries: 1,
        transientBackoffBase: const Duration(milliseconds: 1),
        isCancelled: () => false,
      );
      await expectLater(
        hardPoller.poll((attempt) async {
          hardCalls++;
          throw const PollTransientFailure('network down');
        }).toList(),
        throwsA(isA<PollTransientFailure>()),
      );
      expect(hardCalls, 2);
    },
  );

  test(
    'F1-T-CARD-TEXT: карточка сетевой ошибки опроса говорит '
    '«задача жива, повтор без нового списания»',
    () {
      const err = JobStatusUnknown(jobId: 'job-f1-88', details: 'dns');
      // Транзиентная сетевая ошибка отличается от провала задачи:
      // карточка обязана говорить, что задача продолжает выполняться
      // у провайдера, а повтор не списывает заново.
      expect(err.code, 'status_unknown');
      expect(err.message, contains('продолжает выполняться'));
      expect(err.message, contains('без нового списания'));
    },
  );

  test(
    'J4-T-DNS-BLIP-FAST: расширенный бюджет транзиентных повторов '
    'переживает серию DNS-сбоев (8 подряд) БЕЗ карточки ошибки',
    () async {
      // Пауза базовая заведомо БОЛЬШАЯ, кап — 1 мс: это одновременно
      // проверяет и сам кап (без него 8 повторов заняли бы 10+20+30+…
      // секунд и тест упал бы по таймауту), и работу бюджета.
      var calls = 0;
      final poller = MediaStatusPoller<String>(
        interval: const Duration(milliseconds: 1),
        maxAttempts: 3,
        maxTransientRetries: 12,
        transientBackoffBase: const Duration(seconds: 10),
        transientBackoffCap: const Duration(milliseconds: 1),
        isCancelled: () => false,
      );
      final results = <String>[];
      await for (final res in poller.poll((attempt) async {
        calls++;
        if (calls <= 8) {
          // Восемь подряд DNS-сбоев — вдвое больше, чем позволял
          // прежний бюджет (3 повтора = 4 запроса за попытку).
          throw const PollTransientFailure(
              "Failed host lookup: 'polza.ai'");
        }
        return 'image-url';
      })) {
        results.add(res);
        break;
      }
      expect(results, <String>['image-url']);
      expect(calls, 9);

      // Контраст: ПРЕЖНИЙ бюджет (3 повтора) на той же серии DNS-сбоев
      // сдаётся и бросает PollTransientFailure наружу — то есть именно
      // поднятый бюджет (а не кап паузы) спасает опрос.
      final oldBudgetPoller = MediaStatusPoller<String>(
        interval: const Duration(milliseconds: 1),
        maxAttempts: 3,
        maxTransientRetries: 3,
        transientBackoffBase: const Duration(milliseconds: 1),
        isCancelled: () => false,
      );
      await expectLater(
        oldBudgetPoller.poll((_) async {
          throw const PollTransientFailure("Failed host lookup: 'polza.ai'");
        }).toList(),
        throwsA(isA<PollTransientFailure>()),
      );
    },
  );

  test(
    'J4-T-DNS-BLIP: сеть недоступна ~30 секунд во время опроса статуса — '
    'опрос переживает сбой, картинка появляется, '
    'карточки «Статус задачи неизвестен» НЕТ',
    () async {
      // Живой ImagesApiExecutor против локального сервера (зона с
      // настоящими HttpOverrides). Опрос ранее созданной задачи
      // (resumeJobId) — точный сценарий J4: создание прошло, сеть
      // упала на опросе статуса.
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          final server =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final base = 'http://127.0.0.1:${server.port}';
          var pollGets = 0;
          DateTime? outageUntil;

          server.listen((request) async {
            final path = request.uri.path;
            if (request.method == 'GET' && path == '/media/job-j4-9') {
              pollGets++;
              final out = outageUntil;
              if (out != null && DateTime.now().isBefore(out)) {
                // «Сеть рвётся»: соединение принимается и сразу рвётся
                // без HTTP-ответа — исполнитель получает сетевую ошибку
                // (аналог DNS «Failed host lookup: polza.ai»).
                final socket = await request.response.detachSocket();
                socket.destroy();
                return;
              }
              // Сеть вернулась: статус задачи готов.
              request.response.write(jsonEncode(<String, dynamic>{
                'status': 'completed',
                'data': <String, dynamic>{'url': '$base/img.png'},
              }));
              await request.response.close();
              return;
            }
            if (path == '/img.png') {
              request.response.headers.contentType = ContentType.binary;
              request.response.add(List<int>.filled(32, 9));
              await request.response.close();
              return;
            }
            request.response.statusCode = 404;
            await request.response.close();
          });

          try {
            // Окно «сети нет»: ~30 секунд с момента первого опроса.
            // Прежний бюджет (3 повтора, суммарно ~12 с) сдался бы
            // внутри этого окна; новый (12 повторов, паузы 2..8 с)
            // обязан дождаться возврата сети.
            outageUntil = DateTime.now().add(const Duration(seconds: 30));

            final events = <GenerationEvent>[];
            final executor = ImagesApiExecutor(
              aspectRatio: '1:1',
              resumeJobId: 'job-j4-9',
            );
            await for (final ev in executor.run(GenerationRequest(
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/flux-image',
              messages: <Map<String, dynamic>>[
                <String, dynamic>{
                  'role': 'user',
                  'content': 'тестовое изображение',
                },
              ],
              stream: false,
              parameters: const <String, dynamic>{},
              routeHint: ModelTypes.image,
            ))) {
              events.add(ev);
            }

            final failures = events.whereType<GenerationFailure>().toList();
            expect(
              failures,
              isEmpty,
              reason: 'сбой сети ~30 с не должен убивать опрос живой задачи',
            );
            final completed = events.whereType<GenCompleted>().toList();
            expect(completed, isNotEmpty);
            expect(completed.first.jobId, 'job-j4-9');
            // Дискриминатор старого бага: прежний бюджет (3 повтора =
            // 4 запроса за попытку) сдавался при сбое ~12 с. Новый
            // бюджет обязан сделать БОЛЬШЕ запросов, чем позволял
            // старый, и дождаться возврата сети.
            expect(
              pollGets,
              greaterThanOrEqualTo(5),
              reason: 'опрос должен пережить больше транзиентных сбоев, '
                  'чем позволял прежний бюджет (3 повтора)',
            );
          } finally {
            await server.close(force: true);
          }
        },
        _RealHttpOverrides(),
      );
    },
    // Окно сбоя ~30 с + материализация картинки: запас на CI-машину.
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'J4-T-REAL-FAILURE: сервер вернул failed-статус задачи — '
    'карточка ошибки показывается корректно, повторы её НЕ проглатывают',
    () async {
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          final server =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final base = 'http://127.0.0.1:${server.port}';
          var pollGets = 0;

          server.listen((request) async {
            if (request.method == 'GET' &&
                request.uri.path == '/media/job-j4-fail') {
              pollGets++;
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
            final events = <GenerationEvent>[];
            final executor = ImagesApiExecutor(
              aspectRatio: '1:1',
              resumeJobId: 'job-j4-fail',
            );
            await for (final ev in executor.run(GenerationRequest(
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/flux-image',
              messages: <Map<String, dynamic>>[
                <String, dynamic>{
                  'role': 'user',
                  'content': 'тестовое изображение',
                },
              ],
              stream: false,
              parameters: const <String, dynamic>{},
              routeHint: ModelTypes.image,
            ))) {
              events.add(ev);
            }

            final failures = events.whereType<GenerationFailure>().toList();
            expect(failures, hasLength(1));
            final err = failures.single.error;
            // Фатальный провал задачи НЕ транзиентный: это не
            // JobStatusUnknown (повтор той же задачи), а честная ошибка.
            expect(err, isNot(isA<JobStatusUnknown>()));
            expect(err, isA<UnknownGenError>());
            // Фатальный статус не повторяется: ровно один GET-опрос —
            // расширенный бюджет транзиентных повторов его не глотает.
            expect(
              pollGets,
              1,
              reason: 'фатальный failed-статус не должен повторяться',
            );
            expect(
              events.whereType<GenCompleted>(),
              isEmpty,
              reason: 'проваленная задача не завершается картинкой',
            );
          } finally {
            await server.close(force: true);
          }
        },
        _RealHttpOverrides(),
      );
    },
  );

  test(
    'V7-T-NO-DOUBLE-POLLER: restorePendingJobs не запускает второй '
    'параллельный поллер для задачи, которая уже опрашивается',
    () async {
      // Задача «уже активно опрашивается в текущем процессе»: запись в
      // ActiveJobsStore + живой исполнитель, давший первый прогресс
      // (AsyncJobExecutor зарегистрирован в статической карте _active).
      final record = AsyncJobRecord(
        jobId: 'job-active-1',
        // Сознательно недоступный адрес: для этой проверки результат
        // опроса не важен — важен сам факт регистрации активного
        // исполнителя (isJobActive), который происходит ДО сетевого
        // обмена (resume ставит себя в _active до первого poll).
        baseUrl: 'http://127.0.0.1:1',
        apiKey: 'fixture-key',
        model: 'polza-test/seedance-480p',
        prompt: 'тестовое видео',
      );
      await ActiveJobsStore.instance.save(record);

      final service = GenerationService();
      final firstProgress = Completer<void>();
      final sub = service
          .resumeJob(
            'job-active-1',
            baseUrl: record.baseUrl,
            apiKey: record.apiKey,
            model: record.model,
            prompt: record.prompt,
          )
          .listen((_) {
            if (!firstProgress.isCompleted) firstProgress.complete();
          });
      await firstProgress.future.timeout(const Duration(seconds: 10));

      // Задача активно опрашивается в текущем процессе.
      expect(AsyncJobExecutor.isJobActive('job-active-1'), isTrue);

      // Возврат приложения из фона (AppLifecycleState.resumed):
      // восстановление НЕ должно создать второй параллельный поллер для
      // той же задачи — стрим восстановления завершается без событий.
      final restored = <GenerationEvent>[];
      await for (final ev in service.restorePendingJobs()) {
        restored.add(ev);
      }
      expect(
        restored,
        isEmpty,
        reason: 'для уже активной задачи второй поллер не запускается',
      );
      // Первый (живой) поллер продолжает работу.
      expect(AsyncJobExecutor.isJobActive('job-active-1'), isTrue);

      await sub.cancel();
    },
  );

  test(
    'V7-T-429-KEEPS-JOB: 429/503 при опросе живой задачи — транзиентные '
    'сбои: запись НЕ удаляется, задача завершается GenCompleted',
    () async {
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          final server =
              await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final base = 'http://127.0.0.1:${server.port}';
          var pollGets = 0;
          var served429 = false;
          var served503 = false;
          var recordAliveAt429 = false;
          var recordAliveAt503 = false;

          server.listen((request) async {
            final path = request.uri.path;
            if (request.method == 'POST') {
              // Создание задачи: одна оплаченная задача.
              await utf8.decoder.bind(request).join();
              request.response.write(
                jsonEncode(<String, dynamic>{
                  'id': 'job-429',
                  'status': 'queued',
                }),
              );
              await request.response.close();
              return;
            }
            if (path == '/media/job-429') {
              pollGets++;
              if (!served429) {
                // Первый ответ опроса: 429 Too Many Requests.
                served429 = true;
                recordAliveAt429 = (await ActiveJobsStore.instance.loadAll())
                    .any((j) => j.jobId == 'job-429');
                request.response.statusCode = 429;
                await request.response.close();
                return;
              }
              if (!served503) {
                // Второй ответ: 503 (5xx — тоже транзиентный).
                served503 = true;
                recordAliveAt503 = (await ActiveJobsStore.instance.loadAll())
                    .any((j) => j.jobId == 'job-429');
                request.response.statusCode = 503;
                await request.response.close();
                return;
              }
              // Третий запрос: задача готова.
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
            final events = <GenerationEvent>[];
            final service = GenerationService();
            await for (final ev in service.generate(GenerationRequest(
              baseUrl: base,
              apiKey: 'fixture-key',
              model: 'polza-test/seedance-480p',
              messages: <Map<String, dynamic>>[
                <String, dynamic>{'role': 'user', 'content': 'тестовое видео'},
              ],
              stream: false,
              parameters: const <String, dynamic>{},
              routeHint: ModelTypes.video,
            ))) {
              events.add(ev);
            }

            // Оба транзиентных ответа (429, 503) действительно были.
            expect(served429, isTrue);
            expect(served503, isTrue);
            // Дискриминатор старого бага: в момент 429/503 запись задачи
            // ещё жива в ActiveJobsStore (раньше 429 трактовался как
            // фатальный код — оплаченная задача удалялась).
            expect(
              recordAliveAt429,
              isTrue,
              reason: 'запись задачи не должна удаляться на 429',
            );
            expect(
              recordAliveAt503,
              isTrue,
              reason: 'запись задачи не должна удаляться на 503',
            );
            // 429/503 не превратились в карточку ошибки: опрос пережил
            // оба сбоя и дошёл до завершения задачи.
            final failures = events.whereType<GenerationFailure>().toList();
            expect(
              failures,
              isEmpty,
              reason: '429/503 при опросе живой задачи — транзиентные сбои, '
                  'а не фатальный исход',
            );
            final completed = events.whereType<GenCompleted>().toList();
            expect(completed, isNotEmpty);
            expect(completed.first.jobId, 'job-429');
            // Опрос сделал минимум три запроса: 429, 503, completed.
            expect(pollGets, greaterThanOrEqualTo(3));
          } finally {
            await server.close(force: true);
          }
        },
        _RealHttpOverrides(),
      );
    },
    // Создание + два транзиентных повтора (паузы 2 и 4 с) + скачивание
    // видео: запас на CI-машину.
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
