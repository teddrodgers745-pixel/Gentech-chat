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

  /// Формат выходного аудио ('mp3' | 'pcm'); null — 'mp3' по умолчанию.
  /// Для google/gemini-*-tts и heygen/heygen-voice-1* исполнитель
  /// фиксирует 'pcm' принудительно (доки RouterAI).
  static String? responseFormat;

  /// Сброс выбора (смена модели — панель ввода).
  static void reset() {
    voice = null;
    responseFormat = null;
  }
}
