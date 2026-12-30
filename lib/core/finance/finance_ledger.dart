// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../history/history_db.dart';
import 'money.dart';

/// Финансовый журнал и бюджеты GenTech.
///
/// Каждая независимо платная операция — отдельная запись в той же
/// SQLite-базе, что и история чатов (таблицы finance_* создаются в
/// HistoryDb._createSchema): основной ответ по раундам, роутер
/// научных баз, модель-инструмент и поиск (раунды usage), правка
/// документа, озвучка/распознавание, картинка/видео, повтор.
///
/// Деньги — целые нано-рубли ([Money]), double в накоплениях нет;
/// исходная десятичная строка провайдера хранится в raw_amount.
///
/// Идемпотентность держится на id записи: повтор того же события
/// (опрос задачи, поздняя цена аудио, MediaLocalReady, восстановление
/// после перезапуска) обновляет ту же строку, а не создаёт вторую.
/// Поздняя цена переводит запись unknown/pending/preliminary в
/// confirmed; уже подтверждённая сумма неизвестной не затирается.
///
/// Бюджеты: перед отправкой проверка и резерв — ОДНА транзакция:
/// подтверждённые/частичные суммы периода + открытые резервы +
/// максимум нового действия против лимита. Параллельные чаты идут
/// через одну базу и её транзакции, вдвоём лимит не пробьют.
/// Отключение/отмена после отправки резерв НЕ освобождает:
/// провайдер мог списать — резерв становится «уточняется» и виден
/// на экране расходов, закрыть его можно только вручную.
///
/// Честная граница: журнал видит траты только этого приложения.
/// Тот же ключ в другом месте журналу не виден.
abstract final class FinanceKind {
  static const String answer = 'answer';
  static const String router = 'router';
  static const String search = 'search';
  static const String toolModel = 'tool_model';
  static const String canvasEdit = 'canvas_edit';
  static const String tts = 'tts';
  static const String stt = 'stt';
  static const String image = 'image';
  static const String video = 'video';
  static const String audio = 'audio';
  static const String other = 'other';

  static String label(String kind) => switch (kind) {
        answer => 'Ответ модели',
        router => 'Роутер научных баз',
        search => 'Поиск',
        toolModel => 'Модель-инструмент',
        canvasEdit => 'Правка документа',
        tts => 'Озвучка',
        stt => 'Распознавание речи',
        image => 'Картинка',
        video => 'Видео',
        audio => 'Аудио',
        _ => 'Операция',
      };
}

abstract final class FinanceStatus {
  /// Оценка каталога, не списание. В фактические итоги не входит.
  static const String preliminary = 'preliminary';

  /// Сумма подтверждена провайдером (включая подтверждённый ноль).
  static const String confirmed = 'confirmed';

  /// Известна только часть суммы («от X ₽» под ответом).
  static const String partial = 'partial';

  /// Цена ещё уточняется (поздняя цена по generation id и т.п.).
  static const String pending = 'pending';

  /// Провайдер сумму не сообщил: «Стоимость неизвестна», не ноль.
  static const String unknown = 'unknown';

  static String label(String status) => switch (status) {
        preliminary => 'предварительная (оценка)',
        confirmed => 'подтверждена',
        partial => 'частичная',
        pending => 'уточняется',
        unknown => 'стоимость неизвестна',
        _ => status,
      };
}

/// Одна платная операция журнала.
class FinanceEntry {
  const FinanceEntry({
    required this.id,
    required this.kind,
    this.providerId = '',
    this.connectionId = '',
    this.modelId = '',
    this.chatId = '',
    this.messageId = '',
    this.generationId = '',
    required this.status,
    this.amountNano,
    this.currency = 'RUB',
    this.rawAmount = '',
    this.isAuxiliary = false,
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.note = '',
    required this.createdAt,
  });

  /// Ключ идемпотентности: одно событие — один id навсегда.
  final String id;
  final String kind;
  final String providerId;
  final String connectionId;
  final String modelId;
  final String chatId;
  final String messageId;
  final String generationId;
  final String status;

  /// Сумма в нано-единицах [currency]; null — сумма неизвестна
  /// (не ноль). Бюджеты и итоги считаются только по RUB: чужая
  /// валюта не переводится наугад.
  final int? amountNano;
  final String currency;

