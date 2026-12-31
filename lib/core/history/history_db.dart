// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/models/message_part.dart';
import '../../models/chat.dart';
import '../../models/chat_message.dart';

/// SQLite-история чатов (замена одного JSON в SharedPreferences).
///
/// Схема намеренно не нормализует содержимое сообщения: части,
/// generationSnapshot, generatedFile, reasoning, tool calls и
/// неизвестные будущие поля лежат целиком в `payload_json`
/// (исходная запись как есть), а колонками вынесены только то,
/// по чему нужны выборки и порядок: чат, позиция, роль, время и
/// контрольная сумма payload. Отдельных message_jobs/message_assets
/// нет: связи задач и файлов уже живут внутри payload
/// (generationSnapshot.jobId, PendingPart, generatedFile), а
/// Canvas-документы привязаны по chatId+messageId вне истории —
/// сохранение идентификаторов эти связи не ломает.
///
/// Таблицы:
///  - chats(id, position, updated_at, message_count, kind,
///    payload_json, payload_sha256) — payload без сообщений;
///  - messages(row_id, chat_id FK CASCADE, message_id, position,
///    role, created_at, payload_json, payload_sha256);
///  - history_state(key, value) — текущий чат, флаг записей
///    после миграции и т.п.;
///  - migration_receipt(id=1, ...) — пишется ПОСЛЕДНИМ внутри
///    транзакции миграции; его наличие — единственный признак
///    успешной миграции (процесс мог умереть после коммита).
///
/// На Android sqflite использует системный SQLite: нативной
/// библиотеки в APK не добавляется. Журнал — DELETE (не WAL),
/// чтобы файл базы был один и Android Backup не унёс половину
/// состояния; synchronous=FULL.
class HistoryMigrationException implements Exception {
  HistoryMigrationException(this.message);

  final String message;

  @override
  String toString() => 'HistoryMigrationException: $message';
}

/// Квитанция успешной миграции истории в SQLite.
class MigrationReceipt {
  const MigrationReceipt({
    required this.sourceKind,
    required this.sourceSha256,
    required this.sourceBytes,
    required this.chatCount,
    required this.messageCount,
    required this.migratedAt,
  });

  /// Откуда мигрировали: 'shared_preferences_json' (обычный путь),
  /// 'salvaged'/'discarded' (решение по повреждённой истории),
  /// 'fresh' (первый запуск без истории).
  final String sourceKind;
  final String sourceSha256;
  final int sourceBytes;
  final int chatCount;
  final int messageCount;
  final String migratedAt;
}

class HistoryDb {
  HistoryDb({String? path}) : _pathOverride = path;

  /// Общий экземпляр приложения (ChatStore и Storage).
  static final HistoryDb shared = HistoryDb();

  static const String databaseFileName = 'gentech_history.db';
  static const int schemaVersion = 1;

  /// Ключ в SharedPreferences: маркер «миграция завершена».
  /// Сама квитанция в БД — источник правды; маркер нужен, чтобы
  /// при недоступной БД не откатиться молча к устаревшему JSON.
  static const String migratedPrefsKey = 'history_sqlite_migrated_v1';

  final String? _pathOverride;
  Database? _db;
  String? _resolvedPath;

  /// Тестовый крючок: бросить ошибку после N вставок сообщений
  /// внутри транзакции миграции (имитация смерти процесса/отката).
  @visibleForTesting
  int? debugFailAfterMessageInserts;

  bool get isOpen => _db != null;

  Future<String> _resolvePath() async {
    final cached = _resolvedPath;
    if (cached != null) return cached;
    final override = _pathOverride;
    final path = override ??
        '${await getDatabasesPath()}/$databaseFileName';
    _resolvedPath = path;
    return path;
  }

  /// Существует ли файл базы (без создания). Ошибки платформы
  /// (нет плагина в тестах) пробрасываются вызывающему.
  Future<bool> databaseFileExists() async {
    final path = await _resolvePath();
    return File(path).exists();
  }

