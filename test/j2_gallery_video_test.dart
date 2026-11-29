// Copyright (c) 2026 Minkail. All rights reserved.
//
// J2-gallery-video: именованные живые тесты пути «галерея -> видео».
//
// До J2 тап по видео-плитке галереи сразу открывал полноэкранную
// ландшафтную страницу (openFullscreenVideo) — пользователь не видел
// портретный плеер, а в полноэкранной странице видео сидело ниже
// центра экрана (AppBar + SafeArea смещали область центрирования).
//
//  - J2-T-GALLERY-PORTRAIT: тап по плитке открывает ПОРТРЕТНЫЙ просмотр
//    с единым VideoPlayerCard (кнопка «На весь экран» доступна),
//    ландшафт НЕ форсируется (хук ориентации не вызывается вовсе);
//  - J2-T-FULLSCREEN-CENTERED: кнопка «На весь экран» открывает
//    ландшафтную страницу, центр видеослоя совпадает с центром экрана;
//  - J2-T-EXIT: выход («Свернуть») возвращает портрет и прежний экран,
//    ориентация portraitUp восстановлена.
//
// J2-gallery-video-heal1 (CI 46254846879, упал шаг Run tests —
// единственный красный: J2-T-FULLSCREEN-CENTERED):
//  1) предупреждение tap() на строке 233: центр подписи плитки
//     «j2.mp4» на Offset(139.3, 368.7) лежит ЗА границами корня
//     Size(800.0, 360.0). Причина: тест ставил ландшафтную поверхность
//     1600x720 физ. (800x360 лог.), а портретная сетка галереи
//     (плитки ~255 лог. пикселей высотой + AppBar + переключатель
//     разделов) выезжает за нижний край 360-пиксельного окна —
//     подпись плитки оказалась на y≈369, тап проходил «мимо»
//     (HitTestResult — только корень).
//  2) исключение на строке 239: «На весь экран» — Found 0 widgets.
//     Следствие п.1: портретный просмотр не открылся, кнопки нет.
//
// Исправление фикстуры (проверяемое поведение НЕ меняется):
// поверхность теста возвращена к штатным 800x600 логических
// пикселей — как в зелёных J2-T-GALLERY-PORTRAIT/J2-T-EXIT и в
// G1-T-GALLERY-VIDEO-OPENS-PLAYER. Ориентация полного экрана
// проверяется независимо через подменённый хук (orientationLog:
// содержит landscapeLeft/landscapeRight), а контракт центрирования
// от пропорций поверхности не зависит — полноэкранная страница
// (Positioned.fill + Center) центрирует видеослой в ЛЮБЫХ границах
// экрана, и проверка getRect «центр видео == центр страницы» остаётся
// честной. Увеличивать поверхность нельзя и в другую сторону: при
// высоте 360 лог. пикселей портретный просмотр VideoPlayerCard
// (AspectRatio 16/9 по всей ширине + футер) не помещается в тело
// страницы под AppBar — RenderFlex overflow.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/features/gallery/artifacts_gallery_screen.dart';
import 'package:gentech_chat/models/chat_message.dart';
import 'package:gentech_chat/widgets/video_player_card.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart' show VideoPlayer;
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Фейк платформенной реализации video_player (по образу G1/H1):
/// и старое (create/buildView), и новое (createWithOptions/
/// buildViewWithOptions) API; события initialized (30 с, 640x360);
/// play/pause/seekTo/dispose записываются. Поддерживает несколько
/// одновременных плееров (превью плитки + портретный просмотр +
/// полноэкранный плеер).
class _FakeVideoPlatform extends VideoPlayerPlatform {
  final List<String> calls = <String>[];
  final Map<int, StreamController<VideoEvent>> _events =
      <int, StreamController<VideoEvent>>{};
  int _nextPlayerId = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int> create(DataSource dataSource) async {
    calls.add('create');
    return _nextPlayerId++;
  }