  /// Исходная десятичная строка провайдера как пришла.
  final String rawAmount;

  /// Вспомогательная модель (роутер и т.п.) — отдельный лимит.
  final bool isAuxiliary;
  final int promptTokens;
  final int completionTokens;
  final String note;
  final DateTime createdAt;

  bool get isRub => currency.trim().toUpperCase() == 'RUB';

  /// Входит в фактические итоги (подтверждённая или известная часть).
  bool get countsAsSpent =>
      isRub &&
      amountNano != null &&
      (status == FinanceStatus.confirmed ||
          status == FinanceStatus.partial);
}

/// Открытый резерв бюджета под действие, уже отправленное или
/// отправляемое провайдеру.
class FinanceReservation {
  const FinanceReservation({
    required this.id,
    required this.kind,
    this.providerId = '',
    this.modelId = '',
    this.chatId = '',
    this.maxNano,
    this.isAuxiliary = false,
    required this.status,
    required this.createdAt,
    this.note = '',
  });

  final String id;
  final String kind;
  final String providerId;
  final String modelId;
  final String chatId;

  /// Разумный максимум действия в нано-рублях; null — ограничить
  /// нельзя (каталог не дал цен/лимитов).
  final int? maxNano;
  final bool isAuxiliary;

  /// open — действие идёт; unknown — отправлено, исход/цена не
  /// известны (отключение, отмена, частичная цена): резерв держится.
  final String status;
  final DateTime createdAt;
  final String note;
}

/// Настройки бюджетов GenTech (не баланс провайдера и не лимит ключа).
class BudgetSettings {
  const BudgetSettings({
    this.actionLimitNano,
    this.dayLimitNano,
    this.monthLimitNano,
    this.auxDayLimitNano,
    this.strict = false,
  });

  /// Лимит на одно действие; null — без лимита.
  final int? actionLimitNano;
  final int? dayLimitNano;
  final int? monthLimitNano;

  /// Отдельный дневной лимит вспомогательных моделей (роутер).
  final int? auxDayLimitNano;

  /// true — строгий режим: действие блокируется, если максимум
  /// нельзя разумно ограничить или лимит будет превышен.
  /// false — предупреждение: действие проходит, пользователь видит
  /// предупреждение, резерв всё равно ставится.
  final bool strict;

  bool get hasAnyLimit =>
      actionLimitNano != null ||
      dayLimitNano != null ||
      monthLimitNano != null ||
      auxDayLimitNano != null;

  BudgetSettings copyWith({
    int? actionLimitNano,
    bool clearAction = false,
    int? dayLimitNano,
    bool clearDay = false,
    int? monthLimitNano,
    bool clearMonth = false,
    int? auxDayLimitNano,
    bool clearAux = false,
    bool? strict,
  }) {
    return BudgetSettings(
      actionLimitNano:
          clearAction ? null : (actionLimitNano ?? this.actionLimitNano),
      dayLimitNano: clearDay ? null : (dayLimitNano ?? this.dayLimitNano),
      monthLimitNano:
          clearMonth ? null : (monthLimitNano ?? this.monthLimitNano),
      auxDayLimitNano:
          clearAux ? null : (auxDayLimitNano ?? this.auxDayLimitNano),
      strict: strict ?? this.strict,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'actionLimitNano': actionLimitNano,
        'dayLimitNano': dayLimitNano,
        'monthLimitNano': monthLimitNano,
        'auxDayLimitNano': auxDayLimitNano,
        'strict': strict,
      };

  factory BudgetSettings.fromJson(Map<String, dynamic> j) => BudgetSettings(
        actionLimitNano: (j['actionLimitNano'] as num?)?.toInt(),
        dayLimitNano: (j['dayLimitNano'] as num?)?.toInt(),
        monthLimitNano: (j['monthLimitNano'] as num?)?.toInt(),
        auxDayLimitNano: (j['auxDayLimitNano'] as num?)?.toInt(),
        strict: j['strict'] == true,
      );
}

/// Результат проверки бюджета и резерва перед отправкой.
class BudgetGateResult {
  const BudgetGateResult({
    required this.allowed,
    this.reservationId = '',
    this.warning = '',
    this.blockedReason = '',
  });

  final bool allowed;
  final String reservationId;

