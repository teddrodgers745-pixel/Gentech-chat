// Copyright (c) 2026 Minkail. All rights reserved.
//
// F5-gallery-image-load: галерея наполняется сгенерированным медиа
// из истории чатов (выбранное решение — источник правды ChatStore).
//
// F5-T-GALLERY-IMAGE-AND-VIDEO: ImagePart (локальный), markdown-ссылка
// на file:// (как отдаёт ImagesApiExecutor) и VideoPart попадают в
// галерею; текст, источники и PendingPart медиа не считаются,
// пользовательские сообщения не сканируются.
// F5-T-GALLERY-DEDUP: один и тот же URL в галерее единожды.
// F5-T-GALLERY-NEWEST-FIRST: медиа свежего чата выше.
//
// J3-download-mediastore: сохранение картинки из чата
// (saveChatImageToDevice) регистрирует её в системной галерее
// (MediaStore) через подменяемый хук saveToGalleryHook.
//
// J5-image-viewer: J5-T-GALLERY-VIEWER — просмотр галереи использует
// тот же FullscreenImageViewer, что и чат: двойной тап зумит до ~2x,
// повторный двойной тап возвращает к fit.
//
// J5-fix-tests-heal2 (по логу CI run 46278151832): события TestGesture
// по умолчанию несут timeStamp = Duration.zero и НЕ продвигаются
// tester.pump, а распознаватель двойного тапа FullscreenImageViewer
// отсекает дельту между тапами < 40 мс как «дребезг». Симуляция задаёт
// явные нарастающие метки времени (см. тест ниже); продакшн-код не
// менялся — на устройстве метки ставит платформа.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/core/utils/device_media_saver.dart';
import 'package:gentech_chat/features/gallery/artifacts_gallery_screen.dart';
import 'package:gentech_chat/features/gallery/generated_media_collector.dart';
import 'package:gentech_chat/models/chat_message.dart';
// J5-image-viewer-heal1: тип `Chat` объявлен в lib/models.dart (его
// импортирует и artifacts_gallery_screen.dart) — без этого импорта
// `ArtifactsGalleryScreen(chats: <Chat>[chat])` не компилировалось
// (analyzer: The name 'Chat' isn't a type). show Chat — без риска
// пересечений имён с уже импортированными библиотеками.
import 'package:gentech_chat/models.dart' show Chat;
import 'package:gentech_chat/widgets/message_view.dart';

