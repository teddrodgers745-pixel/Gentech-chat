// Copyright (c) 2026 Minkail. All rights reserved.

import '../models/message_part.dart';
import 'finance_ledger.dart';
import 'money.dart';

/// Сверка форм стоимости провайдеров для журнала.
///
/// Polza: usage.cost_rub — фактическая сумма в рублях, родительский
/// итог уже включает серверные инструменты (web_search/web_fetch).
/// cost рядом с cost_rub — та же сумма в другой записи, суммировать
/// их как две цены нельзя. RouterAI: usage.cost — рубли (currency в
/// usage не шлёт, валюту фиксирует слой подключения), fallback
/// GET /generation по X-Generation-Id — только при нуле/мусоре, как
/// уже делает аудио-путь; журнал получает готовую сумму оттуда и
/// обновляет ту же запись по generation id.
abstract final class UsageCost {
  /// Разбор usage в точную сумму журнала. null — usage нет вовсе.
  static ({
    int? amountNano,
    String rawAmount,
    String currency,
    int promptTokens,
    int completionTokens,
  })? parse(Map? usage, {String? providerCurrency}) {
    if (usage == null) return null;
    final costRub = usage['cost_rub'];
    final chosen = _isUsableNumber(costRub)
        ? costRub
        : _isUsableNumber(usage['cost'])
            ? usage['cost']
            : _isUsableNumber(usage['total_cost'])
                ? usage['total_cost']
                : null;
    final prompt = _intOf(usage['prompt_tokens'] ?? usage['input_tokens']);
    final completion =
        _intOf(usage['completion_tokens'] ?? usage['output_tokens']);
    if (chosen == null && prompt == 0 && completion == 0) return null;
    final rawCurrency = usage['currency'] is String
        ? (usage['currency'] as String).trim()
        : '';
    final currency = _isUsableNumber(costRub)
        ? 'RUB'
        : rawCurrency.isNotEmpty
            ? rawCurrency.toUpperCase()
            : (providerCurrency ?? '').trim().toUpperCase();
    return (
      amountNano: chosen == null
          ? null
          : chosen is num
              ? Money.nanoFromNum(chosen)
              : Money.parseDecimalToNano(chosen.toString()),
      rawAmount: chosen == null ? '' : chosen.toString(),
      currency: currency.isEmpty ? 'RUB' : currency,
      promptTokens: prompt,
      completionTokens: completion,
    );
  }

  static bool _isUsableNumber(Object? v) {
    if (v is num) return v.isFinite;
    if (v is String) return Money.parseDecimalToNano(v) != null;
    return false;
  }

  static int _intOf(Object? v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim()) ?? 0;
    return 0;
  }

  /// Запись журнала из уже разобранной стоимости сообщения
  /// (MessageCost): честность #1062 сохраняется — оценка остаётся
  /// предварительной, частичная — частичной, неизвестная — без суммы.
  static FinanceEntry entryFromMessageCost({
    required String id,
    required String kind,
    required MessageCost? cost,
    String providerId = '',
    String connectionId = '',
    String modelId = '',
    String chatId = '',
    String messageId = '',
    String generationId = '',
    bool isAuxiliary = false,
    String note = '',
    DateTime? at,
    bool pendingWhenUnknown = false,
  }) {
    final amount = cost?.cost;
    final currency = (cost?.currency.trim().isNotEmpty ?? false)
        ? cost!.currency.trim().toUpperCase()
        : 'RUB';
    final String status;
    if (cost == null || amount == null || !amount.isFinite) {
      status =
          pendingWhenUnknown ? FinanceStatus.pending : FinanceStatus.unknown;
    } else if (cost.isEstimate) {
      status = FinanceStatus.preliminary;
    } else if (cost.isPartial) {
      status = FinanceStatus.partial;
    } else {
      status = FinanceStatus.confirmed;
    }
    return FinanceEntry(
      id: id,
      kind: kind,
      providerId: providerId,
      connectionId: connectionId,
      modelId: modelId,
      chatId: chatId,
      messageId: messageId,
      generationId: generationId,
      status: status,
      amountNano:
          amount == null || !amount.isFinite ? null : Money.nanoFromNum(amount),
      currency: currency,
      rawAmount: Money.rawOfNum(amount),
      isAuxiliary: isAuxiliary,
      promptTokens: cost?.promptTokens ?? 0,
      completionTokens: cost?.completionTokens ?? 0,
      note: note,
      createdAt: at ?? DateTime.now(),
    );
  }
}