  /// Режим предупреждения: действие разрешено, но лимит под угрозой.
  final String warning;

  /// Строгий режим: почему действие заблокировано (для пользователя).
  final String blockedReason;
}

/// Сводка экрана расходов.
class FinanceSummary {
  const FinanceSummary({
    required this.todayNano,
    required this.monthNano,
    required this.todayReservedNano,
    required this.monthReservedNano,
    required this.hasUnboundedReserve,
    required this.unknownCount,
    required this.preliminaryNano,
    required this.byProviderMonth,
    required this.byModelMonth,
    required this.entries,
    required this.openReservations,
    required this.baselineTotalNano,
    required this.ledgerStartedAt,
    required this.budgets,
  });

  final int todayNano;
  final int monthNano;
  final int todayReservedNano;
  final int monthReservedNano;

  /// Есть открытый резерв без разумного максимума.
  final bool hasUnboundedReserve;

  /// Операций с неизвестной/уточняющейся ценой за месяц.
  final int unknownCount;

  /// Сумма предварительных оценок за месяц (не фактические траты).
  final int preliminaryNano;

  /// Месяц по провайдерам: providerId → нано-рубли.
  final Map<String, int> byProviderMonth;

  /// Месяц по моделям: 'providerId|modelId' → нано-рубли.
  final Map<String, int> byModelMonth;

  final List<FinanceEntry> entries;
  final List<FinanceReservation> openReservations;

  /// Исторический итог чатов до журнала (сумма baseline).
  final int baselineTotalNano;

  /// Дата перехода на журнал; null — журнал ещё не инициализировался.
  final DateTime? ledgerStartedAt;
  final BudgetSettings budgets;
}

class FinanceLedger {
  FinanceLedger({HistoryDb? historyDb, Future<Database> Function()? openDb})
      : _historyDb = historyDb ?? HistoryDb.shared,
        _openDbOverride = openDb;

  /// Общий экземпляр приложения.
  static final FinanceLedger shared = FinanceLedger();

  final HistoryDb _historyDb;
  final Future<Database> Function()? _openDbOverride;

  Future<Database> _db() => _openDbOverride?.call() ?? _historyDb.database();

