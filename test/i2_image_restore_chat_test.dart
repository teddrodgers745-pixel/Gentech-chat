// Живые тесты задачи I2-image-restore-chat: чат различает готовую
// картинку и видео при восстановлении, чинит зависшие карточки
// картинок и персистит прогресс опроса.
//
// Полный путь: UI (кнопка «Повторить» на _PartPending) → сервис
// (resumePendingJobById → GenerationService.resumeJob) → исполнитель
// (ImagesApiExecutor c resumeJobId, только GET /media/{id} — Polza
// base URL уже содержит /v1) → API → ответ (GenCompleted kind=image)
// → handleRestoredJobEvent → ImagePart в чате.
//
// I2-image-restore-chat-heal2 (лог CI run 46996623889, шаг Run tests:
// единственные два падения — таймауты в ЭТОМ файле, всё остальное
// зелёное):
//  1) I2-T-STUCK-RETRY (UI) — TimeoutException после 10 минут:
//     `await _settleStorage()` внутри testWidgets-тела ждёт
//     Future.delayed, а в FakeAsync-зоне биндинга таймеры продвигаются
//     только pump'ом — await никогда не завершался. Хранилище этому
//     тесту не нужно (сообщение передаётся в MessageView напрямую) —
//     await удалён.
//  2) I2-T-STUCK-RETRY (сервер) — TimeoutException после 30 секунд:
//     прежний фейковый HttpClient (_I2Fake*) не реализовал интерфейс
//     HttpClient до конца, а его noSuchMethod перебрасывал исключение —
//     реальные dio/http-клиенты падали на незаменённых членах
//     (например, на setter'ах followRedirects/maxRedirects, которые
//     dio выставляет каждому запросу), исполнитель уходил в
//     транзиентные повторы опроса и не завершался до таймаута. Фейк
//     заменён доказанным зелёным в этой же сборке паттерном i1/f1:
//     НАСТОЯЩИЙ локальный HttpServer + HttpOverrides.runWithHttpOverrides
//     с базовым dart:io-клиентом (_RealHttpOverrides). Сами проверки
//     не изменились: POST {base}/media — 0 вызовов, опрос по GET
//     /media/aig_i2stuck1, после completed PendingPart заменён
//     ImagePart, видео нет.
//  Фейковые классы _I2FakeHeaders/_I2FakeResponse/_I2FakeRequest/
//  _I2FakeHttpClient/_I2HttpOverrides удалены вместе с их единственным
//  потребителем; ставший неиспользуемым импорт dart:async удалён
//  (dart:typed_data остался — им типизирован PNG).
//
// I2-fix3-server-paths: фактический контракт ImagesApiExecutor для
// Polza — POST {baseUrl}/media и опрос GET {baseUrl}/media/{id} БЕЗ
// префикса /v1 (baseUrl в тесте = http://127.0.0.1:PORT, без /v1 в
// пути). Матчеры сервера и собственные проверки путей приведены к
// этому контракту (образец — зелёный i1-тест: `req.uri.path
// .contains('/media/')`); ветка файлов всегда была без /v1 и не менялась.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../lib/app_state.dart';
import '../lib/core/history/history_db.dart';
import '../lib/core/generation/active_jobs_store.dart';
import '../lib/core/generation/generation_event.dart';
import '../lib/core/models/message_part.dart';
import '../lib/models/chat_message.dart';
import '../lib/screens/chat_screen.dart';
import '../lib/widgets/message_view.dart';

/// Сбрасывает мок SharedPreferences: операции хранилищ терпимы к сбоям,
/// поэтому отсутствие мока молча дало бы пустое хранилище.
void _resetPrefs() {
  SharedPreferences.setMockInitialValues(<String, Object>{});
}

/// Даёт асинхронной загрузке хранилищ (ChatStore и пр.) завершиться
/// до создания тестовых данных — иначе поздняя загрузка могла бы
/// затереть созданные в тесте чатов.
/// Только в обычных test(): в testWidgets-теле Future.delayed не
/// продвигается без pump (heal2, пункт 1).
Future<void> _settleStorage() async {
  await Future<void>.delayed(const Duration(milliseconds: 150));
}

