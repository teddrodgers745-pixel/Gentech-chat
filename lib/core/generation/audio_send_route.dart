// Copyright (c) 2026 Minkail. All rights reserved.

import 'model_type_override_store.dart' show ModelTypes;

/// L1-tts-send: единая точка маршрутизации аудио-типов каталога при
/// отправке в чате.
///
/// Аудио-типы ('tts'/'stt') освобождены от guard'а R6-audio-robustness-3:
/// за ними стоят реальные аудио-маршруты [AudioSpeechExecutor] (POST
/// /audio/speech) и [AudioTranscriptionExecutor] (POST
/// /audio/transcriptions), заведённые в GenerationService в R-AUDIO-1.
/// chat_screen._send() применяет это решение ДО guard'а.
///
/// Остальные служебные типы (music, embedding, classification, ...) и
/// неизвестный тип по-прежнему блокируются guard'ом R6 с понятной
/// ошибкой [unsupportedChatTypeMessage].
///
/// Отдельная функция (а не inline-проверка в _send) — именованный живой
/// тест L1-T-* доказывает решение маршрутизации: tts/stt получают
/// аудио-маршрут, все прочие типы — нет (guard сохранён).

/// Аудио-маршрут отправки для типа модели: 'tts' | 'stt';
/// null — тип не является аудио-маршрутом чата (остаётся под guard'ом R6).
String? audioSendRouteFor(String rawType) {
  switch (rawType.trim().toLowerCase()) {
    case ModelTypes.tts:
      return ModelTypes.tts;
    case ModelTypes.stt:
      return ModelTypes.stt;
    default:
      return null;
  }
}

/// Понятный текст карточки ошибки guard'а R6 для типов без маршрута
/// в чате. L1-tts-send: формулировка «аудио-режим ещё не реализован»
/// убрана — аудио-режим (tts/stt) реализован и больше не попадает
/// в guard.
String unsupportedChatTypeMessage(String rawType) =>
    'Модель типа «${rawType.trim()}» пока не поддерживается в чате.';
