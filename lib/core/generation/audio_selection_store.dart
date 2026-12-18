// Copyright (c) 2026 Minkail. All rights reserved.

/// Выбор пользователя для аудио-моделей (R-AUDIO-1): голос TTS и формат
/// выходного аудио. Статика активной сессии — тот же паттерн, что и
/// выбранные медиа-параметры ActiveModelController (selectedAspectRatio
/// и т.п., которые читает ChatService): панель ввода пишет, исполнитель
/// читает. null — значение не выбрано: поле в запрос не отправляется,
/// звучит голос/формат по умолчанию провайдера (никаких выдуманных
/// значений — чипы панели дают только документированные значения).
class AudioSelectionStore {
  AudioSelectionStore._();

  /// Выбранный голос TTS ('eve', 'Kore', ...); null — не выбран:
  /// поле voice в POST /audio/speech не отправляется.
  static String? voice;

  /// Формат выходного аудио — только значение из каталога модели
  /// (Polza: `response_format.values`) либо документированный
  /// контракт RouterAI (mp3/pcm; google/gemini-*-tts и
  /// heygen/heygen-voice-1* — только pcm). null — формат не выбран
  /// либо каталог его не дал: поле в запрос не отправляется,
  /// приложение формат не изобретает (L12-polza-tts-catalog).
  static String? responseFormat;

  /// Язык озвучки — только значение `language_code` из каталога
  /// модели (например 'ru' у Eleven/MiniMax); null — каталог язык
  /// не перечислил либо язык не выбран: поле не отправляется.
  static String? languageCode;

  /// Сброс выбора (смена модели — панель ввода).
  static void reset() {
    voice = null;
    responseFormat = null;
    languageCode = null;
  }
}
