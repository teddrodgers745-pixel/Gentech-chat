// Copyright (c) 2026 Minkail. All rights reserved.
//
// G1-video-player: именованные виджет-тесты единого видеоплеера
// (lib/widgets/video_player_card.dart).
//
// Платформенная реализация video_player подменяется фейком
// (_FakeVideoPlatform extends VideoPlayerPlatform): initialize()
// высылает событие initialized (длительность 30 с), play/pause/seekTo
// записываются и проверяются. Скачивание проверяется через
// path_provider-мок и реальную запись в temp-каталог; шеринг — через
// подмену хука shareFilesHook.
//
//  - G1-T-VIDEO-PLAY-PAUSE: тап по видео — играет, повторный тап — пауза;
//  - G1-T-VIDEO-REPLAY: после конца видео тап повторяет с начала;
//  - G1-T-VIDEO-FULLSCREEN: кнопка «На весь экран» открывает полноэкранный плеер;
//  - G1-T-VIDEO-DOWNLOAD: «Скачать» сохраняет файл и подтверждает;
//  - G1-T-VIDEO-SHARE: «Поделиться» шэрит локальный файл (замокано);
//  - G1-T-GALLERY-VIDEO-OPENS-PLAYER: видео из галереи открывает тот же плеер.
//
// G1-video-player-heal1: добавлен import 'dart:async' (StreamController
// живёт в dart:async); снят const с vpi.VideoEvent(...) — у VideoEvent
// в video_player_platform_interface НЕ const-конструктор; buildView
// возвращает const ColoredBox (prefer_const_constructors); снят const
// с ChatMessage в тесте галереи — у ChatMessage нет const-конструктора
// (мутабельные поля, см. эталонные тесты f5_gallery_media_test.dart).
//
// G1-video-player-heal2 (CI 46055528708, «73 passed, 6 failed» — упали
// ВСЕ тесты файла, три причины):
//  1) google_fonts: fontStyle(..., weight: FontWeight.w600) в карточке
//     запрашивал вариант JetBrainsMono-SemiBold у google_fonts; в
//     виджет-тестах сеть заглушена binding'ом (HTTP 400 на всё), попытка
//     загрузки шрифта кидала необработанное исключение «Failed to load font ...»
//     — оно падает на ТЕКУЩИЙ тест, даже если инициировано более ранним
//     тестом файла. Исправлено в lib/widgets/video_player_card.dart:
//     моно-подписи имени файла без weight-варианта (fontStyle без weight
//     provably безопасен — те же вызовы в f3/f4 зелёные).
//  2) G1-T-VIDEO-FULLSCREEN: после завершения перехода Navigator
//     помечает накрытый маршрут offstage (opaque MaterialPageRoute),
//     а find.byType по умолчанию пропускает offstage-поддеревья —
//     исходная карточка «не считалась». Ищем с skipOffstage: false.
//  3) G1-T-VIDEO-DOWNLOAD: подтверждение приходит ВТОРОЙ плашкой
//     SnackBar: snack() перед показом вызывает hideCurrentSnackBar,
//     новая плашка показывается только после exit-анимации первой
//     (~250 мс). Одного pump() мало — прокачиваем часы до появления.
//
// G1-fix-tests: google_fonts загружал шрифт из сети — исправлено флагом
// GoogleFonts.config.allowRuntimeFetching = false (см. main() ниже) и
// детерминированные моки path_provider/file_picker.
//
// J3-download-mediastore: скачивание уведомляет системную галерею
// (MediaStore). Хук saveToGalleryHook (core/utils/device_media_saver.dart,
// прод — пакет gal) подменяется моком:
//  - J3-T-VIDEO-GALLERY: путь сохранения вызывает хук (isVideo: true,
//    байты не пустые), подтверждение «Видео сохранено в галерею»;
//  - J3-T-VIDEO-FALLBACK: галерея недоступна (хук false) — файл всё
//    равно записан на диск, а сообщение честное («в галерею не
//    добавлено»), а не ложное обещание «в галерее».
//
// J3-download-mediastore-heal1 (CI 46256588017): в J3-тестах
// `saveVideoToDevice(context, ...)` использовал имя `context` вне
// BuildContext — обёрнуто в Builder (тот же паттерн, что в
// f5_gallery_media_test.dart / J3-T-IMAGE-GALLERY).
//
// J3-download-mediastore-heal2 (CI 46256960926): в J3-T-VIDEO-FALLBACK
// цикл ожидания честного сообщения дополнен окном реального ввода-
// вывода tester.runAsync в каждой итерации (тот же паттерн, что в
// зелёном G1-T-VIDEO-DOWNLOAD): дисковая запись фолбэка — реальный
// I/O и не завершается в fake-async между окнами runAsync, из-за чего
// файл не успевал появиться в каталоге загрузок к моменту проверки.
//
// J3-fix-tests (CI 46257676896): в J3-T-VIDEO-GALLERY хук галереи
// по-прежнему не вызывался (hookedIsVideo == null). Причина — не прод:
// прод вызывает хук ПЕРВЫМ шагом после чтения байтов (это доказывает
// зелёный J3-T-VIDEO-FALLBACK в том же прогоне). Причина в самом тесте:
// чтение байтов видео (readVideoBytes) — реальный ввод-вывод и в
// fake-async завершается только внутри окон tester.runAsync; у теста
// было ЕДИНСТВЕННОЕ окно 300 мс, а цикл ожидания делал только pump()
// (fake-время реальному I/O не помогает). На медленном CI-раннере
// чтение не укладывалось в окно — хук не вызывался к моменту expect.
// Цикл ожидания дополнен окном runAsync в каждой итерации и условием
// «хук вызван И плашка показана» — точный паттерн зелёных
// J3-T-VIDEO-FALLBACK / G1-T-VIDEO-DOWNLOAD. Продовый код не менялся.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
// G1-fix-analyze-heal1: PathProviderPlatform подменяется фейком в
// G1-T-VIDEO-DOWNLOAD (пакет добавлен в dev_dependencies).
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:share_plus/share_plus.dart' show XFile;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart'
    as vpi;

