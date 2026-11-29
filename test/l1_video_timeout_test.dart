// Copyright (c) 2026 Minkail. All rights reserved.
//
// L1-video-player-init-timeout: именованные тесты таймаута инициализации
// видеоплеера и диагностики materializeVideo.
//
//  - L1-T-TIMEOUT: initialize() контроллера никогда не завершается —
//    через ~30 с карточка показывает «Не удалось загрузить видео» и
//    кнопку «Повторить»; спиннер «Загрузка видео…» исчезает;
//  - L1-T-RETRY: из состояния ошибки тап «Повторить» запускает новую
//    инициализацию (новый контроллер, _loading = true, _failed = false);
//  - L1-T-NORMAL: обычное видео (initialize завершается быстро)
//    инициализируется и показывается, как раньше — таймаут не
//    срабатывает, регрессии нет;
//  - L1-T-LOG: materializeVideo при не-200 статусе пишет причину в лог
//    и возвращает null (вызывающий код, как и раньше, остаётся на
//    удалённом URL).
//
// Платформенная реализация video_player подменяется фейком с
// управляемым поведением: hang == true — событие initialized не
// высылается НИКОГДА (сервер «принял соединение, но не отдаёт данные»),
// hang == false — нормальный быстрый ответ, как в зелёном G1.
//
// Важно про fake-async: Future.timeout использует НЕотменяемый таймер,
// поэтому тесты с hang завершаются «докачкой» времени за пределы
// таймаута (31 с) — в дереве не остаётся pending-таймеров.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart'
    as vpi;

import 'package:gentech_chat/core/generation/artifact_materializer.dart';
import 'package:gentech_chat/widgets/video_player_card.dart';

/// Фейк платформы video_player с управляемым зависанием initialize.
class _L1FakeVideoPlatform extends vpi.VideoPlayerPlatform {
  _L1FakeVideoPlatform({this.hang = false});

  /// true — событие initialized никогда не высылается.
  final bool hang;

  final List<String> calls = <String>[];
  final Map<int, StreamController<vpi.VideoEvent>> _events =
      <int, StreamController<vpi.VideoEvent>>{};
  int _nextPlayerId = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> create(vpi.DataSource dataSource) async {
    calls.add('create');
    final id = _nextPlayerId;
    _nextPlayerId++;
    return id;
  }

  @override
  Stream<vpi.VideoEvent> videoEventsFor(int playerId) {
    final controller = StreamController<vpi.VideoEvent>();
    _events[playerId] = controller;
    if (!hang) {
      controller.add(vpi.VideoEvent(
        eventType: vpi.VideoEventType.initialized,
        duration: const Duration(seconds: 30),
        size: const Size(640, 360),
      ));
    }
    // hang == true: initialized не приходит никогда — initialize()
    // контроллера не завершается и не бросает исключения.
    return controller.stream;
  }

  @override
  Future<void> play(int playerId) async {
    calls.add('play');
  }

  @override
  Future<void> pause(int playerId) async {
    calls.add('pause');
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> dispose(int playerId) async {
    calls.add('dispose');
    await _events.remove(playerId)?.close();
  }

  @override
  Widget buildView(int playerId) => const ColoredBox(color: Colors.black);

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
}

/// Одноразовый http-клиент: любой GET получает ответ с [statusCode] и
/// пустым телом. Достаточно для проверки пути не-200 в materializeVideo
/// (до записи файла и path_provider дело не доходит).
class _OneShotHttpClient extends http.BaseClient {
  _OneShotHttpClient(this.statusCode);

  final int statusCode;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<List<int>>.empty(),
      statusCode,
    );
  }
}

