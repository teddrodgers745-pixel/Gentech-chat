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

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/generation/active_jobs_store.dart';
import 'package:gentech_chat/core/generation/generation_service.dart';
import 'package:gentech_chat/core/generation/model_type_override_store.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/models.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/screens/chat_screen.dart';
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
                PendingPart(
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
}
