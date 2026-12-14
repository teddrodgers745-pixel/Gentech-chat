// Copyright (c) 2026 Minkail. All rights reserved.

import '../../models/chat_message.dart';
import '../models/message_part.dart';

/// Результат применения стоимости к аудио-части сообщения.
class AudioCostUpdateResult {
  /// Часть была изменена (стоимость перешла из null в известную).
  final bool changed;

  /// Сколько рублей добавить к итогу чата. Ноль — сумма не факт/RUB
  /// либо обновление не изменило часть (идемпотентный повтор).
  final double addedRub;

  const AudioCostUpdateResult({
    required this.changed,
    required this.addedRub,
  });

  static const AudioCostUpdateResult none =
      AudioCostUpdateResult(changed: false, addedRub: 0);
}

/// Идемпотентно применяет фактическую стоимость [cost] к AudioPart
/// сообщения [message].
///
/// L10-audio-result-cost:
///  * часть ищется по X-Generation-Id ([generationId]); для старого
///    аудио без идентификатора допускается единственная аудио-часть
///    в сообщении;
///  * если у части стоимость уже известна (в том числе пришла первым
///    GenCompleted или была восстановлена из хранилища), повтор НЕ
///    меняет часть и возвращает changed == false — итог чата растёт
///    ровно один раз;
///  * отрицательная/неконечная/отсутствующая сумма не применяется
///    (ноль не подставляется вместо неизвестной стоимости);
///  * к итогу чата добавляется только фактическая рублёвая сумма
///    (isEstimate == false, currency == 'RUB').
AudioCostUpdateResult applyAudioCostToMessage(
  ChatMessage message,
  MessageCost cost, {
  String generationId = '',
}) {
  final amount = cost.cost;
  if (amount == null || !amount.isFinite || amount < 0) {
    return AudioCostUpdateResult.none;
  }
  final gen = generationId.trim();

  int target = -1;
  if (gen.isNotEmpty) {
    for (int i = 0; i < message.parts.length; i++) {
      final p = message.parts[i];
      if (p is AudioPart && p.generationId.trim() == gen) {
        target = i;
        break;
      }
    }
  }
  if (target < 0) {
    final withoutGen = <int>[];
    final allAudio = <int>[];
    for (int i = 0; i < message.parts.length; i++) {
      final p = message.parts[i];
      if (p is! AudioPart) continue;
      allAudio.add(i);
      if (p.generationId.trim().isEmpty) withoutGen.add(i);
    }
    if (withoutGen.length == 1) {
      target = withoutGen.single;
    } else if (allAudio.length == 1) {
      // В одном ответе ровно одна аудио-часть: стоимость относится к ней
      // даже если идентификатор в старой записи не сохранился.
      target = allAudio.single;
    }
  }
  if (target < 0) return AudioCostUpdateResult.none;

  final part = message.parts[target] as AudioPart;
  // Идемпотентность: уже известную фактическую стоимость не переписываем
  // и повторно к итогу чата не прибавляем.
  if (part.cost != null) return AudioCostUpdateResult.none;

  message.parts[target] = part.copyWith(cost: cost);
  final currency = cost.currency.trim().toUpperCase();
  final added =
      currency == 'RUB' && !cost.isEstimate ? amount : 0.0;
  return AudioCostUpdateResult(changed: true, addedRub: added);
}
