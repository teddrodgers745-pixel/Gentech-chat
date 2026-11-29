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
//     тестом файла (исключение «after the test had completed»
//     атрибутируется выполняющемуся тесту). Исправлено в
//     lib/widgets/video_player_card.dart: моно-подписи имени файла без
//     weight-варианта (fontStyle без weight provably безопасен — те же
//     вызовы в f3/f4 зелёные; weight-варианты у fontStyle в
//     виджет-тестированном коде ранее нигде не использовались).
//  2) G1-T-VIDEO-FULLSCREEN: после завершения перехода Navigator
//     помечает накрытый маршрут offstage (opaque MaterialPageRoute),
//     а find.byType по умолчанию пропускает offstage-поддеревья —
//     исходная карточка «не считалась». Ищем с skipOffstage: false.
//  3) G1-T-VIDEO-DOWNLOAD: подтверждение приходит ВТОРОЙ плашкой
//     SnackBar: snack() перед показом вызывает hideCurrentSnackBar,
//     новая плашка показывается только после exit-анимации первой
//     (~250 мс). Одного pump() мало — прокачиваем часы до появления.
//
// G1-fix-tests (CI 46057354306, heal2 не помог — «Run tests»:
// 73 passed, 6 failed, все 6 из этого файла). Корень — НЕ плеер и НЕ
// файлы фреймворка (test/src/binding.dart в стеке — это ФРЕЙМВОРК,
// не репо), а google_fonts, который в тестах грузит шрифт из сети:
//  1) google_fonts: TestWidgetsFlutterBinding глушит HTTP (любой запрос
//     -> 400). google_fonts не находит JetBrainsMono-Regular в assets,
//     идёт за ним в сеть, получает 400 и кидает «Failed to load font
//     with url: https://fonts.gstatic.com/...» из fire-and-forget future
//     (loadFontIfNecessary вызывается через .then(...) без onError) —
//     НЕОБРАБОТАННОЕ async-исключение роняет любой тест, выполняющийся
//     в момент всплытия исключения (в т.ч. после его завершения).
//     Исправление по докам google_fonts (Testing): в main() ДО первого
//     pump запрещаем runtime-загрузку шрифтов:
//     GoogleFonts.config.allowRuntimeFetching = false. Это настройка
//     ТОЛЬКО тестового процесса; загрузка шрифтов из сети на телефоне
//     (прод) сохраняется. По исходникам google_fonts 6.2.x при
//     запрещённом runtime-fetching печатается предупреждение и загрузка
//     просто НЕ ПРЕДПРИНИМАЕТСЯ (без исключения) — сеть в тестах больше
//     не трогается вовсе, источник необработанных исключений исчезает.
//  2) G1-T-VIDEO-DOWNLOAD (test:350, «Found 0 widgets ... Видео
//     сохранено»): две проблемы фикстуры.
//     а) Мок path_provider отвечал на метод «getDownloadsDirectory», а
//        реальный метод канала «plugins.flutter.io/path_provider» —
//        «getDownloadsPath»: мок возвращал _tempDir.path на ЛЮБОЙ
//        метод, и файл «скачивания» записывался мимо каталога Downloads.
//        Исправлено имя метода в моке.
//     б) Поток saveVideoToDevice упирается в FilePicker.platform.saveFile:
//        на Linux-хосте CI это запуск внешнего диалогового процесса
//        (zenity-семейство) — РЕАЛЬНЫЙ I/O, который не разрешается в
//        fake-async вне окон tester.runAsync. Единственного окна 300 мс
//        недостаточно: await «зависает», до fallback-записи в Downloads
//        и второй плашки дело не доходит (Found 0). Внутри цикла
//        прокачки добавлены порции реального времени (runAsync), а
//        метод-канал file_picker замокан синхронным «отменой выбора»
//        (null) — для платформ, где saveFile идёт через channel.
//
// G1-fix-tests-heal2 (CI 46133475467: после heal1 с шрифтами разобрались
// — PLAY-PAUSE/FULLSCREEN/SHARE/GALLERY зелёные — но REPLAY и DOWNLOAD
// всё ещё падают, теперь уже на собственных утверждениях; шрифтовых
// исключений в логе больше нет):
//  1) G1-T-VIDEO-REPLAY («Found 0 widgets with icon U+F00FC»):
//     видео_плеер доставляет события платформы АСИНХРОННО (микротаски),
//     а tester.pump() рендерит кадр синхронно в момент вызова —
//     значение контроллера, обновлённое событием completed, попадает в
//     кадр только на СЛЕДУЮЩУЮ прокачку (контраст: PLAY-PAUSE проходит —
//     там setState вызывается синхронно из тапа ДО pump; в _pumpReady
//     события initialized доехали именно благодаря второму pump).
//     Исправление фикстуры: событие completed фейк-платформы теперь
//     несёт duration И position (= 30 с) — как реальная платформа,
//     где к моменту completed позиция равна длительности; карточка
//     показывает replay по ИНВАРИАНТУ «позиция >= длительность»
//     (v.isCompleted || v.position >= v.duration в _centerButton),
//     а проверка выполняется циклом прокачки до появления иконки.
//  2) G1-T-VIDEO-DOWNLOAD («Found 0 widgets ... Видео сохранено»):
//     поток скачивания в fake-async suspend-ится на КАЖДОМ реальном
//     I/O (чтение исходника, запись в Downloads) и на
//     FilePicker.platform.saveFile; прежние окна (300 мс + 12×80 мс)
//     на CI-машине не гарантировали завершение всей цепочки до
//     финального expect. Исправление фикстуры: канал file_picker
//     замокан под ОБЕИМИ известными именами канала плагина
//     («...filepick» и «...filepicker») — синхронный «отказ от выбора»
//     (null) для любой платформы, где saveFile идёт через channel;
//     цикл прокачки расширен (24 итерации: pump 150 мс fake-времени —
//     прокачка exit/enter-анимаций второй плашки — плюс окно 150 мс
//     реального времени на реальный I/O); после цикла добавлена
//     финальная прокачка до завершения анимаций. Проверяемое поведение
//     не меняется: тап «Скачать» -> «Сохранение видео…» -> файл в
//     каталоге Downloads -> плашка «Видео сохранено: …».
//
// G1-fix-analyze (CI 46134313665, шаг Analyze Code: 1 error + 2 info):
//  Правка G1-fix-tests-heal2 передавала в vpi.VideoEvent именованный
//  параметр `position:` — у VideoEvent в video_player_platform_interface
//  ТАКОГО ПАРАМЕТРА НЕТ (конструктор принимает только eventType,
//  duration, size, rotationCorrection, buffered, isPlaying —
//  pub.dev/docs 6.7.x), тест не компилировался:
//  «The named parameter 'position' isn't defined». Параметр убран —
//  поведение replay от этого НЕ зависит: video_player в собственном
//  eventListener при событии completed сам обновляет VideoPlayerValue:
//  position = value.duration И isCompleted = true (см.
//  packages/video_player/lib/video_player.dart), а карточка показывает
//  replay по инварианту «v.isCompleted || v.position >= v.duration».
//  Заодно закрыты два info prefer_const_constructors в _FakeVideoPlatform:
//  Duration(seconds: 30) и Size(640, 360) — const-значения (const
//  допустим у аргументов, хотя сам VideoEvent не const-конструктор).
//
// G1-fix-analyze-heal1 (CI 46139518808, упал шаг Run tests — единственный
// красный: G1-T-VIDEO-DOWNLOAD, «Found 0 widgets with text containing
// "Видео сохранено"» на строке 510; правка G1-fix-analyze касалась
// только _FakeVideoPlatform и на DOWNLOAD не влияла):
//  Диагноз. Поток saveVideoToDevice после отказа FilePicker уходит в
//  fallback: getDownloadsDirectory() ?? getApplicationDocumentsDirectory().
//  В тестовом окружении на Linux-хосте flutter tool регистрирует
//  dartPluginClass пакета path_provider_linux (PathProviderLinux):
//  он читает xdg-конфиги хоста МИМО метод-канала, поэтому канальный
//  мок 'plugins.flutter.io/path_provider' на каталоги НЕ применяется.
//  На CI-раннере xdg-каталоги (user-dirs.dirs) отсутствуют:
//  getDownloadsPath даёт null, getApplicationDocumentsPath даёт null —
//  path_provider кидает MissingPlatformDirectoryException, outer catch
//  показывает «Не удалось сохранить видео», а подтверждения «Видео
//  сохранено: …» нет (Found 0). Доказательство из лога: канальный мок
//  уже отвечал _tempDir.path на ЛЮБОЙ метод — если бы getDownloads-
//  Directory() шёл через канал, fallback-запись состоялась бы и плашка
//  появилась; значит путь обходил канал (dartPluginClass).
//  Фикс фикстуры (детерминизм без зависимости от хост-машины):
//   1) PathProviderPlatform.instance подменяется на _FakePathProvider,
//      который для getDownloadsPath/getApplicationDocumentsPath (а
//      также временного/поддержки путей) возвращает подготовленный
//      dlDir: fallback-запись гарантированно попадает в каталог
//      Downloads теста. Прежний экземпляр восстанавливается
//      (addTearDown) — соседи по файлу не затронуты.
//   2) Мок канала file_picker на метод saveFile возвращает реальный
//      путь внутри dlDir (имя файла берётся из аргументов вызова) —
//      основной путь сохранения (FilePicker) доводит поток до той же
//      плашки, где saveFile канальный; остальные методы по-прежнему
//      отвечают null («отмена выбора») — поток уходит в fallback,
//      теперь тоже детерминированный.
//
// H2-player (значок паузы + кнопка полного экрана):
//  - H2-T-PAUSE-FADE: значок паузы/воспроизведения исчезает примерно
//    за полсекунды воспроизведения (задержка 300 мс + затухание
//    AnimatedOpacity 200 мс, ключ g1_center_fade); на паузе значок
//    появляется снова и остаётся; таймеры снимаются на паузе и при
//    dispose (нет утечек, нет setState после dispose).
//  - H2-T-FULLSCREEN-BUTTON: кнопка полного экрана есть справа внизу
//    плеера (правее строки времени, у правого края).
//  - H2-T-FULLSCREEN-OPENS: тап по кнопке открывает полноэкранную
//    страницу в ландшафтной ориентации; выход кнопкой «Свернуть»
//    возвращает прежнюю (портретную) ориентацию. Ориентация
//    проверяется через подмену хука setPreferredOrientationsHook
//    (тот же паттерн, что shareFilesHook) — системный канал
//    'flutter/platform' в тестовом окружении недоступен, а SystemChrome
//    без мока кидал бы MissingPluginException из dispose страницы.
//
// H2-player-heal1 (CI 46175981442, упал шаг Run tests — единственный
// красный: H2-T-PAUSE-FADE, «Expected: not contains 'pause' /
// Actual: ['create', 'pause', 'play']»):
//  Абсолютное утверждение `isNot(contains('pause'))` требовало, чтобы
//  платформа вообще не получала pause за весь тест. Затухание значка
//  при этом ДЕМОНСТРИРОВАЛОСЬ корректно (оба предшествующих
//  утверждения зелёные: opacity == 0.0 при продолжающемся
//  воспроизведении), а фиктивный pause был зафиксирован платформой ДО
//  play — вне логики затухания карточки: в
//  lib/widgets/video_player_card.dart нет ни одного вызова pause в
//  путях инициализации и затухания (_initController/_showControls/
//  _onTick/центральный таймер затухания не обращаются к контроллеру
//  вовсе); единственные pause в карточке — явный пользовательский
//  (_onVideoTap при isPlaying) и пауза перед уходом в полный экран
//  (_openFullscreen). Строгий assert ловил служебный вызов
//  video_player, не относящийся к проверяемому поведению. Проверка
//  сделана относительной и семантической (см. тело теста): за окно
//  затухания НЕ появляется НОВЫХ pause, а значок после затухания
//  остаётся в дереве иконкой паузы (isPlaying == true) — видео
//  продолжает играть.
//
// J2-gallery-video (портретный путь галереи + центрирование полного
// экрана):
//  - G1-T-GALLERY-VIDEO-OPENS-PLAYER переведён на новый контракт:
//    тап по видео-плитке галереи открывает ПОРТРЕТНЫЙ просмотр
//    (единый VideoPlayerCard, ландшафт не форсируется), полный экран —
//    кнопкой «На весь экран» (J2-T-* тесты — в
//    test/j2_gallery_video_test.dart);
//  - полноэкранная страница больше не смещает видео: AppBar/SafeArea
//    перед Center центрировали видео в области НИЖЕ AppBar; теперь
//    видеослой занимает весь экран (Positioned.fill), а имя и кнопки
//    скачивания/шеринга — оверлеем в SafeArea.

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
  ///
  /// G1-fix-analyze: у vpi.VideoEvent (video_player_platform_interface)
  /// НЕТ именованного параметра `position` — прежняя правка передавала
  /// `position:` и файл не компилировался (CI 46134313665,
  /// undefined_named_parameter). Событию completed достаточно
  /// eventType + duration: сам video_player при получении completed
  /// обновляет VideoPlayerValue — position = duration и isCompleted =
  /// true (eventListener в video_player/lib/video_player.dart) —
  /// карточка показывает replay по инварианту
  /// «v.isCompleted || v.position >= v.duration» независимо от того,
  /// какая из двух веток сработала.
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
///
/// G1-fix-analyze-heal1: на Linux-хосте flutter tool регистрирует
/// dartPluginClass path_provider_linux (PathProviderLinux), который
/// читает xdg-конфиги хоста МИМО метод-канала — канальный мок на
/// каталоги не применяется, а на CI-раннере xdg-каталоги отсутствуют
/// (null -> MissingPlatformDirectoryException -> «Не удалось сохранить
/// видео»). Подмена singleton даёт детерминированный каталог загрузок
/// независимо от состояния хост-машины.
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
  // Binding глушит HTTP (400 на всё), попытка догрузить шрифт из сети
  // кидала необработанное исключение, ронявшее тесты файла. Флаг
  // ставится ДО первого pump, один раз на процесс тестов (см.
  // доки google_fonts, раздел Testing). Поведение приложения на
  // телефоне не меняется — это настройка только тестов.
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
      //
      // G1-fix-tests-heal2: события платформы доставляются контроллеру
      // асинхронно (микротаски), а pump() рисует кадр синхронно —
      // обновлённое значение попадает в дерево на следующей прокачке.
      // Прокачиваем часы до появления иконки повтора.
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
      // seekTo/play — асинхронные вызовы платформы: прокачиваем до
      // фиксации обоих вызовов в фейке.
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
      // G1-video-player-heal2: после завершения перехода Navigator
      // помечает накрытый маршрут offstage, а find.byType по умолчанию
      // пропускает offstage-поддеревья (Found 1 вместо 2 в CI). Оба
      // плеера считаем с skipOffstage: false: исходный (карточка чата)
      // + полноэкранный — тот же единый виджет, а не вторая реализация.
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
      // G1-fix-tests: у path_provider метод канала называется
      // «getDownloadsPath» (а не «getDownloadsDirectory», как в прежнем
      // моке). Прежний мок отвечал _tempDir.path на ЛЮБОЙ метод, и файл
      // «скачивания» записывался мимо dlDir — последняя проверка файла
      // в каталоге Downloads не могла пройти даже при появившейся
      // плашке. Возвращаем каталог загрузок именно для getDownloadsPath.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async =>
            call.method == 'getDownloadsPath' ? dlDir.path : _tempDir!.path,
      );
      // G1-fix-analyze-heal1: dartPluginClass path_provider_linux
      // (PathProviderLinux) на Linux-хосте читает xdg-конфиги МИМО
      // метод-канала, поэтому канальный мок на каталоги не действует,
      // а на CI-раннере xdg-каталоги отсутствуют -> MissingPlatform-
      // DirectoryException -> «Не удалось сохранить видео» вместо
      // подтверждения (Found 0 в CI 46139518808). Подменяем
      // PathProviderPlatform.instance фейком с детерминированным
      // каталогом загрузок; прежний экземпляр восстанавливается.
      final savedProvider = PathProviderPlatform.instance;
      addTearDown(() => PathProviderPlatform.instance = savedProvider);
      PathProviderPlatform.instance = _FakePathProvider(dlDir.path);
      // G1-fix-tests-heal2: на платформах, где FilePicker.saveFile идёт
      // через method channel, ответ даётся синхронно в fake-времени.
      // G1-fix-analyze-heal1: метод saveFile возвращает реальный путь
      // внутри dlDir (имя файла — из аргументов вызова) — основной путь
      // сохранения доводит поток до плашки «Видео сохранено: …».
      // Остальные методы отвечают null («отмена выбора») — поток
      // детерминированно уходит в fallback-запись в каталог Downloads.
      // Мок ставится под ОБЕИМИ известными именами канала file_picker
      // (историческая усечённая «...filepick» и полная «...filepicker»);
      // лишняя регистрация безвредна — перехватывается тот канал,
      // который реально используется плагином.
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

      // G1-fix-tests: подтверждение приходит ВТОРОЙ плашкой SnackBar
      // (snack() перед показом вызывает hideCurrentSnackBar: первая
      // уходит с exit-анимацией ~250 мс — одного pump() мало, прокачиваем
      // часы). Кроме того, поток скачивания на каждом реальном I/O
      // (чтение исходника, FilePicker, запись в Downloads) suspend-ится
      // в fake-async: вне окон tester.runAsync await не разрешается.
      // G1-fix-tests-heal2: на CI-машине прежних 12×80 мс реального
      // времени не хватило, чтобы вся цепочка дошла до второй плашки
      // (Found 0). Расширяем цикл: 24 итерации, каждая даёт вводу-выводу
      // окно 150 мс реального времени и прокачивает 150 мс fake-времени
      // (exit/enter-анимации второй плашки ~500 мс суммарно).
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
      // старта воспроизведения. video_player может доставлять платформе
      // собственные служебные вызовы вне логики карточки (в CI-логе
      // фиктивная pause фиксировалась ДО play), поэтому проверка
      // относительная: за окно затухания не должно появиться НИ ОДНОЙ
      // НОВОЙ паузы.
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
      // ChatMessage не имеет const-конструктора (мутабельные поля) —
      // эталон f5_gallery_media_test.dart; внутренняя VideoPart — const.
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
