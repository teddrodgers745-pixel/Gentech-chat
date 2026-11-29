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

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/app_state.dart';
import 'package:gentech_chat/core/models/message_part.dart';
import 'package:gentech_chat/core/utils/device_media_saver.dart';
import 'package:gentech_chat/features/gallery/generated_media_collector.dart';
import 'package:gentech_chat/models/chat_message.dart';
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
}

/// data:image — один из источников _PartImage (как отдаёт медиа-
/// генерация); сохранение не должно зависеть от сети/диска.
String _fixtureImageDataUrl() =>
    'data:image/png;base64,${base64Encode(List<int>.filled(48, 9))}';