import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/core/utils/device_media_saver.dart';
import 'package:gentech_chat/features/gallery/artifacts_gallery_screen.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/video_player_card.dart';

/// Фейк платформы video_player: создает "плеер" и высылает событие
/// initialized (30 с, 640x360). Все методы play/pause/seekTo/... —
/// no-op с записью вызовов. buildView рисует чёрный прямоугольник
/// вместо нативной текстуры.
class _FakeVideoPlatform extends vpi.VideoPlayerPlatform {
  final List<String> calls = <String>[];
  final Map<int, StreamController<vpi.VideoEvent>> _events =
      <int, StreamController<vpi.VideoEvent>>{};
  int _nextPlayerId = 0;
  Duration _position = Duration.zero;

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
    // VideoEvent — не const-конструктор (video_player_platform_interface),
    // но его аргументы — const-значения.
    controller.add(vpi.VideoEvent(
      eventType: vpi.VideoEventType.initialized,
      duration: const Duration(seconds: 30),
      size: const Size(640, 360),
    ));
    return controller.stream;
  }

  /// Платформа сообщает «воспроизведение дошло до конца».
  void complete(int playerId) {
    _events[playerId]?.add(vpi.VideoEvent(
      eventType: vpi.VideoEventType.completed,
      duration: const Duration(seconds: 30),
    ));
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
  Future<void> seekTo(int playerId, Duration position) async {
    calls.add('seekTo:${position.inMilliseconds}');
    _position = position;
  }

  @override
  Future<Duration> getPosition(int playerId) async => _position;

  @override
  Future<void> dispose(int playerId) async {
    calls.add('dispose');
    final c = _events.remove(playerId);
    await c?.close();
  }

  @override
  Widget buildView(int playerId) => const ColoredBox(color: Colors.black);

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
}

