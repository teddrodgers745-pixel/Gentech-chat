// Живые тесты I1-image-job-persistence: задачи генерации картинок
// сохраняются в ActiveJobsStore (kind 'image') и возобновляются после
// перезапуска БЕЗ нового POST /v1/media.
//
// Используется РЕАЛЬНЫЙ локальный HTTP-сервер (HttpServer.bind):
// ImagesApiExecutor (dio) и AsyncJobExecutor (http.Client) ходят в него
// по сети, как в бою. Тела ответов повторяют документированный контракт
// Polza Media API (api-reference/media/create.md, api-reference/media/status.md).
//
// I1-image-job-persistence-heal2 (CI run 46992174917, шаг Run tests):
// I1-T-SAVE / I1-T-RESUME-NO-POST / I1-T-PROGRESS падали
// («Expected: not null / Actual: null», «pollCalls == 0»), потому что
// локальный _MediaServer НЕ получал ни одного запроса. Причина —
// TestWidgetsFlutterBinding.ensureInitialized() в setUp: биндинг
// flutter_test подменяет HTTP-слой, и ВСЕ исходящие запросы
// (dio/http.Client) получают заглушку со статусом 400 без сетевого
// обращения — это прямым текстом сказано в предупреждении из лога CI:
// «all HTTP requests will return status code 400, and no network
// request will actually be made. To test code that needs an HttpClient,
// provide your own HttpClient implementation to the code under test».
// Прод-код не виноват: тот же путь с живым сервером в
// f1_seedance_restore_test.dart зелёный — там тело выполняется в зоне
// HttpOverrides.runWithHttpOverrides с НАСТОЯЩИМ клиентом. Тот же приём
// применён здесь: сетевые тела всех пяти тестов обёрнуты в
// HttpOverrides.runWithHttpOverrides(..., _RealHttpOverrides()), где
// _RealHttpOverrides.createHttpClient возвращает базовую реализацию
// dart:io — dio и http.Client ходят в _MediaServer по-настоящему.
// Продакшен-код (ImagesApiExecutor / GenerationService /
// ActiveJobsStore / AsyncJobRecord) не менялся.
//
// ignore_for_file: avoid_relative_lib_imports

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../lib/core/generation/active_jobs_store.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/generation/generation_request.dart';
import '../lib/core/generation/generation_service.dart';
import '../lib/core/generation/images_api_executor.dart';

/// HttpOverrides зоны с живым локальным HttpServer: каждый HttpClient(),
/// созданный внутри зоны (dio, http.Client), получает собственный
/// настоящий клиент через базовую реализацию dart:io — тем самым
/// обходится подмена HTTP-слоя от TestWidgetsFlutterBinding.
/// Тот же паттерн, что в f1_seedance_restore_test.dart.
class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

/// Один шаг очереди опроса: HTTP-статус и тело ответа.
class _Step {
  final int status;
  final String body;
  const _Step(this.status, this.body);
}

/// Локальный сервер Polza-подобного Media API.
///  * POST <любой путь> — создание задачи (считается счётчиком postCalls);
///  * GET .../media/<jobId> — опрос статуса (очередь шагов, последний
///    повторяется);
///  * прочие GET (готовые медиа-файлы) — 404: материализация артефакта
///    корректно вернёт null, событие GenCompleted отдаст удалённый URL.
class _MediaServer {
  HttpServer? _server;
  String baseUrl = '';

  int postCalls = 0;
  int pollCalls = 0;
  int _stepIndex = 0;
  String createBody = '{"id":"job","status":"pending"}';
  final List<_Step> _steps = <_Step>[];

  static Future<_MediaServer> start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server = _MediaServer._()
      .._server = s
      ..baseUrl = 'http://127.0.0.1:${s.port}';
    s.listen(server._handle, onError: (_) {});
    return server;
  }

  _MediaServer._();

  void setPollSteps(List<_Step> steps) {
    _steps
      ..clear()
      ..addAll(steps);
    _stepIndex = 0;
  }

  Future<void> close() async {
    await _server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    if (req.method == 'POST') {
      postCalls++;
      await req.drain<void>();
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(createBody);
      await req.response.close();
      return;
    }
    if (req.uri.path.contains('/media/')) {
      pollCalls++;
      final _Step step;
      if (_steps.isEmpty) {
        step = const _Step(200, '{"status":"processing"}');
      } else if (_stepIndex < _steps.length - 1) {
        step = _steps[_stepIndex++];
      } else {
        step = _steps.last;
      }
      req.response.statusCode = step.status;
      req.response.headers.contentType = ContentType.json;
      req.response.write(step.body);
      await req.response.close();
      return;
    }
    req.response.statusCode = 404;
    await req.response.close();
  }
}