Widget _host(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(child: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // google_fonts в виджет-тестах НЕ должен ходить в сеть (тот же
  // паттерн, что в зелёном g1_video_player_test.dart).
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets(
    'L1-T-TIMEOUT: initialize() никогда не завершается — через ~30 с '
    'карточка показывает «Не удалось загрузить видео» и «Повторить», '
    'спиннер «Загрузка видео…» исчезает',
    (tester) async {
      final fake = _L1FakeVideoPlatform(hang: true);
      vpi.VideoPlayerPlatform.instance = fake;

      await tester.pumpWidget(_host(
        const VideoPlayerCard(source: 'https://fixture.example/l1_hang.mp4'),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Зависание: карточка всё ещё в состоянии «Загрузка видео…».
      expect(find.text('Загрузка видео…'), findsOneWidget,
          reason: 'пока идёт загрузка — прежнее поведение');
      expect(find.text('Не удалось загрузить видео'), findsNothing);
      expect(find.byTooltip('Повторить'), findsNothing,
          reason: 'пока загрузка не провалилась — кнопки повтора нет');

      // До истечения таймаута ошибки ещё нет (29.5 c < 30 c).
      await tester.pump(const Duration(seconds: 29));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Загрузка видео…'), findsOneWidget,
          reason: 'до истечения 30 с карточка продолжает показывать '
              'загрузку');

      // Таймаут (30 с) истекает: зависший initialize() больше не держит
      // карточку в вечной загрузке.
      await tester.pump(const Duration(seconds: 1));
      // Даём асинхронному пути таймаута (dispose контроллера +
      // setState) завершиться.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Не удалось загрузить видео'), findsOneWidget,
          reason: 'после таймаута инициализации карточка переходит в '
              'существующее состояние ошибки');
      expect(find.byTooltip('Повторить'), findsOneWidget,
          reason: 'в состоянии ошибки доступна кнопка «Повторить»');
      expect(find.text('Загрузка видео…'), findsNothing,
          reason: 'вечный спиннер «Загрузка видео…» недопустим');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets(
    'L1-T-RETRY: тап «Повторить» в состоянии ошибки запускает '
    'инициализацию заново — новый контроллер, _loading = true, '
    '_failed = false',
    (tester) async {
      final fake = _L1FakeVideoPlatform(hang: true);
      vpi.VideoPlayerPlatform.instance = fake;

      await tester.pumpWidget(_host(
        const VideoPlayerCard(source: 'https://fixture.example/l1_retry.mp4'),
      ));
      await tester.pump();
      await tester.pump(const Duration(seconds: 31));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Не удалось загрузить видео'), findsOneWidget,
          reason: 'предусловие: карточка в состоянии ошибки (_failed)');
      final createsAfterFirstTimeout =
          fake.calls.where((c) => c == 'create').length;
      expect(createsAfterFirstTimeout, 1);

      await tester.tap(find.byTooltip('Повторить'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Загрузка видео…'), findsOneWidget,
          reason: 'после «Повторить» начинается новая загрузка '
              '(_loading = true)');
      expect(find.text('Не удалось загрузить видео'), findsNothing,
          reason: 'состояние ошибки сброшено (_failed = false)');
      expect(fake.calls.where((c) => c == 'create').length,
          createsAfterFirstTimeout + 1,
          reason: '«Повторить» создаёт НОВЫЙ контроллер, а не переиспользует '
              'старый');

      // Разрешаем завершиться таймауту повторной попытки — в дереве не
      // должно остаться висящих таймеров и контроллеров.
      await tester.pump(const Duration(seconds: 31));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Не удалось загрузить видео'), findsOneWidget,
          reason: 'повторная попытка на висящем источнике также честно '
              'переходит в ошибку по таймауту');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets(
    'L1-T-NORMAL: обычное видео инициализируется и показывается, '
    'как раньше — таймаут не срабатывает, регрессии нет',
    (tester) async {
      final fake = _L1FakeVideoPlatform(hang: false);
      vpi.VideoPlayerPlatform.instance = fake;

      await tester.pumpWidget(_host(
        const VideoPlayerCard(source: 'https://fixture.example/l1_ok.mp4'),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(fake.calls, contains('create'),
          reason: 'платформа создала видеоплеер');
      expect(find.text('Загрузка видео…'), findsNothing,
          reason: 'нормальная инициализация не показывает спиннер');
      expect(find.text('Не удалось загрузить видео'), findsNothing,
          reason: 'таймаут не должен срабатывать на нормальном пути');
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget,
          reason: 'видео инициализировано: виден плеер с контролом play');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  test(
    'L1-T-LOG: materializeVideo при не-200 статусе пишет причину в лог '
    'и возвращает null (вызывающий код остаётся на удалённом URL)',
    () async {
      final logs = <String>[];
      final originalDebugPrint = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logs.add(message);
      };
      addTearDown(() => debugPrint = originalDebugPrint);

      final path = await ArtifactMaterializer.materializeVideo(
        'https://fixture.example/l1_missing.mp4',
        client: _OneShotHttpClient(404),
      );

      expect(path, isNull,
          reason: 'не-200 — материализации нет, поведение для вызывающего '
              'кода не изменилось');
      expect(logs.join('\n'), contains('HTTP 404'),
          reason: 'причина отказа (HTTP-статус) обязана попасть в лог '
              'вместо молчаливого return null');
    },
  );
}
