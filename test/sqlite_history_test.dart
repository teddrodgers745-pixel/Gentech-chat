// Copyright (c) 2026 Minkail. All rights reserved.

// SQLite-история: миграция из JSON одной транзакцией с квитанцией,
// сверка количества/порядка/сумм, повтор после прерывания, битый
// исходник, каскадное удаление, сохранение одного сообщения диффом,
// неизвестные поля payload, ленивая загрузка и интеграция ChatStore.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_common_ffi.dart';

import '../lib/app_state.dart';
import '../lib/core/history/history_db.dart';
import '../lib/core/storage.dart';
import '../lib/models/chat.dart';
import '../lib/models/chat_message.dart';

Map<String, dynamic> _message(
  String id,
  String role,
  String content, {
  Map<String, dynamic> extra = const <String, dynamic>{},
}) =>
    <String, dynamic>{
      'id': id,
      'role': role,
      'content': content,
      'reasoning': '',
      'toolName': '',
      'toolArgs': '',
      'toolResult': '',
      'toolStatus': 'done',
      'errorCode': '',
      'errorText': '',
      'partSchemaVersion': 2,
      'parts': <dynamic>[],
      'createdAt': '2026-12-01T10:00:00.000',
      ...extra,
    };

Map<String, dynamic> _chat(
  String id,
  String title,
  List<Map<String, dynamic>> messages, {
  String updatedAt = '2026-12-01T10:00:00.000',
  Map<String, dynamic> extra = const <String, dynamic>{},
}) =>
    <String, dynamic>{
      'id': id,
      'title': title,
      'updatedAt': updatedAt,
      'createdAt': '2026-12-01T09:00:00.000',
      'modelId': '',
      'modelConnectionId': '',
      'modelProviderId': '',
      'totalCost': 0,
      'messages': messages,
      ...extra,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tempDir;
  var dbSeq = 0;

  HistoryDb freshDb() {
    dbSeq++;
    return HistoryDb(path: '${tempDir.path}/history_$dbSeq.db');
  }

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gentech_sqlite_');
    ChatHistoryGuard.markOk();
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('миграция', () {
    test('синтетика: квитанция, порядок, неизвестные поля, суммы',
        () async {
      final db = freshDb();
      final rawChats = <dynamic>[
        _chat('c1', 'Первый', <Map<String, dynamic>>[
          _message('m1', 'user', 'привет'),
          _message('m2', 'assistant', 'ответ', extra: <String, dynamic>{
            'reasoning': 'думал',
            'futureField': <String, dynamic>{'x': 1},
            'generationSnapshot': <String, dynamic>{
              'route': 'text',
              'modelId': 'model-a',
              'connectionId': 'conn',
              'connectionBaseUrl': 'https://example.com',
              'prompt': 'привет',
              'parameters': <String, dynamic>{},
              'snapshotFuture': 'да',
            },
            'generatedFile': <String, dynamic>{
              'fileName': 'doc.pdf',
              'format': 'pdf',
              'mimeType': 'application/pdf',
              'sizeBytes': 1234,
              'localPath': '/tmp/doc.pdf',
              'sourceHash': 'abc',
              'createdAt': '2026-12-01T10:01:00.000',
            },
            'parts': <dynamic>[
              <String, dynamic>{'type': 'text', 'text': 'ответ'},
              <String, dynamic>{
                'type': 'future_part',
                'payload': 42,
              },
            ],
          }),
          _message('m3', 'tool_call', '', extra: <String, dynamic>{
            'toolName': 'search',
            'toolArgs': '{"q":"x"}',
            'toolResult': 'нашлось',
            'toolStatus': 'done',
          }),
        ], extra: <String, dynamic>{'chatFuture': true}),
        _chat('c2', 'Второй', <Map<String, dynamic>>[
          _message('m4', 'user', 'ещё'),
        ], updatedAt: '2026-12-02T10:00:00.000'),
      ];
      final sourceRaw = jsonEncode(rawChats);

      final receipt = await db.migrate(
        rawChats: rawChats,
        sourceRaw: sourceRaw,
        sourceKind: 'shared_preferences_json',
        currentChatId: 'c2',
      );
      expect(receipt.chatCount, 2);
      expect(receipt.messageCount, 4);
      expect(receipt.sourceSha256, HistoryDb.sha256Of(sourceRaw));
      expect(await db.hasPostMigrationWrites(), isFalse);
      expect(await db.currentChatId(), 'c2');

      // Порядок списка — по updatedAt убыванию, как старая загрузка.
      final metas = await db.loadChatMetas();
      expect(metas.map((c) => c.id), <String>['c2', 'c1']);
      // Ленивая загрузка: метаданные без сообщений, счётчик есть.
      expect(metas.every((c) => !c.messagesLoaded), isTrue);
      expect(metas.last.messageCount, 3);
      expect(metas.last.unknownFields['chatFuture'], isTrue);

      final messages = await db.loadMessages('c1');
      expect(messages.map((m) => m.id), <String>['m1', 'm2', 'm3']);
      final m2 = messages[1];
      expect(m2.reasoning, 'думал');
      expect(m2.unknownFields['futureField'],
          <String, dynamic>{'x': 1});
      expect(m2.generationSnapshot?.unknownFields['snapshotFuture'],
          'да');
      expect(m2.generatedFile?.fileName, 'doc.pdf');
      // Неизвестная часть и неизвестные поля переживают круг.
      final roundTrip = m2.toJson();
      expect(roundTrip['futureField'], <String, dynamic>{'x': 1});
      expect(
        (roundTrip['generationSnapshot']
            as Map<String, dynamic>)['snapshotFuture'],
        'да',
      );
      expect(messages[2].toolName, 'search');

      // Контрольные суммы строк соответствуют payload; подмена
      // payload обнаруживается пересчётом суммы.
      final rows = await db.debugMessageRows('c1');
      for (final row in rows) {
        expect(
          row['payload_sha256'],
          HistoryDb.sha256Of(row['payload_json'] as String),
        );
      }
      await db.debugExecute(
        "UPDATE messages SET payload_json = '{}' "
        "WHERE chat_id = 'c1' AND position = 0",
      );
      final tampered = (await db.debugMessageRows('c1')).first;
      expect(
        tampered['payload_sha256'],
        isNot(HistoryDb.sha256Of(tampered['payload_json'] as String)),
        reason: 'подмена payload видна по контрольной сумме',
      );
      await db.close();
    });

    test('10000 сообщений мигрируют и читаются по чатам', () async {
      final db = freshDb();
      final rawChats = <dynamic>[
        for (var c = 0; c < 10; c++)
          _chat('chat$c', 'Чат $c', <Map<String, dynamic>>[
            for (var i = 0; i < 1000; i++)
              _message('m${c}_$i', i.isEven ? 'user' : 'assistant',
                  'сообщение $i чата $c'),
          ], updatedAt: '2026-12-${10 + c}T10:00:00.000'),
      ];
      final receipt = await db.migrate(
        rawChats: rawChats,
        sourceRaw: jsonEncode(rawChats),
        sourceKind: 'shared_preferences_json',
      );
      expect(receipt.chatCount, 10);
      expect(receipt.messageCount, 10000);
      final messages = await db.loadMessages('chat3');
      expect(messages.length, 1000);
      expect(messages.first.id, 'm3_0');
      expect(messages.last.id, 'm3_999');
      final recent = await db.loadRecentMessages('chat3', limit: 5);
      expect(recent.map((m) => m.id),
          <String>['m3_995', 'm3_996', 'm3_997', 'm3_998', 'm3_999']);
      await db.close();
    });

    test('битый и частичный исходник: миграция не стартует, '
        'повтор с целым работает', () async {
      final db = freshDb();
      // Дублирующийся id чата.
      await expectLater(
        db.migrate(
          rawChats: <dynamic>[
            _chat('c1', 'А', const []),
            _chat('c1', 'Б', const []),
          ],
          sourceRaw: '[]',
          sourceKind: 'shared_preferences_json',
        ),
        throwsA(isA<HistoryMigrationException>()),
      );
      expect(await db.receipt(), isNull);
      // Сообщение без id.
      await expectLater(
        db.migrate(
          rawChats: <dynamic>[
            _chat('c1', 'А', <Map<String, dynamic>>[
              <String, dynamic>{'role': 'user', 'content': 'x'},
            ]),
          ],
          sourceRaw: '[]',
          sourceKind: 'shared_preferences_json',
        ),
        throwsA(isA<HistoryMigrationException>()),
      );
      expect(await db.receipt(), isNull);
      // Целый исходник после отказов мигрирует чисто.
      final receipt = await db.migrate(
        rawChats: <dynamic>[
          _chat('c1', 'А', <Map<String, dynamic>>[
            _message('m1', 'user', 'ок'),
          ]),
        ],
        sourceRaw: '[]',
        sourceKind: 'shared_preferences_json',
      );
      expect(receipt.messageCount, 1);
      await db.close();
    });

    test('прерывание посреди миграции: откат, повтор без дублей',
        () async {
      final db = freshDb();
      final rawChats = <dynamic>[
        _chat('c1', 'А', <Map<String, dynamic>>[
          for (var i = 0; i < 20; i++) _message('m$i', 'user', 'т$i'),
        ]),
      ];
      db.debugFailAfterMessageInserts = 5;
      await expectLater(
        db.migrate(
          rawChats: rawChats,
          sourceRaw: jsonEncode(rawChats),
          sourceKind: 'shared_preferences_json',
        ),
        throwsA(isA<HistoryMigrationException>()),
      );
      // Квитанции нет — миграция не считается успешной, частичных
      // данных после отката транзакции не осталось.
      expect(await db.receipt(), isNull);
      expect(await db.loadChatMetas(), isEmpty);

      db.debugFailAfterMessageInserts = null;
      final receipt = await db.migrate(
        rawChats: rawChats,
        sourceRaw: jsonEncode(rawChats),
        sourceKind: 'shared_preferences_json',
      );
      expect(receipt.messageCount, 20);
      expect((await db.loadMessages('c1')).length, 20);
      await db.close();
    });

    test('квитанция определяет успех: повторная миграция — no-op',
        () async {
      final db = freshDb();
      final first = await db.migrate(
        rawChats: <dynamic>[
          _chat('c1', 'А', <Map<String, dynamic>>[
            _message('m1', 'user', 'один'),
          ]),
        ],
        sourceRaw: 'source-1',
        sourceKind: 'shared_preferences_json',
      );
      // Процесс «умер после коммита», следующий запуск снова зовёт
      // миграцию уже с другим исходником — решает квитанция.
      final second = await db.migrate(
        rawChats: <dynamic>[
          _chat('cX', 'Чужой', const []),
        ],
        sourceRaw: 'source-2',
        sourceKind: 'shared_preferences_json',
      );
      expect(second.sourceSha256, first.sourceSha256);
      expect(second.chatCount, 1);
      expect((await db.loadChatMetas()).single.id, 'c1');
      await db.close();
    });
  });

  group('записи после миграции', () {
    Future<HistoryDb> migratedDb() async {
      final db = freshDb();
      await db.migrate(
        rawChats: <dynamic>[
          _chat('c1', 'А', <Map<String, dynamic>>[
            _message('m1', 'user', 'раз'),
            _message('m2', 'assistant', 'два'),
            _message('m3', 'user', 'три'),
          ]),
          _chat('c2', 'Б', <Map<String, dynamic>>[
            _message('m4', 'user', 'четыре'),
          ], updatedAt: '2026-12-02T10:00:00.000'),
        ],
        sourceRaw: 'src',
        sourceKind: 'shared_preferences_json',
        currentChatId: 'c1',
      );
      return db;
    }

    test('сохранение одного сообщения не переписывает остальные',
        () async {
      final db = await migratedDb();
      final chats = await db.loadAllChats();
      // Синхронизация без изменений ничего не пишет и не ставит
      // флаг записей после миграции (откат к JSON ещё возможен).
      final wroteNothing =
          await db.syncChats(chats, currentChatId: 'c1');
      expect(wroteNothing, isFalse);
      expect(await db.hasPostMigrationWrites(), isFalse);

      final before = await db.debugMessageRows('c1');
      final chat = chats.firstWhere((c) => c.id == 'c1');
      chat.messages[1].content = 'два (исправлено)';
      final wrote = await db.syncChats(chats, currentChatId: 'c1');
      expect(wrote, isTrue);
      expect(await db.hasPostMigrationWrites(), isTrue);

      final after = await db.debugMessageRows('c1');
      expect(after.length, before.length);
      for (var i = 0; i < before.length; i++) {
        expect(after[i]['row_id'], before[i]['row_id'],
            reason: 'строка $i обновлена на месте, не пересоздана');
        if (i != 1) {
          expect(after[i]['payload_json'], before[i]['payload_json'],
              reason: 'неизменённое сообщение $i не переписано');
        }
      }
      expect(
        (await db.loadMessages('c1'))[1].content,
        'два (исправлено)',
      );
      await db.close();
    });

    test('каскадное удаление чата с сообщениями', () async {
      final db = await migratedDb();
      await db.deleteChat('c1');
      expect(await db.debugMessageRows('c1'), isEmpty);
      expect((await db.loadChatMetas()).map((c) => c.id),
          <String>['c2']);
      expect((await db.loadMessages('c2')).length, 1);
      await db.close();
    });

    test('незагруженный чат при sync не теряет сообщения', () async {
      final db = await migratedDb();
      final metas = await db.loadChatMetas();
      // Переименование незагруженного чата: метаданные обновятся,
      // сообщения останутся на месте.
      metas.firstWhere((c) => c.id == 'c1').title = 'А (новое)';
      await db.syncChats(metas, currentChatId: 'c2');
      expect((await db.loadMessages('c1')).length, 3);
      expect(
        (await db.loadChatMetas())
            .firstWhere((c) => c.id == 'c1')
            .title,
        'А (новое)',
      );
      await db.close();
    });
  });

  group('ChatStore', () {
    test('load мигрирует JSON, грузит только открытый чат, '
        'исходник не трогает', () async {
      final raw = jsonEncode(<dynamic>[
        _chat('c1', 'Первый', <Map<String, dynamic>>[
          _message('m1', 'user', 'раз'),
        ]),
        _chat('c2', 'Второй', <Map<String, dynamic>>[
          _message('m2', 'user', 'два'),
          _message('m3', 'assistant', 'ответ'),
        ], updatedAt: '2026-12-02T10:00:00.000'),
      ]);
      SharedPreferences.setMockInitialValues(<String, Object>{
        'chats': raw,
        'currentChat': 'c2',
      });
      final p = await SharedPreferences.getInstance();
      final dbPath = '${tempDir.path}/store.db';
      final store = ChatStore(historyDb: HistoryDb(path: dbPath));
      await store.load();

      expect(store.usingSqlite, isTrue);
      expect(store.historyError, isNull);
      expect(store.current?.id, 'c2');
      expect(store.current?.messages.length, 2);
      final other = store.chats.firstWhere((c) => c.id == 'c1');
      expect(other.messagesLoaded, isFalse);
      expect(other.messageCount, 1);
      // Исходный JSON не удалён и не переписан.
      expect(p.getString('chats'), raw);
      expect(p.getString(HistoryDb.migratedPrefsKey), '1');

      // Догрузка по требованию + новое сообщение + сохранение.
      await store.ensureChatLoaded(other);
      expect(other.messages.single.content, 'раз');
      store.current!.messages.add(
        ChatMessage(id: 'm9', role: 'user', content: 'новое'),
      );
      await store.save();

      // Перезапуск: новый store на той же базе, JSON уже не нужен.
      final store2 = ChatStore(historyDb: HistoryDb(path: dbPath));
      await store2.load();
      expect(store2.usingSqlite, isTrue);
      expect(store2.current?.id, 'c2');
      expect(store2.current?.messages.map((m) => m.id),
          <String>['m2', 'm3', 'm9']);
      expect(p.getString('chats'), raw,
          reason: 'устаревший JSON остаётся снимком до миграции');
    });

    test('битый JSON: миграция не стартует, восстановление '
        'мигрирует читаемые', () async {
      final raw = jsonEncode(<dynamic>[
        _chat('c1', 'Целый', <Map<String, dynamic>>[
          _message('m1', 'user', 'раз'),
        ]),
        <String, dynamic>{'title': 'Без id'},
      ]);
      SharedPreferences.setMockInitialValues(<String, Object>{
        'chats': raw,
      });
      final p = await SharedPreferences.getInstance();
      final dbPath = '${tempDir.path}/store_corrupt.db';
      final db = HistoryDb(path: dbPath);
      final store = ChatStore(historyDb: db);
      await store.load();

      expect(store.historyRecoveryNeeded, isTrue);
      expect(store.usingSqlite, isFalse);
      expect(await db.receipt(), isNull,
          reason: 'поверх битого исходника миграция не стартует');
      expect(p.getString(ChatHistoryGuard.backupKey), raw);

      store.createChat();
      await store.save();
      expect(p.getString('chats'), raw,
          reason: 'до решения пользователя запись заблокирована');

      await store.restoreSalvagedHistory();
      expect(store.historyRecoveryNeeded, isFalse);
      expect(store.usingSqlite, isTrue);
      expect(store.chats.map((c) => c.id), contains('c1'));
      expect(p.getString(ChatHistoryGuard.backupKey), raw,
          reason: 'резервная копия остаётся');
      final store2 = ChatStore(historyDb: HistoryDb(path: dbPath));
      await store2.load();
      expect(store2.chats.map((c) => c.id), contains('c1'));
    });

    test('удаление чата и смена текущего сохраняются сразу',
        () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final dbPath = '${tempDir.path}/store_delete.db';
      final store = ChatStore(historyDb: HistoryDb(path: dbPath));
      await store.load();
      expect(store.usingSqlite, isTrue);
      final chat = store.createChat();
      chat.messages.add(
        ChatMessage(id: 'm1', role: 'user', content: 'раз'),
      );
      await store.save();
      await store.delete(chat);
      final store2 = ChatStore(historyDb: HistoryDb(path: dbPath));
      await store2.load();
      expect(store2.chats, isEmpty);
      expect(store2.current, isNull);
    });
  });
}