GenerationRequest _imageRequest(String base) => GenerationRequest(
      baseUrl: base,
      apiKey: 'test-key',
      model: 'test-image-model',
      messages: <Map<String, dynamic>>[
        <String, dynamic>{'role': 'user', 'content': 'нарисуй кота'},
      ],
    );

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('I1-T-SAVE: при создании async-задачи картинки запись '
      'появляется в ActiveJobsStore (kind image, progress 10)', () async {
    // I1-heal2: сетевое тело — в зоне настоящего HttpClient (см. шапку).
    await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
      final server = await _MediaServer.start();
      try {
        server.createBody = '{"id":"job-img-1","status":"pending"}';
        server.setPollSteps(const <_Step>[
          _Step(200, '{"id":"job-img-1","status":"processing"}'),
        ]);
        final executor = ImagesApiExecutor();
        AsyncJobRecord? saved;
        await for (final ev in executor.run(_imageRequest(server.baseUrl))) {
          if (ev is GenProgress) {
            final jobs = await ActiveJobsStore.instance.loadAll();
            for (final j in jobs) {
              if (j.jobId == 'job-img-1') saved = j;
            }
            break;
          }
        }
        expect(
          saved,
          isNotNull,
          reason: 'запись картинки должна появиться в ActiveJobsStore '
              'сразу после создания задачи (первое событие прогресса)',
        );
        expect(saved!.kind, 'image');
        expect(saved.jobId, 'job-img-1');
        expect(saved.model, 'test-image-model');
        expect(saved.prompt, 'нарисуй кота');
        expect(saved.progress, 10);
        // Запись живёт в хранилище, пока задача не завершена и не отменена.
        final after = await ActiveJobsStore.instance.loadAll();
        expect(
          after.any((j) => j.jobId == 'job-img-1' && j.kind == 'image'),
          isTrue,
        );
      } finally {
        await server.close();
      }
    }, _RealHttpOverrides());
  });

  test('I1-T-RESUME-NO-POST: возобновление image-записи идёт опросом '
      'БЕЗ нового POST /v1/media, GenCompleted несёт вид задачи',
      () async {
    // I1-heal2: сетевое тело — в зоне настоящего HttpClient (см. шапку).
    await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
      final server = await _MediaServer.start();
      try {
        // Создание задачи запрещено: любой POST — «не должен вызываться».
        server.createBody = '{"error":"POST не должен вызываться"}';
        server.setPollSteps(<_Step>[
          _Step(
            200,
            '{"id":"job-res-1","status":"completed",'
                '"url":"${server.baseUrl}/img.png"}',
          ),
        ]);
        await ActiveJobsStore.instance.save(AsyncJobRecord(
          kind: AsyncJobRecord.kindImage,
          jobId: 'job-res-1',
          baseUrl: server.baseUrl,
          apiKey: 'test-key',
          model: 'test-image-model',
          prompt: 'нарисуй кота',
          progress: 10,
        ));

        final events =
            await GenerationService().restorePendingJobs().toList();

        // POST /v1/media не выполнялся — опрос идёт по той же задаче.
        expect(server.postCalls, 0);
        expect(server.pollCalls, greaterThan(0));

        final completed = events.whereType<GenCompleted>().toList();
        expect(completed, isNotEmpty);
        final done = completed.first;
        expect(done.jobId, 'job-res-1');
        // Вид задачи донесён до потребителя (приёмка п.3).
        expect(done.kind, 'image');
        // Результат — картинка: удалённая ссылка либо локальный артефакт.
        expect(
          done.remoteUrl.contains('/img.png') || done.localPath.isNotEmpty,
          isTrue,
          reason: 'GenCompleted должен нести ссылку на картинку',
        );
        // Завершённая задача удалена из хранилища.
        final jobs = await ActiveJobsStore.instance.loadAll();
        expect(jobs.any((j) => j.jobId == 'job-res-1'), isFalse);
      } finally {
        await server.close();
      }
    }, _RealHttpOverrides());
  });

  test('I1-T-PROGRESS: прогресс опроса пишется в хранилище и растёт, '
      'запись не теряется',
      timeout: const Timeout(Duration(minutes: 3)), () async {
    // I1-heal2: сетевое тело — в зоне настоящего HttpClient (см. шапку).
    await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
      final server = await _MediaServer.start();
      try {
        server.setPollSteps(<_Step>[
          const _Step(200, '{"id":"job-prog-1","status":"processing"}'),
          const _Step(200, '{"id":"job-prog-1","status":"processing"}'),
          _Step(
            200,
            '{"id":"job-prog-1","status":"completed",'
                '"url":"${server.baseUrl}/img2.png"}',
          ),
        ]);
        await ActiveJobsStore.instance.save(AsyncJobRecord(
          kind: AsyncJobRecord.kindImage,
          jobId: 'job-prog-1',
          baseUrl: server.baseUrl,
          apiKey: 'test-key',
          model: 'test-image-model',
          prompt: 'нарисуй кота',
          progress: 10,
        ));

        final observed = <double>[];
        await for (final ev in ImagesApiExecutor(resumeJobId: 'job-prog-1')
            .run(_imageRequest(server.baseUrl))) {
          if (ev is GenProgress) {
            final jobs = await ActiveJobsStore.instance.loadAll();
            for (final j in jobs) {
              if (j.jobId == 'job-prog-1') observed.add(j.progress);
            }
          }
          if (ev is GenCompleted) break;
        }
        expect(observed, isNotEmpty);
        // Первое чтение — сохранённый при создании прогресс.
        expect(observed.first, 10);
        // На каждом шаге запись жива, прогресс не откатывается.
        for (var i = 1; i < observed.length; i++) {
          expect(
            observed[i],
            greaterThanOrEqualTo(observed[i - 1]),
            reason: 'прогресс в хранилище не должен откатываться',
          );
        }
        // Опрос реально обновлял запись (10 -> 12 -> 14 ...).
        expect(observed.last, greaterThan(10),
            reason: 'updateProgress должен писать растущий прогресс опроса');
      } finally {
        await server.close();
      }
    }, _RealHttpOverrides());
  });

  test('I1-T-REMOVE: фатальная ошибка опроса удаляет запись картинки '
      'из хранилища', () async {
    // I1-heal2: сетевое тело — в зоне настоящего HttpClient (см. шапку).
    await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
      final server = await _MediaServer.start();
      try {
        server.setPollSteps(const <_Step>[
          _Step(404, '{"error":{"message":"Задача не найдена"}}'),
        ]);
        await ActiveJobsStore.instance.save(AsyncJobRecord(
          kind: AsyncJobRecord.kindImage,
          jobId: 'job-fatal-1',
          baseUrl: server.baseUrl,
          apiKey: 'test-key',
          model: 'test-image-model',
          prompt: 'нарисуй кота',
          progress: 10,
        ));
        final events = await ImagesApiExecutor(resumeJobId: 'job-fatal-1')
            .run(_imageRequest(server.baseUrl))
            .toList();
        final failure = events.whereType<GenerationFailure>().toList();
        expect(failure, isNotEmpty,
            reason: 'фатальный код опроса должен прийти ошибкой');
        final jobs = await ActiveJobsStore.instance.loadAll();
        expect(jobs.any((j) => j.jobId == 'job-fatal-1'), isFalse,
            reason: 'запись мёртвой задачи удаляется из хранилища');
      } finally {
        await server.close();
      }
    }, _RealHttpOverrides());
  });

  test('I1-T-OLD-RECORD-VIDEO: старая запись БЕЗ kind читается как '
      'video и возобновляется через AsyncJobExecutor (видео не сломано)',
      () async {
    // I1-heal2: сетевое тело — в зоне настоящего HttpClient (см. шапку).
    await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
      final server = await _MediaServer.start();
      try {
        server.setPollSteps(<_Step>[
          _Step(
            200,
            '{"id":"job-old-video","status":"completed",'
                '"video_url":"${server.baseUrl}/video.mp4"}',
          ),
        ]);
        // Старый формат: запись БЕЗ поля kind в SharedPreferences.
        final sp = await SharedPreferences.getInstance();
        await sp.setString('active_async_jobs', jsonEncode(<dynamic>[
          <String, dynamic>{
            'jobId': 'job-old-video',
            'baseUrl': server.baseUrl,
            'apiKey': 'test-key',
            'model': 'test-video-model',
            'prompt': 'сними волну',
            'progress': 5,
            'createdAt': DateTime.now().toIso8601String(),
          },
        ]));

        // Обратная совместимость: читается как видео-задача.
        final loaded = await ActiveJobsStore.instance.loadAll();
        expect(loaded, hasLength(1));
        expect(loaded.single.kind, 'video');

        final events =
            await GenerationService().restorePendingJobs().toList();

        // Видео возобновлено опросом той же задачи — без нового POST.
        expect(server.postCalls, 0);
        final completed = events.whereType<GenCompleted>().toList();
        expect(completed, isNotEmpty);
        expect(completed.first.jobId, 'job-old-video');
        // Завершённая задача удалена — видео-жизненный цикл не сломан.
        final jobs = await ActiveJobsStore.instance.loadAll();
        expect(jobs.any((j) => j.jobId == 'job-old-video'), isFalse);
      } finally {
        await server.close();
      }
    }, _RealHttpOverrides());
  });
}