  @override
  Future<int> createWithOptions(VideoCreationOptions options) async {
    calls.add('create');
    return _nextPlayerId++;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    final controller = StreamController<VideoEvent>();
    _events[playerId] = controller;
    controller.add(VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 30),
      size: const Size(640, 360),
    ));
    return controller.stream;
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> play(int playerId) async {
    calls.add('play');
  }

  @override
  Future<void> pause(int playerId) async {
    calls.add('pause');
  }

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> dispose(int playerId) async {
    calls.add('dispose');
    final c = _events.remove(playerId);
    await c?.close();
  }

  @override
  Widget buildView(int playerId) => const ColoredBox(color: Colors.black);

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const ColoredBox(color: Colors.black);
}

/// Пустая конкретная реализация для восстановления состояния платформы
/// после теста (addTearDown), как в H1.
class _PlaceholderVideoPlatform extends VideoPlayerPlatform {}

/// Лог запросов смены ориентации (через подмену хука — паттерн H2).
final List<List<DeviceOrientation>> orientationLog =
    <List<DeviceOrientation>>[];

void _installOrientationHook() {
  orientationLog.clear();
  setPreferredOrientationsHook = (List<DeviceOrientation> orientations) async {
    orientationLog.add(List<DeviceOrientation>.of(orientations));
  };
}

void _restoreOrientationHook() {
  setPreferredOrientationsHook = SystemChrome.setPreferredOrientations;
}

void _installFakePlatform() {
  VideoPlayerPlatform.instance = _FakeVideoPlatform();
  addTearDown(
      () => VideoPlayerPlatform.instance = _PlaceholderVideoPlatform());
}

/// Фикстура: чат со сгенерированным видео — элемент галереи (как в G1).
void _seedGalleryVideo() {
  final chat = store.createChat();
  chat.title = 'J2';
  chat.messages.add(ChatMessage(
    id: 'j2-msg',
    role: 'assistant',
    parts: const <MessagePart>[
      VideoPart.fromUrl('https://cdn.example.com/j2.mp4'),
    ],
  ));
}