/// Фейк платформенного интерфейса path_provider: все запрашиваемые
/// каталоги — подготовленный каталог теста.
class _FakePathProvider extends PathProviderPlatform {
  final String dir;

  _FakePathProvider(this.dir);

  @override
  Future<String?> getTemporaryPath() async => dir;

  @override
  Future<String?> getApplicationSupportPath() async => dir;

  @override
  Future<String?> getApplicationDocumentsPath() async => dir;

  @override
  Future<String?> getDownloadsPath() async => dir;
}

Widget _host(Widget child) {
  return MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(child: child),
    ),
  );
}

/// Прокачивает плеер до инициализированного состояния (фейковая
/// платформа отвечает мгновенно, достаточно двух pump).
Future<void> _pumpReady(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(_host(child));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// Разбирает дерево в конце теста: отменяет таймеры плеера и snack-баров.
Future<void> _tearDownTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
}

Directory? _tempDir;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // G1-fix-tests: google_fonts в виджет-тестах НЕ должен ходить в сеть.
  GoogleFonts.config.allowRuntimeFetching = false;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _tempDir = await Directory.systemTemp.createTemp('g1_video_player');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => _tempDir!.path,
    );
  });

  tearDown(() async {
    try {
      await _tempDir?.delete(recursive: true);
    } catch (_) {}
  });

  testWidgets(
    'G1-T-VIDEO-PLAY-PAUSE: тап по видео запускает воспроизведение, '
    'повторный тап ставит на паузу — нет «мёртвой» кнопки play',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      await _pumpReady(
        tester,
        const VideoPlayerCard(source: 'https://fixture.example/g1.mp4'),
      );

      // Плеер инициализирован, платформа создала видеоплеер.
      expect(fake.calls, contains('create'));
      // До тапа видео стоит: иконка play.
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

      // Тап по видео — воспроизведение.
      await tester.tap(find.byKey(const ValueKey('g1_video_tap_area')));
      await tester.pump();
      expect(fake.calls, contains('play'),
          reason: 'тап по видео обязан запустить платформенный play');
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget,
          reason: 'во время воспроизведения видна иконка паузы');

      // Повторный тап — пауза (без «второго тапа — стоп»).
      await tester.tap(find.byKey(const ValueKey('g1_video_tap_area')));
      await tester.pump();
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget,
          reason: 'на паузе снова видна иконка play');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'G1-T-VIDEO-REPLAY: после конца видео кнопка повтора запускает '
    'воспроизведение с начала (seekTo(0) + play)',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      await _pumpReady(
        tester,
        const VideoPlayerCard(source: 'https://fixture.example/g1.mp4'),
      );

      // Платформа сообщает: воспроизведение дошло до конца.
      fake.complete(0);
      var replayShown = false;
      for (var i = 0; i < 12 && !replayShown; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        replayShown =
            find.byIcon(Icons.replay_rounded).evaluate().isNotEmpty;
      }
      expect(replayShown, isTrue,
          reason: 'после конца видео предлагается повтор');

      // Тап по видео — повтор с начала, а не «второй тап — стоп».
      await tester.tap(find.byKey(const ValueKey('g1_video_tap_area')));
      var replayed = false;
      for (var i = 0; i < 12 && !replayed; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        replayed = fake.calls.contains('seekTo:0') &&
            fake.calls.contains('play');
      }
      expect(fake.calls, contains('seekTo:0'),
          reason: 'повтор обязан перематывать в начало');
      expect(fake.calls, contains('play'),
          reason: 'повтор обязан запускать воспроизведение');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'G1-T-VIDEO-FULLSCREEN: кнопка «На весь экран» открывает '
    'полноэкранный плеер с автоплеем',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      await _pumpReady(
        tester,
        const VideoPlayerCard(source: 'https://fixture.example/g1.mp4'),
      );
      final playsBefore = fake.calls.where((c) => c == 'play').length;

      await tester.tap(find.byTooltip('На весь экран'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byKey(const ValueKey('g1_fullscreen_video')), findsOneWidget,
          reason: 'полноэкранный плеер открыт');
      expect(
        find.byType(VideoPlayerCard, skipOffstage: false),
        findsNWidgets(2),
        reason: 'в полном экране — тот же единый плеер, а не вторая '
            'реализация',
      );
      expect(
        fake.calls.where((c) => c == 'play').length,
        greaterThan(playsBefore),
        reason: 'в полном экране видео запускается автоматически',
      );

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'G1-T-VIDEO-DOWNLOAD: «Скачать» сохраняет видеофайл на устройство '
    'и показывает подтверждение',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      final srcDir = Directory('${_tempDir!.path}/src')
        ..createSync(recursive: true);
      final src = File('${srcDir.path}/vid_source.mp4');
      src.writeAsBytesSync(List<int>.filled(160, 7));

      final dlDir = Directory('${_tempDir!.path}/downloads')
        ..createSync(recursive: true);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async =>
            call.method == 'getDownloadsPath' ? dlDir.path : _tempDir!.path,
      );
      final savedProvider = PathProviderPlatform.instance;
      addTearDown(() => PathProviderPlatform.instance = savedProvider);
      PathProviderPlatform.instance = _FakePathProvider(dlDir.path);
      for (final channelName in <String>[
        'miguelruivo.flutter.plugins.filepick',
        'miguelruivo.flutter.plugins.filepicker',
        'miguelruivo.flutter.plugins.filepicker.FilePicker',
      ]) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          MethodChannel(channelName),
          (call) async {
            if (call.method == 'saveFile') {
              final args = call.arguments;
              final String fileName =
                  args is Map && args['fileName'] is String
                      ? args['fileName'] as String
                      : 'video.mp4';
              return '${dlDir.path}/$fileName';
            }
            return null;
          },
        );
      }

      await _pumpReady(
        tester,
        VideoPlayerCard(source: src.path),
      );

      await tester.tap(find.byTooltip('Скачать'));
      await tester.pump();
      // Видимое состояние: сохранение идёт.
      expect(find.text('Сохранение видео…'), findsOneWidget);

      // Разрешаем реальному вводу-выводу завершиться.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });

      for (var i = 0;
          i < 24 &&
              find.textContaining('Видео сохранено').evaluate().isEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 150));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
      }
      // Финальная прокачка: завершение анимаций плашки.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();

      // Подтверждение с именем файла.
      expect(find.textContaining('Видео сохранено'), findsOneWidget);
      // Файл действительно записан в каталог загрузок.
      final saved =
          dlDir.listSync().whereType<File>().toList();
      expect(saved, hasLength(1),
          reason: 'видеофайл записан в Downloads');
      expect(saved.single.path, endsWith('.mp4'));

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'G1-T-VIDEO-SHARE: «Поделиться» открывает системный шаринг '
    'с файлом (замокано)',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      final srcDir = Directory('${_tempDir!.path}/src')
        ..createSync(recursive: true);
      final src = File('${srcDir.path}/vid_source.mp4');
      src.writeAsBytesSync(List<int>.filled(128, 7));

      List<XFile>? shared;
      shareFilesHook = (files) async {
        shared = files;
      };
      addTearDown(() => shareFilesHook = shareViaSharePlus);

      await _pumpReady(
        tester,
        VideoPlayerCard(source: src.path),
      );

      await tester.tap(find.byTooltip('Поделиться'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pump();

      expect(shared, isNotNull,
          reason: 'тап «Поделиться» обязан вызвать системный шаринг');
      expect(shared!.length, 1);
      expect(shared!.single.path, src.path,
          reason: 'шарится сам видеофайл');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'J3-T-VIDEO-GALLERY: «Скачать» регистрирует видео в системной '
    'галерее (MediaStore) — файл появляется в галерее',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      // Мок хука MediaStore: путь сохранения обязан уведомлять галерею.
      Uint8List? hookedBytes;
      bool? hookedIsVideo;
      String? hookedName;
      final originalHook = saveToGalleryHook;
      addTearDown(() => saveToGalleryHook = originalHook);
      saveToGalleryHook =
          (bytes, {required fileName, required isVideo}) async {
        hookedBytes = bytes;
        hookedIsVideo = isVideo;
        hookedName = fileName;
        return true;
      };

      final src = File('${_tempDir!.path}/vid_gallery.mp4')
        ..writeAsBytesSync(List<int>.filled(96, 5));

      // J3-download-mediastore-heal1: `context` недоступен снаружи
      // виджет-дерева — получаем его через Builder (как в J3-T-IMAGE-GALLERY).
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => saveVideoToDevice(context, src.path),
                child: const Text('save'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('save'));
      await tester.pump();
      // J3-fix-tests (CI 46257676896): чтение байтов видео
      // (readVideoBytes) — реальный ввод-вывод и в fake-async
      // завершается только внутри окон tester.runAsync. Единственного
      // окна 300 мс на медленном CI-раннере не хватает — хук галереи
      // не вызывался к моменту expect (hookedIsVideo == null). Ждём
      // циклом с окном реального ввода-вывода в каждой итерации —
      // точный паттерн зелёных J3-T-VIDEO-FALLBACK и
      // G1-T-VIDEO-DOWNLOAD. Условие выхода: хук вызван И плашка
      // подтверждения показана.
      for (var i = 0;
          i < 24 &&
              (hookedIsVideo == null ||
                  find
                      .textContaining('Видео сохранено в галерею')
                      .evaluate()
                      .isEmpty);
          i++) {
        await tester.pump(const Duration(milliseconds: 150));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
      }
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump();

      expect(hookedIsVideo, isTrue,
          reason: 'путь сохранения видео обязан уведомлять системную '
              'галерею (MediaStore)');
      expect(hookedBytes, isNotNull,
          reason: 'в галерею уходят реальные байты видео');
      expect(hookedName, startsWith('vid_'),
          reason: 'имя файла сохраняется для записи в галерею');
      expect(find.textContaining('Видео сохранено в галерею'), findsOneWidget,
          reason: 'подтверждение говорит, что файл в галерее');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'J3-T-VIDEO-FALLBACK: регистрация в галерее недоступна — файл '
    'сохранён на диск, сообщение честное (не ложное «в галерее»)',
    (tester) async {
      // Галерея (MediaStore) недоступна: хук возвращает false.
      final originalHook = saveToGalleryHook;
      addTearDown(() => saveToGalleryHook = originalHook);
      saveToGalleryHook =
          (bytes, {required fileName, required isVideo}) async => false;

      final src = File('${_tempDir!.path}/vid_fallback.mp4')
        ..writeAsBytesSync(List<int>.filled(64, 6));

      final dlDir = Directory('${_tempDir!.path}/downloads_j3')
        ..createSync(recursive: true);
      final savedProvider = PathProviderPlatform.instance;
      addTearDown(() => PathProviderPlatform.instance = savedProvider);
      PathProviderPlatform.instance = _FakePathProvider(dlDir.path);
      for (final channelName in <String>[
        'miguelruivo.flutter.plugins.filepick',
        'miguelruivo.flutter.plugins.filepicker',
        'miguelruivo.flutter.plugins.filepicker.FilePicker',
      ]) {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
          MethodChannel(channelName),
          (call) async {
            if (call.method == 'saveFile') {
              final args = call.arguments;
              final String fileName =
                  args is Map && args['fileName'] is String
                      ? args['fileName'] as String
                      : 'video.mp4';
              return '${dlDir.path}/$fileName';
            }
            return null;
          },
        );
      }

      // J3-download-mediastore-heal1: `context` — через Builder.
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => saveVideoToDevice(context, src.path),
                child: const Text('save'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('save'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      for (var i = 0;
          i < 12 &&
              find.textContaining('в галерею не добавлено').evaluate().isEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 150));
        // J3-download-mediastore-heal2: окно реального ввода-вывода в
        // каждой итерации (как в зелёном G1-T-VIDEO-DOWNLOAD) —
        // дисковая запись фолбэка успевает завершиться в fake-async.
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
      }
      await tester.pump(const Duration(milliseconds: 200));

      // Файл сохранён на диск, несмотря на недоступную галерею.
      final saved = dlDir.listSync().whereType<File>().toList();
      expect(saved, hasLength(1),
          reason: 'видеофайл сохранён в Downloads даже без галереи');
      expect(saved.single.path, endsWith('.mp4'));

      // Честное сообщение: файл сохранён, но в галерею НЕ добавлен.
      expect(find.textContaining('в галерею не добавлено'), findsOneWidget,
          reason: 'пользователь должен знать, что галерея файл не видит');
      expect(find.textContaining('Видео сохранено в галерею'), findsNothing,
          reason: 'ложное обещание «в галерее» показывать нельзя');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'H2-T-PAUSE-FADE: значок паузы исчезает примерно за полсекунды '
    'воспроизведения; на паузе значок появляется снова и остаётся',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      await _pumpReady(
        tester,
        const VideoPlayerCard(source: 'https://fixture.example/h2.mp4'),
      );

      AnimatedOpacity centerFade() => tester.widget<AnimatedOpacity>(
          find.byKey(const ValueKey('g1_center_fade')));

      // Тап — воспроизведение; значок паузы виден.
      await tester.tap(find.byKey(const ValueKey('g1_video_tap_area')));
      await tester.pump();
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
      expect(centerFade().opacity, 1.0);

      // H2-player-heal1: число платформенных вызовов pause на момент
      // старта воспроизведения — проверка относительная: за окно
      // затухания не должно появиться НИ ОДНОЙ НОВОЙ паузы.
      final pausesAtPlayStart = fake.calls.where((c) => c == 'pause').length;

      // Ждём ~0.5 с (задержка 300 мс + затухание 200 мс): значок
      // исчез, а видео продолжает играть.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 250));
      expect(centerFade().opacity, 0.0,
          reason: 'значок паузы уходит ~за полсекунды игры');
      expect(fake.calls, contains('play'));
      expect(find.byIcon(Icons.pause_rounded), findsOneWidget,
          reason: 'видео продолжает играть: значок остаётся иконкой '
              'паузы (isPlaying == true), затухание его не «стопорит»');
      expect(fake.calls.where((c) => c == 'pause').length,
          pausesAtPlayStart,
          reason: 'за окно затухания нет новых пауз — значок уходит '
              'по таймеру затухания, а не потому, что видео остановилось');

      // Пауза — значок появляется и НЕ исчезает дальше.
      await tester.tap(find.byKey(const ValueKey('g1_video_tap_area')));
      await tester.pump();
      expect(centerFade().opacity, 1.0,
          reason: 'на паузе значок снова виден');
      await tester.pump(const Duration(milliseconds: 700));
      expect(centerFade().opacity, 1.0,
          reason: 'на паузе значок остаётся видимым');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'H2-T-FULLSCREEN-BUTTON: кнопка полного экрана есть справа внизу '
    'плеера',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      await _pumpReady(
        tester,
        const VideoPlayerCard(source: 'https://fixture.example/h2.mp4'),
      );

      final fsIcon = find.byIcon(Icons.fullscreen_rounded);
      expect(fsIcon, findsOneWidget,
          reason: 'кнопка полного экрана присутствует в контролах');

      // Она правее строки времени (Spacer прижимает её к правому краю
        // нижней панели — «справа внизу плеера»).
      final timeRect = tester.getRect(find.textContaining(' / '));
      final btnRect = tester.getRect(fsIcon);
      expect(btnRect.left, greaterThan(timeRect.right),
          reason: 'кнопка полного экрана — справа внизу плеера');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'H2-T-FULLSCREEN-OPENS: тап по кнопке полного экрана открывает '
    'видео на весь экран в горизонтальном виде; выход возвращает '
    'прежнюю ориентацию',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      // H2: ориентация проверяется через подмену хука (паттерн
      // shareFilesHook): системный канал в тестах недоступен.
      final orientationLog = <List<DeviceOrientation>>[];
      setPreferredOrientationsHook =
          (List<DeviceOrientation> orientations) async {
        orientationLog
            .add(List<DeviceOrientation>.of(orientations));
      };
      addTearDown(() =>
          setPreferredOrientationsHook =
              SystemChrome.setPreferredOrientations);

      await _pumpReady(
        tester,
        const VideoPlayerCard(source: 'https://fixture.example/h2.mp4'),
      );

      await tester.tap(find.byTooltip('На весь экран'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byKey(const ValueKey('g1_fullscreen_video')),
          findsOneWidget,
          reason: 'полноэкранная страница открыта');
      expect(orientationLog, isNotEmpty,
          reason: 'вход в полный экран запрашивает смену ориентации');
      expect(
        orientationLog.first,
        containsAll(<DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
        reason: 'полный экран — горизонтальный (ландшафтный) вид',
      );

      // Выход явной кнопкой «Свернуть» внизу полноэкранного плеера.
      await tester.tap(find.byTooltip('Свернуть'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byKey(const ValueKey('g1_fullscreen_video')),
          findsNothing,
          reason: 'выход из полного экрана возвращает на прежний экран');
      expect(orientationLog.last, everyElement(DeviceOrientation.portraitUp),
          reason: 'при выходе прежняя (портретная) ориентация '
              'восстанавливается');

      await _tearDownTree(tester);
    },
  );

  testWidgets(
    'G1-T-GALLERY-VIDEO-OPENS-PLAYER: видео в галерее открывает тот же '
    'плеер: тап по плитке — портретный просмотр, полный экран — '
    'по кнопке «На весь экран» (J2-gallery-video)',
    (tester) async {
      final fake = _FakeVideoPlatform();
      vpi.VideoPlayerPlatform.instance = fake;

      final chat = store.createChat();
      chat.title = 'Видео';
      chat.messages.add(ChatMessage(
        id: 'g1-msg',
        role: 'assistant',
        parts: <MessagePart>[
          const VideoPart.fromUrl('https://cdn.example.com/g1.mp4'),
        ],
      ));

      await tester.pumpWidget(const MaterialApp(
        home: ArtifactsGalleryScreen(),
      ));
      await tester.pump();

      // Плитка видео видна и открывает плеер по тапу.
      expect(find.text('g1.mp4'), findsOneWidget);
      await tester.tap(find.text('g1.mp4'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // J2-gallery-video: тап по плитке — ПОРТРЕТНЫЙ просмотр с единым
      // плеером (контролы, скачивание, шеринг), ландшафт НЕ форсируется.
      expect(find.byKey(const ValueKey('g1_fullscreen_video')), findsNothing,
          reason: 'тап по плитке не открывает полноэкранную страницу');
      expect(find.byType(VideoPlayerCard), findsOneWidget,
          reason: 'видео из галереи играет в том же едином плеере');
      expect(find.byTooltip('На весь экран'), findsOneWidget,
          reason: 'в портретном просмотре доступна кнопка полного экрана');
      expect(fake.calls, isNot(contains('play')),
          reason: 'портретный просмотр не автоплеит — как карточка в чате');

      // Кнопка «На весь экран» открывает полноэкранную страницу.
      await tester.tap(find.byTooltip('На весь экран'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byKey(const ValueKey('g1_fullscreen_video')), findsOneWidget,
          reason: 'полный экран открывается кнопкой плеера');
      // Плеер в галерее тот же: автоплей, скачивание и шаринг доступны.
      expect(fake.calls, contains('play'),
          reason: 'видео в полном экране воспроизводится (автоплей)');
      expect(find.byTooltip('Скачать'), findsOneWidget,
          reason: 'скачивание доступно из полноэкранного плеера');
      expect(find.byTooltip('Поделиться'), findsOneWidget,
          reason: 'шаринг доступен из полноэкранного плеера');

      // Плитка видео не является мёртвой статичной карточкой.
      await _tearDownTree(tester);
      store.chats.clear();
      store.current = null;
    },
  );
}
