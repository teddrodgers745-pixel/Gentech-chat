// Copyright (c) 2026 Minkail. All rights reserved.

// Финансовый журнал и бюджеты: идемпотентность повтора, параллельные
// чаты против лимита, отключение после отправки, поздняя цена,
// перезапуск, смена дня, частичная цена, сверка форм Polza/RouterAI,
// исторический итог без задвоения, строгий/предупреждающий режимы.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../lib/core/finance/finance_ledger.dart';
import '../lib/core/finance/money.dart';
import '../lib/core/finance/usage_cost.dart';
import '../lib/core/history/history_db.dart';
import '../lib/core/models/message_part.dart';
import '../lib/screens/expenses_screen.dart';

int rub(num v) => Money.nanoFromNum(v)!;

FinanceEntry entry(
  String id, {
  String kind = FinanceKind.answer,
  String status = FinanceStatus.confirmed,
  int? amountNano,
  String providerId = 'polza',
  String modelId = 'model-a',
  String chatId = 'chat-1',
  bool isAuxiliary = false,
  DateTime? at,
}) {
  return FinanceEntry(
    id: id,
    kind: kind,
    providerId: providerId,
    modelId: modelId,
    chatId: chatId,
    status: status,
    amountNano: amountNano,
    isAuxiliary: isAuxiliary,
    createdAt: at ?? DateTime(2026, 12, 30, 12),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tempDir;
  var dbSeq = 0;
  final now = DateTime(2026, 12, 30, 12);

  (HistoryDb, FinanceLedger) fresh() {
    dbSeq++;
    final db = HistoryDb(path: '${tempDir.path}/finance_$dbSeq.db');
    return (db, FinanceLedger(historyDb: db));
  }

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gentech_finance_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('деньги целыми нано-рублями', () {
    test('точный разбор десятичной строки провайдера', () {
      expect(Money.parseDecimalToNano('0.86105448'), 861054480);
      expect(Money.parseDecimalToNano('12,34'), rub(12.34));
      expect(Money.parseDecimalToNano('1e-7'), 100);
      expect(Money.parseDecimalToNano('0.0000000005'), 1);
      expect(Money.parseDecimalToNano('мусор'), isNull);
      expect(Money.nanoFromNum(0.86105448), 861054480);
    });

    test('формат по политике L10 точной арифметикой', () {
      expect(Money.rubText(0), '0,00 ₽');
      expect(Money.rubText(rub(0.86)), '0,86 ₽');
      expect(Money.rubText(rub(0.0012)), '0,0012 ₽');
      expect(Money.rubText(10), '< 0,0001 ₽');
      expect(Money.rubText(rub(1234.5)), '1234,50 ₽');
    });

    test('сумма многих мелких операций не плывёт как double', () async {
      final (_, ledger) = fresh();
      for (var i = 0; i < 100; i++) {
        await ledger.record(entry('e$i', amountNano: rub(0.86105448)));
      }
      final summary = await ledger.summary(now: now);
      expect(summary.todayNano, 100 * 861054480);
    });
  });

  group('сверка форм провайдеров', () {
    test('Polza: cost_rub и cost не суммируются как две цены', () {
      final parsed = UsageCost.parse(<String, dynamic>{
        'cost_rub': 1.5,
        'cost': 1.5,
        'prompt_tokens': 100,
        'completion_tokens': 50,
      });
      expect(parsed!.amountNano, rub(1.5));
      expect(parsed.currency, 'RUB');
      expect(parsed.rawAmount, '1.5');
    });

    test('Polza: родительский итог уже включает серверные инструменты',
        () {
      // usage с cost_rub — итог с поиском; отдельной строки поиска
      // из того же usage не рождается.
      final parsed = UsageCost.parse(<String, dynamic>{
        'cost_rub': '2.75',
        'cost': '2.75',
        'prompt_tokens': 10,
        'completion_tokens': 5,
      });
      expect(parsed!.amountNano, rub(2.75));
    });

    test('RouterAI: usage.cost — рубли по контракту подключения', () {
      final parsed = UsageCost.parse(
        <String, dynamic>{'cost': 2.2, 'prompt_tokens': 7},
        providerCurrency: 'RUB',
      );
      expect(parsed!.amountNano, rub(2.2));
      expect(parsed.currency, 'RUB');
    });

    test('мусор вместо суммы — неизвестно, а не ноль', () {
      final parsed = UsageCost.parse(
        <String, dynamic>{'cost': 'нет', 'prompt_tokens': 7},
        providerCurrency: 'RUB',
      );
      expect(parsed!.amountNano, isNull);
    });
  });

  group('идемпотентность и поздняя цена', () {
    test('повтор того же события x10 — одна запись', () async {
      final (_, ledger) = fresh();
      for (var i = 0; i < 10; i++) {
        await ledger.record(entry('job:42', amountNano: rub(3)));
      }
      final summary = await ledger.summary(now: now);
      expect(summary.entries.length, 1);
      expect(summary.todayNano, rub(3));
    });

    test('поздняя цена обновляет запись, а не создаёт новую', () async {
      final (_, ledger) = fresh();
      await ledger.record(entry(
        'gen:7',
        kind: FinanceKind.tts,
        status: FinanceStatus.pending,
      ));
      await ledger.record(entry(
        'gen:7',
        kind: FinanceKind.tts,
        amountNano: rub(0.43),
      ));
      // Повторный статус-запрос существующей генерации — не второй charge.
      await ledger.record(entry(
        'gen:7',
        kind: FinanceKind.tts,
        amountNano: rub(0.43),
      ));
      final summary = await ledger.summary(now: now);
      expect(summary.entries.length, 1);
      expect(summary.entries.single.status, FinanceStatus.confirmed);
      expect(summary.todayNano, rub(0.43));
      expect(summary.unknownCount, 0);
    });

    test('подтверждённая сумма не затирается поздним «неизвестно»',
        () async {
      final (_, ledger) = fresh();
      await ledger.record(entry('a', amountNano: rub(5)));
      await ledger.record(
          entry('a', status: FinanceStatus.unknown));
      final summary = await ledger.summary(now: now);
      expect(summary.todayNano, rub(5));
    });

    test('частичная цена: известная часть в итоге, статус частичный',
        () async {
      final (_, ledger) = fresh();
      await ledger.record(UsageCost.entryFromMessageCost(
        id: 'p1',
        kind: FinanceKind.answer,
        cost: const MessageCost(
          cost: 1.25,
          currency: 'RUB',
          isPartial: true,
        ),
        chatId: 'chat-1',
        at: now,
      ));
      final summary = await ledger.summary(now: now);
      expect(summary.todayNano, rub(1.25));
      expect(summary.entries.single.status, FinanceStatus.partial);
    });

    test('оценка предварительная и в фактический итог не входит',
        () async {
      final (_, ledger) = fresh();
      await ledger.record(UsageCost.entryFromMessageCost(
        id: 'img1',
        kind: FinanceKind.image,
        cost: const MessageCost(
          cost: 4,
          currency: 'RUB',
          isEstimate: true,
        ),
        chatId: 'chat-1',
        at: now,
      ));
      final summary = await ledger.summary(now: now);
      expect(summary.todayNano, 0);
      expect(summary.preliminaryNano, rub(4));
    });
  });

  group('бюджеты и резервы', () {
    test('параллельные чаты: лимит 100, два по 60 — проходит один',
        () async {
      final (_, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        dayLimitNano: rub(100),
        strict: true,
      ));
      final results = await Future.wait(<Future<BudgetGateResult>>[
        ledger.reserve(
          reservationId: 'chat-a:reserve',
          kind: FinanceKind.answer,
          chatId: 'chat-a',
          maxNano: rub(60),
          now: now,
        ),
        ledger.reserve(
          reservationId: 'chat-b:reserve',
          kind: FinanceKind.answer,
          chatId: 'chat-b',
          maxNano: rub(60),
          now: now,
        ),
      ]);
      expect(results.where((r) => r.allowed).length, 1);
      expect(results.where((r) => !r.allowed).length, 1);
    });

    test('подтверждённое + резерв + максимум против лимита', () async {
      final (_, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        dayLimitNano: rub(100),
        strict: true,
      ));
      await ledger.record(entry('spent', amountNano: rub(50), at: now));
      final first = await ledger.reserve(
        reservationId: 'r1',
        kind: FinanceKind.answer,
        maxNano: rub(40),
        now: now,
      );
      expect(first.allowed, isTrue);
      final second = await ledger.reserve(
        reservationId: 'r2',
        kind: FinanceKind.answer,
        maxNano: rub(20),
        now: now,
      );
      expect(second.allowed, isFalse);
      expect(second.blockedReason, contains('Дневной бюджет'));
    });

    test('строгий режим блокирует неограниченный максимум', () async {
      final (_, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        actionLimitNano: rub(10),
        strict: true,
      ));
      final result = await ledger.reserve(
        reservationId: 'r1',
        kind: FinanceKind.answer,
        now: now,
      );
      expect(result.allowed, isFalse);
      expect(result.blockedReason, contains('нельзя разумно ограничить'));
    });

    test('режим предупреждения пропускает с предупреждением и резервом',
        () async {
      final (_, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        dayLimitNano: rub(10),
        strict: false,
      ));
      final result = await ledger.reserve(
        reservationId: 'r1',
        kind: FinanceKind.answer,
        maxNano: rub(60),
        now: now,
      );
      expect(result.allowed, isTrue);
      expect(result.warning, isNotEmpty);
      final summary = await ledger.summary(now: now);
      expect(summary.todayReservedNano, rub(60));
    });

    test('отключение после отправки резерв не освобождает', () async {
      final (_, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        dayLimitNano: rub(100),
        strict: true,
      ));
      await ledger.reserve(
        reservationId: 'r1',
        kind: FinanceKind.answer,
        maxNano: rub(60),
        now: now,
      );
      // Оплаченная часть известна (10 ₽), остальное — неизвестно.
      await ledger.settle(
        entries: <FinanceEntry>[
          entry('r1:round:0', amountNano: rub(10), at: now),
        ],
        reservationId: 'r1',
        fullyKnown: false,
      );
      final summary = await ledger.summary(now: now);
      expect(summary.todayNano, rub(10));
      // Резерв уменьшен на известную часть, но не освобождён.
      expect(summary.todayReservedNano, rub(50));
      expect(summary.openReservations.single.status, 'unknown');
      // Новое действие на 50 впритык проходит, на 51 — нет.
      final fits = await ledger.reserve(
        reservationId: 'r2',
        kind: FinanceKind.answer,
        maxNano: rub(40),
        now: now,
      );
      expect(fits.allowed, isTrue);
      final over = await ledger.reserve(
        reservationId: 'r3',
        kind: FinanceKind.answer,
        maxNano: rub(1),
        now: now,
      );
      expect(over.allowed, isFalse);
    });

    test('полностью известная цена закрывает резерв', () async {
      final (_, ledger) = fresh();
      await ledger.reserve(
        reservationId: 'r1',
        kind: FinanceKind.answer,
        maxNano: rub(60),
        now: now,
      );
      await ledger.settle(
        entries: <FinanceEntry>[
          entry('r1:round:0', amountNano: rub(12), at: now),
        ],
        reservationId: 'r1',
        fullyKnown: true,
      );
      final summary = await ledger.summary(now: now);
      expect(summary.todayNano, rub(12));
      expect(summary.todayReservedNano, 0);
      expect(summary.openReservations, isEmpty);
    });

    test('отдельный лимит вспомогательных моделей', () async {
      final (_, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        auxDayLimitNano: rub(5),
        strict: true,
      ));
      await ledger.record(entry(
        'router1',
        kind: FinanceKind.router,
        amountNano: rub(4),
        isAuxiliary: true,
        at: now,
      ));
      final router = await ledger.reserve(
        reservationId: 'router2:reserve',
        kind: FinanceKind.router,
        maxNano: rub(2),
        isAuxiliary: true,
        now: now,
      );
      expect(router.allowed, isFalse);
      // Основное действие вспомогательным лимитом не блокируется.
      final main = await ledger.reserve(
        reservationId: 'main:reserve',
        kind: FinanceKind.answer,
        maxNano: rub(2),
        now: now,
      );
      expect(main.allowed, isTrue);
    });

    test('повтор резерва того же действия не ставит второй', () async {
      final (_, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        dayLimitNano: rub(100),
        strict: true,
      ));
      final first = await ledger.reserve(
        reservationId: 'same',
        kind: FinanceKind.answer,
        maxNano: rub(60),
        now: now,
      );
      final again = await ledger.reserve(
        reservationId: 'same',
        kind: FinanceKind.answer,
        maxNano: rub(60),
        now: now,
      );
      expect(first.allowed, isTrue);
      expect(again.allowed, isTrue);
      final summary = await ledger.summary(now: now);
      expect(summary.todayReservedNano, rub(60));
    });
  });

  group('перезапуск, смена дня, история', () {
    test('перезапуск: записи, бюджеты и резервы на месте', () async {
      final (db, ledger) = fresh();
      await ledger.saveBudgets(BudgetSettings(
        dayLimitNano: rub(100),
        strict: true,
      ));
      await ledger.reserve(
        reservationId: 'r1',
        kind: FinanceKind.answer,
        maxNano: rub(30),
        now: now,
      );
      await ledger.record(entry('e1', amountNano: rub(7), at: now));
      await db.close();

      final reopened = FinanceLedger(historyDb: db);
      final summary = await reopened.summary(now: now);
      expect(summary.todayNano, rub(7));
      expect(summary.todayReservedNano, rub(30));
      expect(summary.budgets.dayLimitNano, rub(100));
      expect(summary.budgets.strict, isTrue);
    });

    test('смена дня: вчерашнее не входит в сегодня, месяц общий',
        () async {
      final (_, ledger) = fresh();
      final yesterday = DateTime(2026, 12, 29, 23, 59);
      await ledger.record(
          entry('y', amountNano: rub(9), at: yesterday));
      await ledger.record(entry('t', amountNano: rub(1), at: now));
      final summary = await ledger.summary(now: now);
      expect(summary.todayNano, rub(1));
      expect(summary.monthNano, rub(10));
    });

    test('исторический итог снимком с датой и не задваивается',
        () async {
      final (db, ledger) = fresh();
      await db.migrate(
        rawChats: <dynamic>[
          <String, dynamic>{
            'id': 'old-chat',
            'title': 'Старый',
            'updatedAt': '2026-12-01T10:00:00.000',
            'createdAt': '2026-12-01T09:00:00.000',
            'modelId': '',
            'modelConnectionId': '',
            'modelProviderId': '',
            'totalCost': 42.5,
            'messages': <dynamic>[],
          },
        ],
        sourceRaw: '[]',
        sourceKind: 'fresh',
      );
      await ledger.ensureInitialized(now: now);
      await ledger.ensureInitialized(now: now.add(const Duration(days: 1)));
      await ledger.record(entry(
        'new1',
        amountNano: rub(2),
        chatId: 'old-chat',
        at: now,
      ));
      final totals = await ledger.chatTotals();
      expect(totals.baselineByChat['old-chat'], rub(42.5));
      expect(totals.ledgerByChat['old-chat'], rub(2));
      final summary = await ledger.summary(now: now);
      expect(summary.baselineTotalNano, rub(42.5));
      // История по дням задним числом не раскладывается.
      expect(summary.todayNano, rub(2));
      expect(summary.ledgerStartedAt, now);
    });
  });

  testWidgets('экран расходов: итоги, граница журнала, бюджеты',
      (tester) async {
    final (_, ledger) = fresh();
    // Настоящий SQLite внутри FakeAsync виджет-теста не завершается:
    // запись и загрузка экрана — через runAsync, не pumpAndSettle
    // (спиннер загрузки к тому же анимируется бесконечно).
    await tester.runAsync(() async {
      await ledger.record(entry(
        'e1',
        amountNano: rub(12.5),
        at: DateTime.now(),
      ));
    });
    await tester.pumpWidget(
      MaterialApp(home: ExpensesScreen(ledger: ledger)),
    );
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
      if (find.text('Сегодня').evaluate().isNotEmpty) break;
    }
    expect(find.text('Расходы и бюджеты'), findsOneWidget);
    expect(
      find.textContaining('только этого приложения'),
      findsOneWidget,
    );
    expect(find.text('Сегодня'), findsOneWidget);
    expect(find.text('12,50 ₽'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('БЮДЖЕТЫ GENTECH'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('БЮДЖЕТЫ GENTECH'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('ОПЕРАЦИИ'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('ОПЕРАЦИИ'), findsOneWidget);
  });
}