void main() {
  tearDown(() {
    // Не оставляем тестовые чаты в глобальном хранилище.
    store.chats.clear();
    store.current = null;
  });

  test(
    'F5-T-GALLERY-IMAGE-AND-VIDEO: картинки и видео из чатов '
    'попадают в галерею',
    () {
      final chat = store.createChat();
      chat.title = 'Медиа';
      chat.messages.add(ChatMessage(
        id: 'm1',
        role: 'assistant',
        parts: <MessagePart>[
          const ImagePart.fromPath('/storage/emulated/0/GenTech/img_a.png'),
        ],
      ));
      // Markdown-ссылка на материализованный файл — путь ImagesApiExecutor.
      chat.messages.add(ChatMessage(
        id: 'm2',
        role: 'assistant',
        content: '![изображение](file:///data/user/0/app/files/img_b.png)',
      ));
      chat.messages.add(ChatMessage(
        id: 'm3',
        role: 'assistant',
        parts: <MessagePart>[
          const VideoPart.fromUrl('https://cdn.example.com/v.mp4'),
        ],
      ));
      // НЕ медиа: текст, источники, ожидающая задача, сообщение пользователя.
      chat.messages.add(ChatMessage(
        id: 'm4',
        role: 'assistant',
        content: 'Обычный текст',
        parts: <MessagePart>[
          const TextPart('', sources: <String>['https://example.com']),
          const PendingPart(name: 'Генерация видео', jobId: 'job-1'),
        ],
      ));
      chat.messages.add(ChatMessage(
        id: 'm5',
        role: 'user',
        content: '![подделка](https://evil.example.com/x.png)',
      ));

      final items = GeneratedMediaCollector.collect(store.chats);

      expect(items, hasLength(3));
      // Свежие сообщения — первыми (m3 -> m2 -> m1).
      expect(items[0].isVideo, isTrue);
      expect(items[0].path, 'https://cdn.example.com/v.mp4');
      expect(items[0].isLocal, isFalse);
      expect(items[1].isVideo, isFalse);
      expect(items[1].path, '/data/user/0/app/files/img_b.png');
      expect(items[1].isLocal, isTrue);
      expect(items[2].path, '/storage/emulated/0/GenTech/img_a.png');
      expect(items[2].isLocal, isTrue);
    },
  );

  test(
    'F5-T-GALLERY-DEDUP: один и тот же URL не дублируется в галерее',
    () {
      final chat = store.createChat();
      chat.messages.add(ChatMessage(
        id: 'a1',
        role: 'assistant',
        content: '![x](https://cdn.example.com/i.png)',
      ));
      chat.messages.add(ChatMessage(
        id: 'a2',
        role: 'assistant',
        parts: <MessagePart>[
          const ImagePart.fromUrl('https://cdn.example.com/i.png'),
        ],
      ));
      chat.messages.add(ChatMessage(
        id: 'a3',
        role: 'assistant',
        content: '![x](https://cdn.example.com/i.png)',
      ));

      final items = GeneratedMediaCollector.collect(store.chats);

      expect(items, hasLength(1));
      expect(items.single.path, 'https://cdn.example.com/i.png');
    },
  );

  test(
    'F5-T-GALLERY-NEWEST-FIRST: медиа свежего чата выше старого',
    () {
      final older = store.createChat();
      older.updatedAt = DateTime.now().subtract(const Duration(hours: 2));
      older.messages.add(ChatMessage(
        id: 'o1',
        role: 'assistant',
        parts: <MessagePart>[
          const ImagePart.fromUrl('https://cdn.example.com/old.png'),
        ],
      ));
      final newer = store.createChat();
      newer.updatedAt = DateTime.now();
      newer.messages.add(ChatMessage(
        id: 'n1',
        role: 'assistant',
        parts: <MessagePart>[
          const ImagePart.fromUrl('https://cdn.example.com/new.png'),
        ],
      ));

      final items = GeneratedMediaCollector.collect(store.chats);

      expect(items.first.path, 'https://cdn.example.com/new.png');
      expect(items.last.path, 'https://cdn.example.com/old.png');
    },
  );

  testWidgets(
    'J3-T-IMAGE-GALLERY: сохранение картинки из чата регистрирует её '
    'в системной галерее (MediaStore)',
    (tester) async {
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

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () =>
                    saveChatImageToDevice(context, _fixtureImageDataUrl()),
                child: const Text('save'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('save'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      for (var i = 0;
          i < 12 &&
              find
                  .textContaining('Изображение сохранено в галерею')
                  .evaluate()
                  .isEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      await tester.pump(const Duration(milliseconds: 200));

      expect(hookedIsVideo, isFalse,
          reason: 'путь сохранения картинки обязан уведомлять системную '
              'галерею (MediaStore)');
      expect(hookedBytes, isNotNull,
          reason: 'в галерею уходят реальные байты картинки');
      expect(hookedName, startsWith('img_'),
          reason: 'имя файла сохраняется для записи в галерею');
      expect(find.textContaining('Изображение сохранено в галерею'),
          findsOneWidget,
          reason: 'картинка появляется в галерее системы');
    },
  );

  testWidgets(
    'J5-T-GALLERY-VIEWER: двойной тап в просмотре галереи зумит до ~2x, '
    'повторный двойной тап возвращает к fit (как в чате)',
    (tester) async {
      final chat = store.createChat();
      chat.messages.add(ChatMessage(
        id: 'j5-gallery',
        role: 'assistant',
        parts: <MessagePart>[
          const ImagePart.fromPath('/storage/emulated/0/GenTech/img_a.png'),
        ],
      ));

      await tester.pumpWidget(MaterialApp(
        home: ArtifactsGalleryScreen(chats: <Chat>[chat]),
      ));
      await tester.pumpAndSettle();

      // Тап по плитке открывает полноэкранный просмотр (тот же
      // FullscreenImageViewer, что и в чате).
      await tester.tap(
        find.byKey(
          const ValueKey('gallery_tile_/storage/emulated/0/GenTech/img_a.png'),
        ),
      );
      await tester.pumpAndSettle();

      // J5-image-viewer-heal1: у InteractiveViewer нет геттера `controller`
      // — переданный TransformationController читается из публичного поля
      // `transformationController` виджета.
      final TransformationController controller = tester
          .widget<InteractiveViewer>(
              find.byKey(const ValueKey('fullscreen_image_viewer')))
          .transformationController!;

      expect(controller.value.getMaxScaleOnAxis(), closeTo(1.0, 0.01),
          reason: 'просмотр открывается с исходным масштабом (fit)');

      // Первый двойной тап — зум in до ~2x.
      //
      // J5-fix-tests-heal2: события TestGesture по умолчанию несут нулевые
      // метки времени и не продвигаются tester.pump — распознаватель
      // отсекает дельту < 40 мс как дребезг. Явные нарастающие метки
      // задают реалистичную паузу ~120 мс между тапами.
      final Finder tapTarget =
          find.byKey(const ValueKey('fullscreen_image_double_tap'));
      final Offset center = tester.getCenter(tapTarget);
      final TestGesture gesture = await tester.startGesture(center);
      await gesture.up(timeStamp: const Duration(milliseconds: 1040));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.down(
        center,
        timeStamp: const Duration(milliseconds: 1160),
      );
      await gesture.up(timeStamp: const Duration(milliseconds: 1200));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(controller.value.getMaxScaleOnAxis(), closeTo(2.0, 0.01),
          reason: 'двойной тап зумит до ~2x — так же, как в чате');

      // Повторный двойной тап — зум out к fit (масштаб 1). Метки времени
      // второй пары продолжают нарастать (2040 → 2200 мс): дельта между
      // парами (840 мс) больше окна 300 мс — пары не склеиваются.
      final TestGesture gesture2 = await tester.startGesture(
        tester.getCenter(tapTarget),
      );
      await gesture2.up(timeStamp: const Duration(milliseconds: 2040));
      await tester.pump(const Duration(milliseconds: 100));
      await gesture2.down(
        tester.getCenter(tapTarget),
        timeStamp: const Duration(milliseconds: 2160),
      );
      await gesture2.up(timeStamp: const Duration(milliseconds: 2200));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(controller.value.getMaxScaleOnAxis(), closeTo(1.0, 0.01),
          reason: 'повторный двойной тап возвращает к fit');
    },
  );
}

/// data:image — один из источников _PartImage (как отдаёт медиа-
/// генерация); сохранение не должно зависеть от сети/диска.
String _fixtureImageDataUrl() =>
    'data:image/png;base64,${base64Encode(List<int>.filled(48, 9))}';