  static String dayKey(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-'
      '${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';

  static String monthKey(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-'
      '${t.month.toString().padLeft(2, '0')}';

  /// Первый запуск журнала: фиксируем дату перехода и исторический
  /// итог каждого чата (Chat.totalCost из payload) отдельной
  /// пометкой. По дням задним числом история не раскладывается и
  /// в дневные/месячные итоги журнала не входит. Повторный вызов —
  /// no-op: baseline не переснимается и не задваивается.
  Future<void> ensureInitialized({DateTime? now}) async {
    final db = await _db();
    await db.transaction((txn) async {
      await _ensureInitializedIn(txn, now ?? DateTime.now());
    });
  }

  Future<void> _ensureInitializedIn(DatabaseExecutor txn, DateTime now) async {
    final rows = await txn.query(
      'finance_state',
      where: 'key = ?',
      whereArgs: <Object?>['ledger_started_at'],
    );
    if (rows.isNotEmpty) return;
    try {
      final chats = await txn.query('chats', columns: <String>[
        'id',
        'payload_json',
      ]);
      for (final row in chats) {
        final chatId = row['id'] as String? ?? '';
        if (chatId.isEmpty) continue;
        var nano = 0;
        try {
          final payload = jsonDecode(row['payload_json'] as String? ?? '{}');
          if (payload is Map) {
            nano = Money.nanoFromNum(
                  (payload['totalCost'] as num?) ?? 0,
                ) ??
                0;
          }
        } catch (_) {
          nano = 0;
        }
        await txn.insert(
          'finance_baseline',
          <String, Object?>{
            'chat_id': chatId,
            'amount_nano': nano,
            'captured_at': now.millisecondsSinceEpoch,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    } catch (_) {
      // Таблицы chats может не быть в изолированной тестовой базе:
      // журнал стартует с пустой историей, а не падает.
    }
    await txn.insert(
      'finance_state',
      <String, Object?>{
        'key': 'ledger_started_at',
        'value': now.toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<DateTime?> ledgerStartedAt() async {
    final db = await _db();
    final rows = await db.query(
      'finance_state',
      where: 'key = ?',
      whereArgs: <Object?>['ledger_started_at'],
    );
    if (rows.isEmpty) return null;
    return DateTime.tryParse(rows.first['value'] as String? ?? '');
  }

  Future<BudgetSettings> budgets() async {
    final db = await _db();
    final rows = await db.query(
      'finance_state',
      where: 'key = ?',
      whereArgs: <Object?>['budgets'],
    );
    if (rows.isEmpty) return const BudgetSettings();
    try {
      final decoded = jsonDecode(rows.first['value'] as String? ?? '{}');
      if (decoded is Map) {
        return BudgetSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return const BudgetSettings();
  }

  Future<void> saveBudgets(BudgetSettings settings) async {
    final db = await _db();
    await db.insert(
      'finance_state',
      <String, Object?>{
        'key': 'budgets',
        'value': jsonEncode(settings.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Проверка бюджета и резерв одной транзакцией.
  ///
  /// [maxNano] — разумный максимум действия из каталога/оценки;
  /// null — ограничить нельзя. В строгом режиме при заданном
  /// применимом лимите такое действие блокируется, в режиме
  /// предупреждения проходит с предупреждением.
  ///
  /// Повторный вызов с тем же [reservationId] (повтор отправки того
  /// же действия) возвращает существующий резерв, второй не ставит.
  Future<BudgetGateResult> reserve({
    required String reservationId,
    required String kind,
    String providerId = '',
    String modelId = '',
    String chatId = '',
    int? maxNano,
    bool isAuxiliary = false,
    String note = '',
    DateTime? now,
  }) async {
    final at = now ?? DateTime.now();
    final db = await _db();
    return db.transaction((txn) async {
      await _ensureInitializedIn(txn, at);
      final existing = await txn.query(
        'finance_reservations',
        where: 'id = ?',
        whereArgs: <Object?>[reservationId],
      );
      if (existing.isNotEmpty) {
        final status = existing.first['status'] as String? ?? '';
        if (status == 'open' || status == 'unknown') {
          return BudgetGateResult(
            allowed: true,
            reservationId: reservationId,
          );
        }
      }
      final settings = await _budgetsIn(txn);
      final problems = <String>[];

      Future<int> spent(String column, String key, {bool auxOnly = false}) async {
        final rows = await txn.rawQuery(
          'SELECT COALESCE(SUM(amount_nano), 0) AS s FROM finance_entries '
          'WHERE $column = ? AND currency = ? AND amount_nano IS NOT NULL '
          "AND status IN ('confirmed', 'partial')"
          '${auxOnly ? ' AND is_auxiliary = 1' : ''}',
          <Object?>[key, 'RUB'],
        );
        return (rows.first['s'] as num?)?.toInt() ?? 0;
      }

      Future<({int sum, bool unbounded})> reserved(
        String column,
        String key, {
        bool auxOnly = false,
      }) async {
        final rows = await txn.rawQuery(
          'SELECT COALESCE(SUM(max_nano), 0) AS s, '
          'SUM(CASE WHEN max_nano IS NULL THEN 1 ELSE 0 END) AS u '
          'FROM finance_reservations '
          "WHERE $column = ? AND status IN ('open', 'unknown')"
          '${auxOnly ? ' AND is_auxiliary = 1' : ''}',
          <Object?>[key],
        );
        return (
          sum: (rows.first['s'] as num?)?.toInt() ?? 0,
          unbounded: ((rows.first['u'] as num?)?.toInt() ?? 0) > 0,
        );
      }

      void checkPeriod({
        required String label,
        required int? limit,
        required int spentNano,
        required ({int sum, bool unbounded}) reservedNano,
      }) {
        if (limit == null) return;
        if (maxNano == null) {
          problems.add(
            '$label: максимум действия нельзя разумно ограничить '
            '(каталог не дал цен или лимитов)',
          );
          return;
        }
        if (reservedNano.unbounded) {
          problems.add(
            '$label: уже есть открытый резерв без максимума, '
            'итог периода не гарантируется',
          );
          return;
        }
        final total = spentNano + reservedNano.sum + maxNano;
        if (total > limit) {
          problems.add(
            '$label: потрачено ${Money.rubText(spentNano)}, '
            'в резерве ${Money.rubText(reservedNano.sum)}, '
            'новое действие до ${Money.rubText(maxNano)} — '
            'больше лимита ${Money.rubText(limit)}',
          );
        }
      }

      if (settings.actionLimitNano != null) {
        if (maxNano == null) {
          problems.add(
            'Лимит на действие: максимум нельзя разумно ограничить '
            '(каталог не дал цен или лимитов)',
          );
        } else if (maxNano > settings.actionLimitNano!) {
          problems.add(
            'Лимит на действие ${Money.rubText(settings.actionLimitNano!)}: '
            'действие может стоить до ${Money.rubText(maxNano)}',
          );
        }
      }
      checkPeriod(
        label: 'Дневной бюджет',
        limit: settings.dayLimitNano,
        spentNano: await spent('day_key', dayKey(at)),
        reservedNano: await reserved('day_key', dayKey(at)),
      );
      checkPeriod(
        label: 'Месячный бюджет',
        limit: settings.monthLimitNano,
        spentNano: await spent('month_key', monthKey(at)),
        reservedNano: await reserved('month_key', monthKey(at)),
      );
      if (isAuxiliary) {
        checkPeriod(
          label: 'Дневной лимит вспомогательных моделей',
          limit: settings.auxDayLimitNano,
          spentNano: await spent('day_key', dayKey(at), auxOnly: true),
          reservedNano: await reserved('day_key', dayKey(at), auxOnly: true),
        );
      }

      if (problems.isNotEmpty && settings.strict) {
        return BudgetGateResult(
          allowed: false,
          blockedReason: problems.join('. '),
        );
      }
      await txn.insert(
        'finance_reservations',
        <String, Object?>{
          'id': reservationId,
          'kind': kind,
          'provider_id': providerId,
          'model_id': modelId,
          'chat_id': chatId,
          'max_nano': maxNano,
          'is_auxiliary': isAuxiliary ? 1 : 0,
          'status': 'open',
          'created_at': at.millisecondsSinceEpoch,
          'updated_at': at.millisecondsSinceEpoch,
          'day_key': dayKey(at),
          'month_key': monthKey(at),
          'note': note,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return BudgetGateResult(
        allowed: true,
        reservationId: reservationId,
        warning: problems.join('. '),
      );
    });
  }

  Future<BudgetSettings> _budgetsIn(DatabaseExecutor txn) async {
    final rows = await txn.query(
      'finance_state',
      where: 'key = ?',
      whereArgs: <Object?>['budgets'],
    );
    if (rows.isEmpty) return const BudgetSettings();
    try {
      final decoded = jsonDecode(rows.first['value'] as String? ?? '{}');
      if (decoded is Map) {
        return BudgetSettings.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return const BudgetSettings();
  }

  /// Записать/обновить операцию идемпотентно по id.
  ///
  /// Правила слияния (поздняя цена и повторы):
  ///  - подтверждённая/частичная сумма не затирается неизвестной;
  ///  - та же сумма и статус — no-op (повтор x10 = одна запись);
  ///  - новая известная сумма обновляет ту же строку, день операции
  ///    остаётся днём первой записи.
  Future<void> record(FinanceEntry entry) async {
    final db = await _db();
    await db.transaction((txn) async {
      await _ensureInitializedIn(txn, entry.createdAt);
      await _recordIn(txn, entry);
    });
  }

  Future<void> _recordIn(DatabaseExecutor txn, FinanceEntry entry) async {
    final rows = await txn.query(
      'finance_entries',
      where: 'id = ?',
      whereArgs: <Object?>[entry.id],
    );
    if (rows.isNotEmpty) {
      final old = rows.first;
      final oldStatus = old['status'] as String? ?? '';
      final oldAmount = (old['amount_nano'] as num?)?.toInt();
      final oldCounts = oldAmount != null &&
          (oldStatus == FinanceStatus.confirmed ||
              oldStatus == FinanceStatus.partial);
      // Известная сумма не теряется от позднего «неизвестно».
      if (oldCounts && entry.amountNano == null) return;
      if (oldAmount == entry.amountNano && oldStatus == entry.status) {
        return;
      }
      await txn.update(
        'finance_entries',
        <String, Object?>{
          'kind': entry.kind,
          'provider_id': entry.providerId.isNotEmpty
              ? entry.providerId
              : old['provider_id'],
          'connection_id': entry.connectionId.isNotEmpty
              ? entry.connectionId
              : old['connection_id'],
          'model_id':
              entry.modelId.isNotEmpty ? entry.modelId : old['model_id'],
          'chat_id': entry.chatId.isNotEmpty ? entry.chatId : old['chat_id'],
          'message_id': entry.messageId.isNotEmpty
              ? entry.messageId
              : old['message_id'],
          'generation_id': entry.generationId.isNotEmpty
              ? entry.generationId
              : old['generation_id'],
          'status': entry.status,
          'amount_nano': entry.amountNano,
          'currency': entry.currency,
          'raw_amount':
              entry.rawAmount.isNotEmpty ? entry.rawAmount : old['raw_amount'],
          'is_auxiliary': entry.isAuxiliary ? 1 : 0,
          'prompt_tokens': entry.promptTokens,
          'completion_tokens': entry.completionTokens,
          'note': entry.note.isNotEmpty ? entry.note : old['note'],
          'updated_at': DateTime.now().millisecondsSinceEpoch,
        },
        where: 'id = ?',
        whereArgs: <Object?>[entry.id],
      );
      return;
    }
    await txn.insert('finance_entries', <String, Object?>{
      'id': entry.id,
      'kind': entry.kind,
      'provider_id': entry.providerId,
      'connection_id': entry.connectionId,
      'model_id': entry.modelId,
      'chat_id': entry.chatId,
      'message_id': entry.messageId,
      'generation_id': entry.generationId,
      'status': entry.status,
      'amount_nano': entry.amountNano,
      'currency': entry.currency,
      'raw_amount': entry.rawAmount,
      'is_auxiliary': entry.isAuxiliary ? 1 : 0,
      'prompt_tokens': entry.promptTokens,
      'completion_tokens': entry.completionTokens,
      'note': entry.note,
      'created_at': entry.createdAt.millisecondsSinceEpoch,
      'updated_at': entry.createdAt.millisecondsSinceEpoch,
      'day_key': dayKey(entry.createdAt),
      'month_key': monthKey(entry.createdAt),
    });
  }

  /// Завершение действия: записи + судьба резерва одной транзакцией.
  ///
  /// [fullyKnown] — все платные части сообщили сумму: резерв
  /// закрывается. Иначе (частичная/неизвестная цена, отключение или
  /// отмена после отправки) резерв остаётся «уточняется», уменьшенный
  /// на уже известную часть, чтобы не считать её дважды.
  Future<void> settle({
    required List<FinanceEntry> entries,
    String reservationId = '',
    required bool fullyKnown,
  }) async {
    final db = await _db();
    await db.transaction((txn) async {
      final at = entries.isEmpty ? DateTime.now() : entries.first.createdAt;
      await _ensureInitializedIn(txn, at);
      var knownNano = 0;
      for (final entry in entries) {
        await _recordIn(txn, entry);
        if (entry.countsAsSpent) knownNano += entry.amountNano!;
      }
      if (reservationId.isEmpty) return;
      if (fullyKnown) {
        await txn.update(
          'finance_reservations',
          <String, Object?>{
            'status': 'closed',
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id = ?',
          whereArgs: <Object?>[reservationId],
        );
      } else {
        final rows = await txn.query(
          'finance_reservations',
          where: 'id = ?',
          whereArgs: <Object?>[reservationId],
        );
        if (rows.isEmpty) return;
        final maxNano = (rows.first['max_nano'] as num?)?.toInt();
        final remaining =
            maxNano == null ? null : (maxNano - knownNano).clamp(0, maxNano);
        await txn.update(
          'finance_reservations',
          <String, Object?>{
            'status': 'unknown',
            'max_nano': remaining,
            'updated_at': DateTime.now().millisecondsSinceEpoch,
          },
          where: 'id = ?',
          whereArgs: <Object?>[reservationId],
        );
      }
    });
  }

  /// Освободить резерв, который ещё НЕ был отправлен провайдеру
  /// (действие отменили до отправки). После отправки так нельзя:
  /// провайдер мог списать — такой резерв закрывается только
  /// вручную на экране расходов ([closeReservationManually]).
  Future<void> releaseBeforeSend(String reservationId) async {
    if (reservationId.isEmpty) return;
    final db = await _db();
    await db.update(
      'finance_reservations',
      <String, Object?>{
        'status': 'released',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ? AND status = ?',
      whereArgs: <Object?>[reservationId, 'open'],
    );
  }

  /// Ручное закрытие открытого резерва пользователем (экран
  /// расходов): «провайдер не списал / цена уточнена вне журнала».
  Future<void> closeReservationManually(String reservationId) async {
    final db = await _db();
    await db.update(
      'finance_reservations',
      <String, Object?>{
        'status': 'closed',
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: <Object?>[reservationId],
    );
  }

  /// Итоги по чатам для списка истории: baseline (до журнала) и
  /// сумма журнала отдельно, чтобы интерфейс не смешивал их молча.
  Future<
      ({
        Map<String, int> baselineByChat,
        Map<String, int> ledgerByChat,
        Set<String> chatsWithUnknown,
      })> chatTotals() async {
    final db = await _db();
    await ensureInitialized();
    final baseline = <String, int>{};
    for (final row in await db.query('finance_baseline')) {
      baseline[row['chat_id'] as String? ?? ''] =
          (row['amount_nano'] as num?)?.toInt() ?? 0;
    }
    final ledger = <String, int>{};
    final spentRows = await db.rawQuery(
      'SELECT chat_id, COALESCE(SUM(amount_nano), 0) AS s '
      'FROM finance_entries '
      "WHERE currency = 'RUB' AND amount_nano IS NOT NULL "
      "AND status IN ('confirmed', 'partial') AND chat_id <> '' "
      'GROUP BY chat_id',
    );
    for (final row in spentRows) {
      ledger[row['chat_id'] as String? ?? ''] =
          (row['s'] as num?)?.toInt() ?? 0;
    }
    final unknown = <String>{};
    final unknownRows = await db.rawQuery(
      'SELECT DISTINCT chat_id FROM finance_entries '
      "WHERE status IN ('unknown', 'pending', 'partial') AND chat_id <> ''",
    );
    for (final row in unknownRows) {
      unknown.add(row['chat_id'] as String? ?? '');
    }
    return (
      baselineByChat: baseline,
      ledgerByChat: ledger,
      chatsWithUnknown: unknown,
    );
  }

  Future<FinanceSummary> summary({DateTime? now, int entryLimit = 200}) async {
    final at = now ?? DateTime.now();
    final db = await _db();
    await ensureInitialized(now: at);

    Future<int> spentWhere(String column, String key) async {
      final rows = await db.rawQuery(
        'SELECT COALESCE(SUM(amount_nano), 0) AS s FROM finance_entries '
        'WHERE $column = ? AND currency = ? AND amount_nano IS NOT NULL '
        "AND status IN ('confirmed', 'partial')",
        <Object?>[key, 'RUB'],
      );
      return (rows.first['s'] as num?)?.toInt() ?? 0;
    }

    Future<({int sum, bool unbounded})> reservedWhere(
      String column,
      String key,
    ) async {
      final rows = await db.rawQuery(
        'SELECT COALESCE(SUM(max_nano), 0) AS s, '
        'SUM(CASE WHEN max_nano IS NULL THEN 1 ELSE 0 END) AS u '
        'FROM finance_reservations '
        "WHERE $column = ? AND status IN ('open', 'unknown')",
        <Object?>[key],
      );
      return (
        sum: (rows.first['s'] as num?)?.toInt() ?? 0,
        unbounded: ((rows.first['u'] as num?)?.toInt() ?? 0) > 0,
      );
    }

    final todayReserved = await reservedWhere('day_key', dayKey(at));
    final monthReserved = await reservedWhere('month_key', monthKey(at));

    final byProvider = <String, int>{};
    for (final row in await db.rawQuery(
      'SELECT provider_id, COALESCE(SUM(amount_nano), 0) AS s '
      'FROM finance_entries '
      "WHERE month_key = ? AND currency = 'RUB' AND amount_nano IS NOT NULL "
      "AND status IN ('confirmed', 'partial') GROUP BY provider_id",
      <Object?>[monthKey(at)],
    )) {
      byProvider[row['provider_id'] as String? ?? ''] =
          (row['s'] as num?)?.toInt() ?? 0;
    }
    final byModel = <String, int>{};
    for (final row in await db.rawQuery(
      'SELECT provider_id, model_id, COALESCE(SUM(amount_nano), 0) AS s '
      'FROM finance_entries '
      "WHERE month_key = ? AND currency = 'RUB' AND amount_nano IS NOT NULL "
      "AND status IN ('confirmed', 'partial') "
      'GROUP BY provider_id, model_id',
      <Object?>[monthKey(at)],
    )) {
      byModel['${row['provider_id'] ?? ''}|${row['model_id'] ?? ''}'] =
          (row['s'] as num?)?.toInt() ?? 0;
    }

    final unknownRows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM finance_entries '
      "WHERE month_key = ? AND status IN ('unknown', 'pending')",
      <Object?>[monthKey(at)],
    );
    final preliminaryRows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount_nano), 0) AS s FROM finance_entries '
      "WHERE month_key = ? AND currency = 'RUB' AND status = 'preliminary'",
      <Object?>[monthKey(at)],
    );
    final baselineRows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount_nano), 0) AS s FROM finance_baseline',
    );

    final entryRows = await db.query(
      'finance_entries',
      orderBy: 'created_at DESC',
      limit: entryLimit,
    );
    final reservationRows = await db.query(
      'finance_reservations',
      where: "status IN ('open', 'unknown')",
      orderBy: 'created_at DESC',
    );

    return FinanceSummary(
      todayNano: await spentWhere('day_key', dayKey(at)),
      monthNano: await spentWhere('month_key', monthKey(at)),
      todayReservedNano: todayReserved.sum,
      monthReservedNano: monthReserved.sum,
      hasUnboundedReserve:
          todayReserved.unbounded || monthReserved.unbounded,
      unknownCount: (unknownRows.first['c'] as num?)?.toInt() ?? 0,
      preliminaryNano:
          (preliminaryRows.first['s'] as num?)?.toInt() ?? 0,
      byProviderMonth: byProvider,
      byModelMonth: byModel,
      entries: entryRows.map(_entryFromRow).toList(),
      openReservations:
          reservationRows.map(_reservationFromRow).toList(),
      baselineTotalNano:
          (baselineRows.first['s'] as num?)?.toInt() ?? 0,
      ledgerStartedAt: await ledgerStartedAt(),
      budgets: await budgets(),
    );
  }

  FinanceEntry _entryFromRow(Map<String, Object?> row) => FinanceEntry(
        id: row['id'] as String? ?? '',
        kind: row['kind'] as String? ?? FinanceKind.other,
        providerId: row['provider_id'] as String? ?? '',
        connectionId: row['connection_id'] as String? ?? '',
        modelId: row['model_id'] as String? ?? '',
        chatId: row['chat_id'] as String? ?? '',
        messageId: row['message_id'] as String? ?? '',
        generationId: row['generation_id'] as String? ?? '',
        status: row['status'] as String? ?? FinanceStatus.unknown,
        amountNano: (row['amount_nano'] as num?)?.toInt(),
        currency: row['currency'] as String? ?? 'RUB',
        rawAmount: row['raw_amount'] as String? ?? '',
        isAuxiliary: ((row['is_auxiliary'] as num?)?.toInt() ?? 0) == 1,
        promptTokens: (row['prompt_tokens'] as num?)?.toInt() ?? 0,
        completionTokens:
            (row['completion_tokens'] as num?)?.toInt() ?? 0,
        note: row['note'] as String? ?? '',
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (row['created_at'] as num?)?.toInt() ?? 0,
        ),
      );

  FinanceReservation _reservationFromRow(Map<String, Object?> row) =>
      FinanceReservation(
        id: row['id'] as String? ?? '',
        kind: row['kind'] as String? ?? FinanceKind.other,
        providerId: row['provider_id'] as String? ?? '',
        modelId: row['model_id'] as String? ?? '',
        chatId: row['chat_id'] as String? ?? '',
        maxNano: (row['max_nano'] as num?)?.toInt(),
        isAuxiliary: ((row['is_auxiliary'] as num?)?.toInt() ?? 0) == 1,
        status: row['status'] as String? ?? 'open',
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          (row['created_at'] as num?)?.toInt() ?? 0,
        ),
        note: row['note'] as String? ?? '',
      );
}