/// Чат с парой «запрос → карточка ожидания [name] с jobId».
Future<dynamic> _seedPendingChat({
  required String userMessageId,
  required String replyMessageId,
  required String pendingName,
  required String jobId,
}) async {
  final chat = store.createChat();
  chat.messages
      .add(ChatMessage(id: userMessageId, role: 'user', content: 'кот'));
  final reply = ChatMessage(id: replyMessageId, role: 'assistant');
  reply.parts.add(PendingPart(name: pendingName, jobId: jobId));
  chat.messages.add(reply);
  await store.save();
  return reply;
}

/// Минимальный валидный PNG (1×1).
final Uint8List _pngBytes =
    base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4'
        '2mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');

/// Локальный медиа-сервер Polza (Media API) на НАСТОЯЩЕМ HttpServer:
/// считает вызовы. Схема ответов — по докам
/// https://polza.ai/docs/api-reference/media/...
/// heal2: раньше это был фейк HttpClient — неполная реализация
/// интерфейса роняла dio/http на noSuchMethod (см. шапку, пункт 2).
/// I2-fix3: пути — по фактическому контракту исполнителя, без /v1
/// (базовый URL Polza уже включает /v1).
class _I2MediaServer {
  HttpServer? _server;
  String baseUrl = '';

  /// POST {base}/media (создание новой задачи) — в тесте возобновления
  /// таких вызовов быть НЕ должно.
  int createPosts = 0;

  /// GET {base}/media/{id} — опрос статуса.
  int statusGets = 0;

  /// GET файлов результата.
  int fileGets = 0;

  final List<String> _paths = <String>[];

  static Future<_I2MediaServer> start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server = _I2MediaServer._()
      .._server = s
      ..baseUrl = 'http://127.0.0.1:${s.port}';
    s.listen(server._handle, onError: (_) {});
    return server;
  }

  _I2MediaServer._();

  List<String> get paths => List<String>.unmodifiable(_paths);

  Future<void> close() async {
    await _server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    _paths.add('${req.method} ${req.uri}');
    final path = req.uri.path;
    if (req.method == 'POST' && path.endsWith('/media')) {
      createPosts++;
      await req.drain<void>();
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(<String, dynamic>{
        'id': 'unexpected',
        'object': 'media.generation',
        'status': 'failed',
        'created': 1700000000,
        'model': 'i2-image-model',
        'error': <String, dynamic>{
          'code': 'BAD_REQUEST',
          'message': 'новая задача не должна создаваться',
        },
      }));
      await req.response.close();
      return;
    }
    if (req.method == 'GET' && path.contains('/media/aig_i2stuck1')) {
      statusGets++;
      // Первый опрос — completed: исполнителю не нужно ждать опросных
      // интервалов, тест завершается быстро.
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(<String, dynamic>{
        'id': 'aig_i2stuck1',
        'object': 'media.generation',
        'status': 'completed',
        'created': 1700000000,
        'completed_at': 1700000100,
        'model': 'i2-image-model',
        'data': <String, dynamic>{
          'url': '$baseUrl/files/i2-final.png',
        },
        'usage': <String, dynamic>{
          'input_tokens': 10,
          'output_tokens': 0,
          'cost_rub': 1.5,
          'cost': 1.5,
        },
      }));
      await req.response.close();
      return;
    }
    if (req.method == 'GET' && path.contains('/files/i2-final.png')) {
      fileGets++;
      req.response.headers.contentType = ContentType.binary;
      req.response.add(_pngBytes);
      await req.response.close();
      return;
    }
    req.response.statusCode = 404;
    await req.response.close();
  }
}

/// heal2: зона с НАСТОЯЩИМ dart:io-клиентом — TestWidgetsFlutterBinding
/// подменяет HTTP-слой на 400-заглушку, runWithHttpOverrides возвращает
/// настоящую сеть для тела в зоне (паттерн i1/f1).
class _RealHttpOverrides extends HttpOverrides {}

/// Мок path_provider: исполнитель материализует файл результата.
class _I2FakePathProvider extends PathProviderPlatform {
  Future<String> _temp(String prefix) async =>
      (await Directory.systemTemp.createTemp(prefix)).path;

  @override
  Future<String> getApplicationDocumentsPath() => _temp('i2_docs');

  @override
  Future<String> getApplicationSupportPath() => _temp('i2_support');

  @override
  Future<String> getTemporaryPath() => _temp('i2_tmp');

