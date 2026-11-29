// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

/// Отмена опроса из интерфейса (кнопка «стоп», смена чата).
class PollCancelled implements Exception {
  const PollCancelled();
}

/// Устойчивый сбой опроса: сеть недоступна [MediaStatusPoller.maxTransientRetries]
/// раз подряд в рамках попытки. Задача не отменена и не удалена — её статус
/// неизвестен, запись сохраняется для возобновления без повторной оплаты.
class PollTransientFailure implements Exception {
  final String message;

  const PollTransientFailure(this.message);

  @override
  String toString() => 'PollTransientFailure: $message';
}

/// Общий каркас цикла опроса статуса медиа-задачи (R6-audio-robustness-3,
/// п.8): единый для внутреннего цикла видео-задачи и публичного опроса
/// медиа-задачи инструмента в [AsyncJobExecutor]. Каркас отвечает за
/// интервалы между попытками, лимит попыток, транзиентные повторы
/// с нарастающей паузой и отмену; разбор ответа провайдера и превращение
/// его в [T] остаётся у вызывающей стороны через [attemptFn].
///
/// Контракт исключений:
/// - [PollCancelled] — внешняя отмена (isCancelled вернул true);
/// - [PollTransientFailure] — сеть недоступна, повторы исчерпаны
///   (бросается повторно после исчерпания [maxTransientRetries]);
/// - любые прочие исключения ([GenError], Exception) — фатальные для
///   попытки, транзитом передаются вызывающему без повторов.
///
/// J4-dns-poll: транзиентные сетевые сбои (DNS «Failed host lookup»,
/// обрыв соединения, таймаут) переживаются бюджетом [maxTransientRetries]
/// попыток подряд. Пауза между повторами растёт линейно
/// ([transientBackoffBase] x номер повтора), но ограничивается сверху
/// [transientBackoffCap] — большой бюджет не превращается в сверхдлинные
/// паузы в хвосте. Фатальные исходы (failed-статус, 401/402/403/429,
/// 404/405) повторами не глотаются — передаются вызывающему сразу.
class MediaStatusPoller<T> {
  /// Пауза между логическими попытками (успешными и «ещё не готово»).
  final Duration interval;

  /// Максимальное число логических попыток.
  final int maxAttempts;

  /// Сколько раз повторить при транзиентном сетевом сбое одной попытки.
  final int maxTransientRetries;

  /// База нарастающей паузы между транзиентными повторами (x1, x2, ...).
  final Duration transientBackoffBase;

  /// Верхняя граница паузы между транзиентными повторами
  /// (J4-dns-poll); null — пауза не ограничивается. Кап позволяет
  /// задать большой бюджет повторов (пережить сбой сети/DNS
  /// длительностью в минуты) без линейного взрыва пауз в хвосте:
  /// повторные попытки при недоступной сети идут с постоянным
  /// максимальным интервалом.
  final Duration? transientBackoffCap;

  /// Внешний признак отмены (кнопка «стоп»); null — отмена не отслеживается.
  final bool Function()? isCancelled;

  /// Колбэк транзиентного повтора: (попытка, номер повтора, сообщение).
  final void Function(int attempt, int retry, String message)?
      onTransientRetry;

  const MediaStatusPoller({
    required this.interval,
    required this.maxAttempts,
    required this.maxTransientRetries,
    required this.transientBackoffBase,
    this.transientBackoffCap,
    this.isCancelled,
    this.onTransientRetry,
  });

  /// Выполняет [attemptFn] по циклу опроса; каждое значение стрима —
  /// результат попытки, давшей статус (фатальный код, готовый URL
  /// либо «ещё выполняется» — решает вызывающая сторона).
  Stream<T> poll(Future<T> Function(int attempt) attemptFn) async* {
    for (var n = 1; n <= maxAttempts; n++) {
      var retry = 0;
      while (true) {
        if (isCancelled?.call() ?? false) {
          throw const PollCancelled();
        }
        try {
          yield await attemptFn(n);
          break;
        } on PollTransientFailure catch (e) {
          retry++;
          onTransientRetry?.call(n, retry, e.message);
          if (retry > maxTransientRetries) rethrow;
          var wait = transientBackoffBase * retry;
          final cap = transientBackoffCap;
          if (cap != null && wait > cap) wait = cap;
          await Future<void>.delayed(wait);
        }
      }
      if (n < maxAttempts) {
        await Future<void>.delayed(interval);
      }
    }
  }
}