Future<void> _pumpGallery(WidgetTester tester) async {
  await tester.pumpWidget(const MaterialApp(home: ArtifactsGalleryScreen()));
  await tester.pump();
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() {
    VideoPreviewCache.instance.clearForTests();
    store.chats.clear();
    store.current = null;
  });

  testWidgets(
    'J2-T-GALLERY-PORTRAIT: тап по видео-плитке открывает портретный '
    'просмотр (единый плеер с кнопкой «На весь экран»), ландшафт '
    'не форсируется',
    (tester) async {
      _installFakePlatform();
      _installOrientationHook();
      addTearDown(_restoreOrientationHook);

      _seedGalleryVideo();
      await _pumpGallery(tester);

      expect(find.text('j2.mp4'), findsOneWidget);
      await tester.tap(find.text('j2.mp4'));
      await tester.pump();
      await tester.pumpAndSettle();

      // Портретный просмотр: единый плеер на отдельной странице,
      // полноэкранной ландшафтной страницы НЕТ.
      expect(find.byType(VideoPlayerCard), findsOneWidget,
          reason: 'тап по плитке открывает портретный просмотр '
              'с единым плеером');
      expect(find.byKey(const ValueKey('g1_fullscreen_video')), findsNothing,
          reason: 'тап по плитке не открывает полноэкранную страницу');

      // Ни ландшафта, ни чего-либо ещё: ориентация не менялась вовсе —
      // пользователь видит портретный плеер.
      expect(orientationLog, isEmpty,
          reason: 'тап по видео-плитке не должен форсировать ориентацию');

      // Контролы и кнопка полного экрана доступны в портрете.
      expect(find.byTooltip('На весь экран'), findsOneWidget,
          reason: 'полный экран доступен кнопкой в портретном просмотре');

      // Портретный просмотр не автоплеит (как карточка в чате): play
      // запускает пользователь.
      final fake = VideoPlayerPlatform.instance as _FakeVideoPlatform;
      expect(fake.calls, isNot(contains('play')),
          reason: 'портретный просмотр не автоплеит');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets(
    'J2-T-FULLSCREEN-CENTERED: «На весь экран» открывает ландшафтную '
    'страницу, видео отцентрировано вертикально и горизонтально',
    (tester) async {
      _installFakePlatform();
      _installOrientationHook();
      addTearDown(_restoreOrientationHook);

      // J2-gallery-video-heal1 (CI 46254846879): поверхность теста —
      // штатные 800x600 логических пикселей (как в зелёных
      // J2-T-GALLERY-PORTRAIT/J2-T-EXIT). Ранее здесь ставилась
      // ландшафтная поверхность 1600x720 физ. (800x360 лог.):
      // портретная сетка галереи выезжала за нижний край (центр
      // подписи плитки «j2.mp4» на y≈369 при высоте 360), тап по
      // плитке проходил «мимо», портретный просмотр не открывался,
      // и тап по «На весь экран» не находил ни одного виджета.
      // Ориентация полного экрана проверяется независимо через хук
      // (orientationLog), а центрирование видеослоя полноэкранной
      // страницей не зависит от пропорций поверхности — проверка
      // getRect «центр видео == центр страницы» остаётся честной.
      _seedGalleryVideo();
      await _pumpGallery(tester);

      // Тап по плитке -> портретный просмотр; ориентация не менялась.
      await tester.tap(find.text('j2.mp4'));
      await tester.pumpAndSettle();
      expect(orientationLog, isEmpty,
          reason: 'до кнопки полного экрана ландшафт не форсируется');

      // Тап по кнопке полного экрана -> полноэкранная страница.
      await tester.tap(find.byTooltip('На весь экран'));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('g1_fullscreen_video')), findsOneWidget,
          reason: 'полноэкранная страница открыта');
      expect(
        orientationLog.first,
        containsAll(<DeviceOrientation>[
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
        reason: 'полный экран — горизонтальный (ландшафтный) вид',
      );

      // Центр видеослоя совпадает с центром экрана (и по X, и по Y) —
      // видео больше не «спущено вниз» из-за AppBar/SafeArea.
      final pageRect = tester.getRect(
          find.byKey(const ValueKey('g1_fullscreen_video')));
      final videoRect = tester.getRect(find.descendant(
        of: find.byKey(const ValueKey('g1_fullscreen_video')),
        matching: find.byType(VideoPlayer),
      ));
      expect((videoRect.center.dx - pageRect.center.dx).abs(), lessThan(1.0),
          reason: 'видео отцентрировано горизонтально');
      expect((videoRect.center.dy - pageRect.center.dy).abs(), lessThan(1.0),
          reason: 'видео отцентрировано вертикально — центр видеослоя '
              'совпадает с центром экрана');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );

  testWidgets(
    'J2-T-EXIT: выход из полного экрана возвращает портрет '
    '(прежний экран) и прежнюю ориентацию',
    (tester) async {
      _installFakePlatform();
      _installOrientationHook();
      addTearDown(_restoreOrientationHook);

      _seedGalleryVideo();
      await _pumpGallery(tester);

      await tester.tap(find.text('j2.mp4'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('На весь экран'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byKey(const ValueKey('g1_fullscreen_video')), findsOneWidget,
          reason: 'полноэкранная страница открыта');

      // Выход явной кнопкой «Свернуть» (контролы ещё видимы: прошло
      // ~1 с, а не 4 с до автоскрытия — паттерн H2-T-FULLSCREEN-OPENS).
      await tester.tap(find.byTooltip('Свернуть'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byKey(const ValueKey('g1_fullscreen_video')), findsNothing,
          reason: 'полноэкранная страница закрыта');
      expect(find.byType(VideoPlayerCard), findsOneWidget,
          reason: 'возвращены в портретный просмотр видео из галереи');
      expect(orientationLog.last, everyElement(DeviceOrientation.portraitUp),
          reason: 'при выходе прежняя (портретная) ориентация '
              'восстанавливается');

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}