  Future<Database> _open() async {
    final existing = _db;
    if (existing != null) return existing;
    final path = await _resolvePath();
    final db = await openDatabase(
      path,
      version: schemaVersion,
      onConfigure: (db) async {
        // L68: PRAGMA — только rawQuery. journal_mode = DELETE
        // возвращает строку результата, а Android SQLite
        // (execSQL за sqflite execute) отклоняет запросы со
        // строками: «Queries can be performed using
        // SQLiteDatabase query or rawQuery methods only» — база
        // на телефоне не открывалась вовсе (живой тест
        // 2026-12-31, баннеры истории и журнала). Остальные
        // PRAGMA строк не возвращают, но идут тем же путём,
        // чтобы правило было одно и проверялось тестом.
        await db.rawQuery('PRAGMA foreign_keys = ON');
        await db.rawQuery('PRAGMA journal_mode = DELETE');
        await db.rawQuery('PRAGMA synchronous = FULL');
      },
      onCreate: (db, version) => _createSchema(db),
      onOpen: (db) => _createSchema(db),
    );
    _db = db;
    return db;
  }

  Future<void> _createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chats (
        id TEXT PRIMARY KEY,
        position INTEGER NOT NULL,
        updated_at TEXT NOT NULL,
        message_count INTEGER NOT NULL DEFAULT 0,
        kind TEXT NOT NULL DEFAULT '',
        payload_json TEXT NOT NULL,
        payload_sha256 TEXT NOT NULL,
        normalized_sha256 TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS messages (
        row_id INTEGER PRIMARY KEY AUTOINCREMENT,
        chat_id TEXT NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        role TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL DEFAULT '',
        payload_json TEXT NOT NULL,
        payload_sha256 TEXT NOT NULL,
        normalized_sha256 TEXT NOT NULL DEFAULT '',
        UNIQUE(chat_id, position)
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_messages_chat '
      'ON messages(chat_id, position)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS history_state (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS migration_receipt (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        source_kind TEXT NOT NULL,
        source_sha256 TEXT NOT NULL,
        source_bytes INTEGER NOT NULL,
        chat_count INTEGER NOT NULL,
        message_count INTEGER NOT NULL,
        migrated_at TEXT NOT NULL,
        schema_version INTEGER NOT NULL
      )''');
    // Финансовый журнал и бюджеты живут в той же базе, что история:
    // одна транзакция на проверку бюджета и резерв, один файл для
    // бэкапа. Таблицы добавляются IF NOT EXISTS при открытии —
    // существующая история и её квитанция не трогаются.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS finance_entries (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        provider_id TEXT NOT NULL DEFAULT '',
        connection_id TEXT NOT NULL DEFAULT '',
        model_id TEXT NOT NULL DEFAULT '',
        chat_id TEXT NOT NULL DEFAULT '',
        message_id TEXT NOT NULL DEFAULT '',
        generation_id TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL,
        amount_nano INTEGER,
        currency TEXT NOT NULL DEFAULT 'RUB',
        raw_amount TEXT NOT NULL DEFAULT '',
        is_auxiliary INTEGER NOT NULL DEFAULT 0,
        prompt_tokens INTEGER NOT NULL DEFAULT 0,
        completion_tokens INTEGER NOT NULL DEFAULT 0,
        note TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        day_key TEXT NOT NULL,
        month_key TEXT NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_finance_entries_day '
      'ON finance_entries(day_key, status)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_finance_entries_chat '
      'ON finance_entries(chat_id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS finance_reservations (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        provider_id TEXT NOT NULL DEFAULT '',
        model_id TEXT NOT NULL DEFAULT '',
        chat_id TEXT NOT NULL DEFAULT '',
        max_nano INTEGER,
        is_auxiliary INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        day_key TEXT NOT NULL,
        month_key TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT ''
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS finance_state (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS finance_baseline (
        chat_id TEXT PRIMARY KEY,
        amount_nano INTEGER NOT NULL,
        captured_at INTEGER NOT NULL
      )''');
  }

  /// Открытая база для финансового журнала (та же, что история).
  Future<Database> database() => _open();

  Future<void> close() async {
    final db = _db;
    _db = null;
    await db?.close();
  }

  static String sha256Of(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  /// Квитанция миграции, если миграция уже завершена. Не создаёт
  /// файл базы, если его нет.
  Future<MigrationReceipt?> receipt() async {
    if (_db == null && !await databaseFileExists()) return null;
    final db = await _open();
    return _readReceipt(db);
  }

  Future<MigrationReceipt?> _readReceipt(DatabaseExecutor db) async {
    final rows = await db.query('migration_receipt', where: 'id = 1');
    if (rows.isEmpty) return null;
    final r = rows.first;
    return MigrationReceipt(
      sourceKind: r['source_kind'] as String,
      sourceSha256: r['source_sha256'] as String,
      sourceBytes: (r['source_bytes'] as num).toInt(),
      chatCount: (r['chat_count'] as num).toInt(),
      messageCount: (r['message_count'] as num).toInt(),
      migratedAt: r['migrated_at'] as String,
    );
  }

  /// Вид чата для списка истории: по модели, иначе по частям
  /// сообщений (та же логика, что у history_drawer, но результат
  /// сохраняется в колонку, чтобы drawer не грузил сообщения).
  static String kindOf(Chat chat) {
    final m = chat.modelId.toLowerCase();
    bool hasAny(List<String> keys) => keys.any(m.contains);
    if (m.isNotEmpty) {
      if (hasAny(const <String>[
        'video', 'seedance', 'veo', 'sora', 'kling', 'wan-', 'pixverse',
        'runway',
      ])) {
        return 'video';
      }
      if (hasAny(const <String>[
        'image', 'flux', 'seedream', 'imagen', 'dall', 'midjourney',
        'stable', 'sdxl', 'ideogram', 'recraft',
      ])) {
        return 'image';
      }
      if (hasAny(const <String>[
        'tts', 'speech', 'voice', 'audio', 'suno',
      ])) {
        return 'audio';
      }
    }
    for (final msg in chat.messages) {
      for (final part in msg.parts) {
        if (part is VideoPart) return 'video';
        if (part is ImagePart) return 'image';
      }
      final route = msg.generationSnapshot?.route ?? '';
      if (route == 'video') return 'video';
      if (route == 'image') return 'image';
    }
    return 'text';
  }

  /// Миграция истории в SQLite одной транзакцией.
  ///
  /// [rawChats] — разобранный исходный список чатов (карты как в
  /// исходном JSON: payload сообщений сохраняется дословно,
  /// включая неизвестные поля). [sourceRaw] — исходная строка
  /// целиком (для контрольной суммы и размера; сам исходник не
  /// изменяется и не удаляется). [currentChatId] — указатель
  /// текущего чата из SharedPreferences.
  ///
  /// Гарантии:
  ///  - структура, id и количество проверяются до записи;
  ///  - перенос — одна транзакция, вставки батчами;
  ///  - внутри той же транзакции сверяются количество сообщений
  ///    по каждому чату, порядок, id и контрольные суммы payload,
  ///    PRAGMA foreign_key_check и quick_check;
  ///  - квитанция пишется последней внутри транзакции;
  ///  - после коммита база закрывается, переоткрывается и
  ///    проверяется повторно — только потом метод возвращает
  ///    квитанцию и вызывающий разрешает записи в SQLite;
  ///  - любая ошибка (включая нехватку места — SQLITE_FULL)
  ///    откатывает транзакцию: частичных данных без квитанции
  ///    следующий запуск просто перепишет, дублей не будет.
  ///
  /// Свободное место на устройстве напрямую проверить нечем без
  /// нативного канала (StatFs); оценка потребности — размер
  /// исходника с запасом — фиксируется в квитанции, а нехватка
  /// места честно ловится откатом транзакции при исходнике целом.
  Future<MigrationReceipt> migrate({
    required List<dynamic> rawChats,
    required String sourceRaw,
    required String sourceKind,
    String? currentChatId,
  }) async {
    final existing = await receipt();
    if (existing != null) {
      // Успех определяется квитанцией: повторный вызов после
      // смерти процесса сразу после коммита — не вторая миграция.
      return existing;
    }

    // --- Проверка структуры до записи ---
    final chats = <_MigrationChat>[];
    final seenChatIds = <String>{};
    var totalMessages = 0;
    for (final rawChat in rawChats) {
      if (rawChat is! Map) {
        throw HistoryMigrationException(
          'запись чата не является объектом',
        );
      }
      final chatMap = Map<String, dynamic>.from(rawChat);
      final id = chatMap['id'];
      if (id is! String || id.isEmpty) {
        throw HistoryMigrationException('у чата нет идентификатора');
      }
      if (!seenChatIds.add(id)) {
        throw HistoryMigrationException(
          'дублирующийся идентификатор чата: $id',
        );
      }
      // Строгий разбор моделями: битая запись останавливает
      // миграцию до записи, а не после.
      final Chat chat;
      try {
        chat = Chat.fromJson(chatMap);
      } catch (e) {
        throw HistoryMigrationException(
          'чат $id не разбирается моделью: $e',
        );
      }
      final rawMessages = chatMap['messages'];
      final messageMaps = <Map<String, dynamic>>[];
      if (rawMessages != null) {
        if (rawMessages is! List) {
          throw HistoryMigrationException(
            'сообщения чата $id не являются списком',
          );
        }
        for (final rawMessage in rawMessages) {
          if (rawMessage is! Map) {
            throw HistoryMigrationException(
              'сообщение чата $id не является объектом',
            );
          }
          final messageMap = Map<String, dynamic>.from(rawMessage);
          if (messageMap['id'] is! String ||
              messageMap['role'] is! String) {
            throw HistoryMigrationException(
              'у сообщения чата $id нет id/role',
            );
          }
          messageMaps.add(messageMap);
        }
      }
      if (messageMaps.length != chat.messages.length) {
        throw HistoryMigrationException(
          'количество сообщений чата $id не сходится при разборе',
        );
      }
      totalMessages += messageMaps.length;
      chats.add(_MigrationChat(
        chat: chat,
        metaPayload: jsonEncode(<String, dynamic>{
          for (final e in chatMap.entries)
            if (e.key != 'messages') e.key: e.value,
        }),
        messagePayloads: <String>[
          for (final m in messageMaps) jsonEncode(m),
        ],
        messageIds: <String>[
          for (final m in messageMaps) m['id'] as String,
        ],
      ));
    }

    // Порядок списка — как показывала старая загрузка: по
    // updatedAt убыванию, при равенстве — исходный порядок.
    final order = List<int>.generate(chats.length, (i) => i)
      ..sort((a, b) {
        final byUpdated =
            chats[b].chat.updatedAt.compareTo(chats[a].chat.updatedAt);
        return byUpdated != 0 ? byUpdated : a.compareTo(b);
      });
    final orderedChats = <_MigrationChat>[
      for (final i in order) chats[i],
    ];

    final sourceBytes = utf8.encode(sourceRaw).length;
    final receiptData = MigrationReceipt(
      sourceKind: sourceKind,
      sourceSha256: sha256Of(sourceRaw),
      sourceBytes: sourceBytes,
      chatCount: orderedChats.length,
      messageCount: totalMessages,
      migratedAt: DateTime.now().toIso8601String(),
    );

    final db = await _open();
    await db.transaction((txn) async {
      // Остатки прерванной попытки без квитанции убираются внутри
      // той же транзакции: повтор безопасен и без дублей.
      await txn.delete('messages');
      await txn.delete('chats');
      await txn.delete('history_state');
      await txn.delete('migration_receipt');

      var insertedMessages = 0;
      var batch = txn.batch();
      var batchSize = 0;
      Future<void> flushBatch() async {
        if (batchSize == 0) return;
        await batch.commit(noResult: true);
        batch = txn.batch();
        batchSize = 0;
      }

      for (var position = 0;
          position < orderedChats.length;
          position++) {
        final entry = orderedChats[position];
        final chat = entry.chat;
        batch.insert('chats', <String, Object?>{
          'id': chat.id,
          'position': position,
          'updated_at': chat.updatedAt.toIso8601String(),
          'message_count': entry.messagePayloads.length,
          'kind': kindOf(chat),
          'payload_json': entry.metaPayload,
          'payload_sha256': sha256Of(entry.metaPayload),
          // Нормализованная сумма: payload миграции дословный,
          // а sync сравнивает с toJson() модели — без отдельной
          // суммы первый же save переписал бы всё как «изменённое».
          'normalized_sha256':
              sha256Of(jsonEncode(chat.metaToJson())),
        });
        batchSize++;
        for (var i = 0; i < entry.messagePayloads.length; i++) {
          final payload = entry.messagePayloads[i];
          final message = chat.messages[i];
          batch.insert('messages', <String, Object?>{
            'chat_id': chat.id,
            'message_id': entry.messageIds[i],
            'position': i,
            'role': message.role,
            'created_at': message.createdAt.toIso8601String(),
            'payload_json': payload,
            'payload_sha256': sha256Of(payload),
            'normalized_sha256':
                sha256Of(jsonEncode(message.toJson())),
          });
          batchSize++;
          insertedMessages++;
          final failAfter = debugFailAfterMessageInserts;
          if (failAfter != null && insertedMessages >= failAfter) {
            throw HistoryMigrationException(
              'имитация прерывания миграции после '
              '$insertedMessages вставок',
            );
          }
          if (batchSize >= 500) await flushBatch();
        }
      }
      await flushBatch();

      // --- Сверка внутри транзакции, до квитанции ---
      await _verifyMigrated(txn, orderedChats, totalMessages);

      await txn.insert('history_state', <String, Object?>{
        'key': 'current_chat_id',
        'value': currentChatId ?? '',
      });
      await txn.insert('history_state', <String, Object?>{
        'key': 'has_post_migration_writes',
        'value': '0',
      });

      // Квитанция — последняя запись транзакции.
      await txn.insert('migration_receipt', <String, Object?>{
        'id': 1,
        'source_kind': receiptData.sourceKind,
        'source_sha256': receiptData.sourceSha256,
        'source_bytes': receiptData.sourceBytes,
        'chat_count': receiptData.chatCount,
        'message_count': receiptData.messageCount,
        'migrated_at': receiptData.migratedAt,
        'schema_version': schemaVersion,
      });
    });

    // После коммита: закрыть, переоткрыть, проверить. Только
    // после этого вызывающий разрешает новые записи в SQLite.
    await close();
    final reopened = await _open();
    final stored = await _readReceipt(reopened);
    if (stored == null ||
        stored.chatCount != receiptData.chatCount ||
        stored.messageCount != receiptData.messageCount ||
        stored.sourceSha256 != receiptData.sourceSha256) {
      throw HistoryMigrationException(
        'квитанция миграции не подтвердилась после переоткрытия базы',
      );
    }
    await _pragmaCheck(reopened, 'quick_check');
    await _pragmaCheck(reopened, 'foreign_key_check');
    final counts = await _counts(reopened);
    if (counts.chats != receiptData.chatCount ||
        counts.messages != receiptData.messageCount) {
      throw HistoryMigrationException(
        'количество чатов/сообщений после переоткрытия не сходится '
        'с квитанцией',
      );
    }
    return stored;
  }

  Future<void> _verifyMigrated(
    DatabaseExecutor db,
    List<_MigrationChat> expected,
    int expectedMessages,
  ) async {
    final counts = await _counts(db);
    if (counts.chats != expected.length ||
        counts.messages != expectedMessages) {
      throw HistoryMigrationException(
        'сверка миграции: чатов ${counts.chats}/${expected.length}, '
        'сообщений ${counts.messages}/$expectedMessages',
      );
    }
    for (final entry in expected) {
      final rows = await db.query(
        'messages',
        columns: <String>['message_id', 'position', 'payload_sha256'],
        where: 'chat_id = ?',
        whereArgs: <Object?>[entry.chat.id],
        orderBy: 'position ASC',
      );
      if (rows.length != entry.messagePayloads.length) {
        throw HistoryMigrationException(
          'сверка миграции: в чате ${entry.chat.id} сообщений '
          '${rows.length}/${entry.messagePayloads.length}',
        );
      }
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        if (row['position'] != i ||
            row['message_id'] != entry.messageIds[i] ||
            row['payload_sha256'] !=
                sha256Of(entry.messagePayloads[i])) {
          throw HistoryMigrationException(
            'сверка миграции: порядок/id/сумма сообщения $i '
            'чата ${entry.chat.id} не совпали',
          );
        }
      }
    }
    await _pragmaCheck(db, 'foreign_key_check');
    await _pragmaCheck(db, 'quick_check');
  }

  Future<({int chats, int messages})> _counts(
    DatabaseExecutor db,
  ) async {
    final chatRows =
        await db.rawQuery('SELECT COUNT(*) AS c FROM chats');
    final messageRows =
        await db.rawQuery('SELECT COUNT(*) AS c FROM messages');
    return (
      chats: (chatRows.first['c'] as num).toInt(),
      messages: (messageRows.first['c'] as num).toInt(),
    );
  }

  Future<void> _pragmaCheck(DatabaseExecutor db, String pragma) async {
    final rows = await db.rawQuery('PRAGMA $pragma');
    if (pragma == 'foreign_key_check') {
      if (rows.isNotEmpty) {
        throw HistoryMigrationException(
          'PRAGMA foreign_key_check нашла нарушения: $rows',
        );
      }
      return;
    }
    final values = <String>[
      for (final row in rows)
        for (final value in row.values) '$value',
    ];
    if (values.length != 1 || values.single != 'ok') {
      throw HistoryMigrationException(
        'PRAGMA $pragma: ${values.join('; ')}',
      );
    }
  }

  /// Были ли записи в SQLite после миграции. До первой записи
  /// возможен откат к проверенному исходному JSON; после неё
  /// JSON считается устаревшим.
  Future<bool> hasPostMigrationWrites() async {
    final db = await _open();
    final rows = await db.query(
      'history_state',
      where: 'key = ?',
      whereArgs: <Object?>['has_post_migration_writes'],
    );
    return rows.isNotEmpty && rows.first['value'] == '1';
  }

  Future<String?> currentChatId() async {
    final db = await _open();
    final rows = await db.query(
      'history_state',
      where: 'key = ?',
      whereArgs: <Object?>['current_chat_id'],
    );
    if (rows.isEmpty) return null;
    final value = rows.first['value'] as String;
    return value.isEmpty ? null : value;
  }

  /// Метаданные всех чатов без сообщений (старт приложения не
  /// загружает всю историю в память).
  Future<List<Chat>> loadChatMetas() async {
    final db = await _open();
    final rows = await db.query('chats', orderBy: 'position ASC');
    return <Chat>[for (final row in rows) _chatFromRow(row)];
  }

  Chat _chatFromRow(Map<String, Object?> row) {
    final payload =
        jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
    final chat = Chat.fromJson(payload);
    chat.messagesLoaded = false;
    chat.storedMessageCount =
        (row['message_count'] as num?)?.toInt() ?? 0;
    chat.storedKind = (row['kind'] as String?) ?? '';
    return chat;
  }

  /// Сообщения одного чата в исходном порядке.
  Future<List<ChatMessage>> loadMessages(String chatId) async {
    final db = await _open();
    final rows = await db.query(
      'messages',
      columns: <String>['payload_json'],
      where: 'chat_id = ?',
      whereArgs: <Object?>[chatId],
      orderBy: 'position ASC',
    );
    return <ChatMessage>[
      for (final row in rows)
        ChatMessage.fromJson(
          jsonDecode(row['payload_json'] as String)
              as Map<String, dynamic>,
        ),
    ];
  }

  /// Последние [limit] сообщений чата (для экрана; контекст
  /// модели строится по полному чату через [loadMessages]).
  Future<List<ChatMessage>> loadRecentMessages(
    String chatId, {
    int limit = 100,
  }) async {
    final db = await _open();
    final rows = await db.query(
      'messages',
      columns: <String>['payload_json'],
      where: 'chat_id = ?',
      whereArgs: <Object?>[chatId],
      orderBy: 'position DESC',
      limit: limit,
    );
    return <ChatMessage>[
      for (final row in rows.reversed)
        ChatMessage.fromJson(
          jsonDecode(row['payload_json'] as String)
              as Map<String, dynamic>,
        ),
    ];
  }

  /// Вся история целиком (второй путь чтения Storage.getChats и
  /// операции, которым честно нужны все сообщения).
  Future<List<Chat>> loadAllChats() async {
    final chats = await loadChatMetas();
    for (final chat in chats) {
      final messages = await loadMessages(chat.id);
      chat.messages
        ..clear()
        ..addAll(messages);
      chat.messagesLoaded = true;
      chat.storedMessageCount = messages.length;
    }
    return chats;
  }

  /// Чаты, в payload сообщений которых встречается любой из
  /// маркеров (jobId зависшей задачи, '"streaming"' и т.п.):
  /// восстановление при старте подгружает только их, а не всю
  /// историю. Маркеры экранируются для LIKE; ложное срабатывание
  /// безвредно (просто подгрузится лишний чат).
  Future<Set<String>> chatIdsWithPayloadMarkers(
    List<String> markers,
  ) async {
    final clean = markers.where((m) => m.trim().isNotEmpty).toList();
    if (clean.isEmpty) return <String>{};
    final db = await _open();
    final where = List<String>.filled(
      clean.length,
      "payload_json LIKE ? ESCAPE '\\'",
    ).join(' OR ');
    final rows = await db.rawQuery(
      'SELECT DISTINCT chat_id FROM messages WHERE $where',
      <Object?>[
        for (final marker in clean)
          '%${marker.replaceAll('\\', '\\\\').replaceAll('%', '\\%').replaceAll('_', '\\_')}%',
      ],
    );
    return <String>{for (final row in rows) row['chat_id'] as String};
  }

  /// Синхронизация состояния ChatStore в SQLite одной транзакцией
  /// с диффом по контрольным суммам: переписываются только
  /// изменённые метаданные и сообщения, а не вся история.
  /// Сообщения незагруженных чатов ([Chat.messagesLoaded] ==
  /// false) не трогаются. Возвращает true, если что-то записано.
  Future<bool> syncChats(
    List<Chat> chats, {
    required String? currentChatId,
  }) async {
    final db = await _open();
    var wrote = false;
    await db.transaction((txn) async {
      final existingChats = await txn.query(
        'chats',
        columns: <String>[
          'id',
          'position',
          'message_count',
          'kind',
          'normalized_sha256',
        ],
      );
      final existingById = <String, Map<String, Object?>>{
        for (final row in existingChats) row['id'] as String: row,
      };
      final wantedIds = <String>{for (final chat in chats) chat.id};

      // Удалённые чаты: сообщения уходят каскадом по FK.
      for (final id in existingById.keys) {
        if (!wantedIds.contains(id)) {
          await txn.delete(
            'chats',
            where: 'id = ?',
            whereArgs: <Object?>[id],
          );
          wrote = true;
        }
      }

      for (var position = 0; position < chats.length; position++) {
        final chat = chats[position];
        final metaPayload = jsonEncode(chat.metaToJson());
        final metaSha = sha256Of(metaPayload);
        final existing = existingById[chat.id];
        final messageCount = chat.messagesLoaded
            ? chat.messages.length
            : (existing?['message_count'] as num?)?.toInt() ??
                chat.storedMessageCount;
        final kind = chat.messagesLoaded
            ? kindOf(chat)
            : (existing?['kind'] as String?) ?? chat.storedKind;
        final metaChanged = existing == null ||
            existing['normalized_sha256'] != metaSha ||
            existing['position'] != position ||
            existing['message_count'] != messageCount ||
            existing['kind'] != kind;
        if (metaChanged) {
          // НЕ INSERT OR REPLACE: REPLACE удаляет строку чата и
          // каскад по FK снёс бы все его сообщения.
          final values = <String, Object?>{
            'id': chat.id,
            'position': position,
            'updated_at': chat.updatedAt.toIso8601String(),
            'message_count': messageCount,
            'kind': kind,
            'payload_json': metaPayload,
            'payload_sha256': metaSha,
            'normalized_sha256': metaSha,
          };
          if (existing == null) {
            await txn.insert('chats', values);
          } else {
            await txn.update(
              'chats',
              values,
              where: 'id = ?',
              whereArgs: <Object?>[chat.id],
            );
          }
          wrote = true;
        }
        if (chat.messagesLoaded) {
          chat.storedMessageCount = chat.messages.length;
          chat.storedKind = kind;
          if (await _syncMessages(txn, chat)) wrote = true;
        }
      }

      final stateRows = await txn.query(
        'history_state',
        where: 'key = ?',
        whereArgs: <Object?>['current_chat_id'],
      );
      final storedCurrent = stateRows.isEmpty
          ? null
          : stateRows.first['value'] as String;
      if (storedCurrent != (currentChatId ?? '')) {
        await txn.insert(
          'history_state',
          <String, Object?>{
            'key': 'current_chat_id',
            'value': currentChatId ?? '',
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        wrote = true;
      }
      if (wrote) {
        await txn.insert(
          'history_state',
          <String, Object?>{
            'key': 'has_post_migration_writes',
            'value': '1',
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
    return wrote;
  }

  /// Дифф сообщений одного загруженного чата по позициям и
  /// суммам: изменённое сообщение обновляется на месте (row_id
  /// сохраняется), остальные строки не переписываются.
  Future<bool> _syncMessages(Transaction txn, Chat chat) async {
    final rows = await txn.query(
      'messages',
      columns: <String>['position', 'message_id', 'normalized_sha256'],
      where: 'chat_id = ?',
      whereArgs: <Object?>[chat.id],
      orderBy: 'position ASC',
    );
    final existingByPosition = <int, Map<String, Object?>>{
      for (final row in rows) (row['position'] as num).toInt(): row,
    };
    var wrote = false;
    for (var i = 0; i < chat.messages.length; i++) {
      final message = chat.messages[i];
      final payload = jsonEncode(message.toJson());
      final sha = sha256Of(payload);
      final existing = existingByPosition[i];
      if (existing != null &&
          existing['normalized_sha256'] == sha &&
          existing['message_id'] == message.id) {
        continue;
      }
      final values = <String, Object?>{
        'chat_id': chat.id,
        'message_id': message.id,
        'position': i,
        'role': message.role,
        'created_at': message.createdAt.toIso8601String(),
        'payload_json': payload,
        'payload_sha256': sha,
        'normalized_sha256': sha,
      };
      if (existing == null) {
        await txn.insert('messages', values);
      } else {
        await txn.update(
          'messages',
          values,
          where: 'chat_id = ? AND position = ?',
          whereArgs: <Object?>[chat.id, i],
        );
      }
      wrote = true;
    }
    if (rows.length > chat.messages.length) {
      await txn.delete(
        'messages',
        where: 'chat_id = ? AND position >= ?',
        whereArgs: <Object?>[chat.id, chat.messages.length],
      );
      wrote = true;
    }
    return wrote;
  }

  /// Удаление чата с каскадом сообщений (явный путь; обычное
  /// удаление в приложении идёт через [syncChats]).
  Future<void> deleteChat(String chatId) async {
    final db = await _open();
    await db.delete(
      'chats',
      where: 'id = ?',
      whereArgs: <Object?>[chatId],
    );
  }

  /// Сырые строки сообщений чата для тестов и диагностики.
  @visibleForTesting
  Future<List<Map<String, Object?>>> debugMessageRows(
    String chatId,
  ) async {
    final db = await _open();
    return db.query(
      'messages',
      where: 'chat_id = ?',
      whereArgs: <Object?>[chatId],
      orderBy: 'position ASC',
    );
  }

  /// Произвольный SQL для тестов (подготовка прерванной миграции).
  @visibleForTesting
  Future<void> debugExecute(String sql) async {
    final db = await _open();
    await db.execute(sql);
  }
}

class _MigrationChat {
  const _MigrationChat({
    required this.chat,
    required this.metaPayload,
    required this.messagePayloads,
    required this.messageIds,
  });

  final Chat chat;
  final String metaPayload;
  final List<String> messagePayloads;
  final List<String> messageIds;
}