  @override
  Future<String> getDownloadsPath() => _temp('i2_downloads');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'I2-T-IMAGE-COMPLETED: GenCompleted картинки через restore даёт '
      'изображение, не видео', () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-img-user',
      replyMessageId: 'i2-img-reply',
      pendingName: 'Создание изображения',
      jobId: 'i2-img-job',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-img-job',
      remoteUrl: 'https://img.i2.test/final.png',
      kind: AsyncJobRecord.kindImage,
    ));

    expect(
      reply.parts.whereType<VideoPart>(),
      isEmpty,
      reason: 'видео-карточка не должна ставиться на готовую картинку',
    );
    expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
    final image = reply.parts.whereType<ImagePart>().first;
    expect(image.remoteUrl, 'https://img.i2.test/final.png');
  });

  test(
      'I2-T-IMAGE-COMPLETED (фоллбэк): вид картинки распознаётся по '
      'имени карточки ожидания, даже если executor не донёс kind',
      () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-img2-user',
      replyMessageId: 'i2-img2-reply',
      pendingName: 'Создание изображения',
      jobId: 'i2-img-job2',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-img-job2',
      remoteUrl: 'https://img.i2.test/fallback.png',
      kind: '',
    ));

    expect(reply.parts.whereType<VideoPart>(), isEmpty);
    expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
  });

  test(
      'I2-T-IMAGE-COMPLETED (фоллбэк): вид картинки берётся из записи '
      'ActiveJobsStore', () async {
    _resetPrefs();
    await _settleStorage();
    await ActiveJobsStore.instance.save(AsyncJobRecord(
      kind: AsyncJobRecord.kindImage,
      jobId: 'i2-img-job3',
      baseUrl: 'https://i2media.test',
      apiKey: 'key-i2',
      model: 'i2-image-model',
      prompt: 'кот',
    ));

    final reply = await _seedPendingChat(
      userMessageId: 'i2-img3-user',
      replyMessageId: 'i2-img3-reply',
      // Имя без подсказки вида — вид разрешается записью хранилища.
      pendingName: 'Медиа инструмента',
      jobId: 'i2-img-job3',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-img-job3',
      remoteUrl: 'https://img.i2.test/from-store.png',
      kind: '',
    ));

    expect(reply.parts.whereType<VideoPart>(), isEmpty);
    expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
  });

  test('I2-T-VIDEO-UNCHANGED: GenCompleted видео остаётся видео', () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-vid-user',
      replyMessageId: 'i2-vid-reply',
      pendingName: 'Генерация видео',
      jobId: 'i2-vid-job',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-vid-job',
      remoteUrl: 'https://vid.i2.test/clip.mp4',
      kind: AsyncJobRecord.kindVideo,
    ));

    expect(reply.parts.whereType<VideoPart>(), isNotEmpty);
    expect(reply.parts.whereType<ImagePart>(), isEmpty);
    expect(reply.parts.whereType<PendingPart>(), isEmpty);
  });

  test(
      'I2-T-VIDEO-UNCHANGED (фоллбэк): без kind видео разрешается по '
      'имени карточки — регрессий нет', () async {
    _resetPrefs();
    await _settleStorage();

    final reply = await _seedPendingChat(
      userMessageId: 'i2-vid2-user',
      replyMessageId: 'i2-vid2-reply',
      pendingName: 'Генерация видео',
      jobId: 'i2-vid-job2',
    ) as ChatMessage;

    await handleRestoredJobEvent(GenCompleted(
      jobId: 'i2-vid-job2',
      remoteUrl: 'https://vid.i2.test/clip2.mp4',
      kind: '',
    ));

    expect(reply.parts.whereType<VideoPart>(), isNotEmpty);
    expect(reply.parts.whereType<ImagePart>(), isEmpty);
  });

  test(
      'I2-T-PROGRESS-PERSISTED: прогресс опроса персистится (не застывшие '
      '10%)', () async {
    _resetPrefs();
    // SQLite-история: прогресс теперь персистится в базу, а не в
    // JSON SharedPreferences. Глобальный store переключается на
    // временную базу через FFI-реализацию sqflite_common.
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final dir = Directory.systemTemp.createTempSync('gentech_i2_');
    final dbPath = '${dir.path}/history.db';
    store.debugResetWithHistoryDb(HistoryDb(path: dbPath));
    await store.load();
    expect(store.usingSqlite, isTrue);
    await _settleStorage();

    await _seedPendingChat(
      userMessageId: 'i2-prg-user',
      replyMessageId: 'i2-prg-reply',
      pendingName: 'Создание изображения',
      jobId: 'i2-prg-job',
    );

    await handleRestoredJobEvent(GenProgress(jobId: 'i2-prg-job', percent: 10));
    await handleRestoredJobEvent(GenProgress(jobId: 'i2-prg-job', percent: 24));
    await store.flushSave();

    // «Перезапуск»: читаем сохранённую историю из базы заново.
    final reloaded = await HistoryDb(path: dbPath).loadAllChats();
    double? maxProgress;
    for (final chat in reloaded) {
      for (final message in chat.messages) {
        for (final part in message.parts) {
          if (part is PendingPart && part.jobId == 'i2-prg-job') {
            final v = part.progress;
            if (maxProgress == null || v > maxProgress) {
              maxProgress = v;
            }
          }
        }
      }
    }

    expect(maxProgress, isNotNull,
        reason: 'PendingPart с jobId должен быть сохранён в хранилище');
    expect(maxProgress! >= 20, isTrue,
        reason: 'сохранённый прогресс $maxProgress — не застывшие 10%');
  });

  testWidgets(
      'I2-T-STUCK-RETRY (UI): у зависшей карточки ожидания с jobId есть '
      '«Повторить»', (tester) async {
    _resetPrefs();
    // heal2: без await _settleStorage() — Future.delayed в FakeAsync-зоне
    // testWidgets продвигается только pump'ом, await зависал до
    // 10-минутного таймаута. Хранилище этому тесту не нужно: сообщение
    // передаётся в MessageView напрямую.
    final reply = ChatMessage(id: 'i2-stuck-ui-reply', role: 'assistant');
    reply.parts.add(PendingPart(name: 'Создание изображения', jobId: 'i2-stuck-ui'));
    final resumed = <String>[];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MessageView(message: reply, onResumePendingJob: resumed.add),
      ),
    ));
    await tester.pump();

    final button = find.byKey(const ValueKey('pending_resume_i2-stuck-ui'));
    expect(button, findsOneWidget);
    expect(find.text('Повторить'), findsOneWidget);
    await tester.tap(button);
    expect(resumed, <String>['i2-stuck-ui']);
  });

  test(
      'I2-T-STUCK-RETRY: возобновление опрашивает GET /media/{id} той '
      'же задачи, POST {base}/media — 0 вызовов; после completed картинка '
      'появляется в чате', () async {
    _resetPrefs();
    PathProviderPlatform.instance = _I2FakePathProvider();
    await _settleStorage();

    final server = await _I2MediaServer.start();
    try {
      await ActiveJobsStore.instance.save(AsyncJobRecord(
        kind: AsyncJobRecord.kindImage,
        jobId: 'aig_i2stuck1',
        baseUrl: server.baseUrl,
        apiKey: 'key-i2',
        model: 'i2-image-model',
        prompt: 'закат',
      ));
      final reply = await _seedPendingChat(
        userMessageId: 'i2-stuck-user',
        replyMessageId: 'i2-stuck-reply',
        pendingName: 'Создание изображения',
        jobId: 'aig_i2stuck1',
      ) as ChatMessage;

      // heal2: сеть — РЕАЛЬНАЯ, внутри зоны с настоящим dart:io-клиентом
      // (TestWidgetsFlutterBinding подменяет HTTP-слой; прежний фейк
      // HttpClient падал на noSuchMethod и не завершался).
      // I2-fix3: исполнитель опрашивает {base}/media/{id} без /v1.
      await HttpOverrides.runWithHttpOverrides<Future<void>>(
        () async {
          await resumePendingJobById('aig_i2stuck1');
        },
        _RealHttpOverrides(),
      );

      expect(server.createPosts, 0,
          reason: 'POST {base}/media не должен выполняться — задача та же');
      expect(server.statusGets, greaterThanOrEqualTo(1));
      expect(
        server.paths.any((p) =>
            p.contains('GET') && p.contains('/media/aig_i2stuck1')),
        isTrue,
        reason: 'опрос должен идти по GET /media/{id} той же задачи',
      );

      // После completed картинка появляется в чате.
      expect(reply.parts.whereType<PendingPart>(), isEmpty);
      expect(reply.parts.whereType<ImagePart>(), isNotEmpty);
      expect(reply.parts.whereType<VideoPart>(), isEmpty);
    } finally {
      await server.close();
    }
  });
}
