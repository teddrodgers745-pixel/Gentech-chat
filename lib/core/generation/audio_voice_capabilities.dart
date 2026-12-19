// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';
import 'dart:io';

import '../catalog/catalog_entry.dart';

/// Контракт параметра `voice` для TTS-модели.
///
/// L10-voice-deadend: контракт берётся из каталога (mediaParams,
/// supportedParams) либо из живой документации выбранного провайдера.
/// Правило RouterAI («voice обязателен, кроме input_references») не
/// применяется к произвольным провайдерам: для них без данных каталога
/// контракт остаётся [AudioVoiceRequirement.unknown].
enum AudioVoiceRequirement {
  required,
  optional,
  unknown,
}

/// Поддержка русского языка озвучкой — ТОЛЬКО по данным каталога.
///
/// L12-polza-tts-catalog:
///  - [supported]: каталог перечислил `language_code` с `ru` (Eleven,
///    MiniMax) либо среди голосов есть русский;
///  - [unsupported]: каталог перечислил языки без `ru`, либо все
///    голоса несут языковые метки и русской среди них нет (MAI:
///    en-US/es-MX/fr-FR/de-DE; Deepgram: суффиксы -en/-es/...);
///  - [unknown]: каталог язык не указал и по голосам он не виден
///    (Gemini: Zephyr/Kore) — ни поддержку, ни её отсутствие
///    приложение не придумывает.
enum AudioRussianSupport {
  supported,
  unsupported,
  unknown,
}

/// Возможности озвучки активной модели: голоса, обязательность voice,
/// клонирование по образцу, допустимые форматы и ссылка на документацию.
///
/// Источник правды — каталог провайдера (`CatalogEntry.mediaParams`:
/// `voices`, `voice_required`, `supports_voice_cloning`) и проверенная
/// документация выбранного провайдера:
///  - RouterAI: https://routerai.ru/docs/guides/overview/multimodal/text-to-speech
///    (`voice` — Да*, набор голосов зависит от модели; `input_references`
///    вместо `voice`; `response_format` mp3/pcm; клонирование — только
///    перечисленные в документации модели; Gemini TTS — только pcm);
///  - Polza: https://polza.ai/docs/api-reference/audio/speech
///    (`voice` — обязательный; список значений — из параметров каталога).
///
/// Голоса и дефолты НЕ выдумываются: пустой список каталога означает
/// ручной ввод ID голоса из документации, а не набор-шаблон.
class AudioVoiceCapabilities {
  final String modelId;
  final List<String> voices;
  final AudioVoiceRequirement requirement;
  final bool supportsVoiceClone;

  /// Форматы выходного аудио: у Polza — только `response_format` из
  /// каталога (пустой список = каталог формат не дал, приложение его
  /// не изобретает и поле в запрос не отправляет); у RouterAI —
  /// документированные mp3/pcm (Gemini/heygen — только pcm).
  final List<String> formats;

  /// Дефолтный формат из каталога (`response_format.default`), если
  /// каталог его назвал и он входит в [formats].
  final String formatDefault;

  /// Языки из каталога (`parameters.language_code.values`) в исходном
  /// порядке; пустой список — каталог язык не перечислил.
  final List<String> languages;

  /// Дефолтный язык из каталога (`language_code.default`), если назван.
  final String languageDefault;

  /// Цена озвучки за миллион символов из каталога
  /// (`pricing.tts_per_million_characters`); null — такой цены нет
  /// (например, токенная цена Gemini): оценку не выдумываем.
  final double? ttsPricePerMillionChars;
  final String ttsCurrency;

  final String docsUrl;
  final String providerId;

  const AudioVoiceCapabilities({
    this.modelId = '',
    this.voices = const <String>[],
    this.requirement = AudioVoiceRequirement.unknown,
    this.supportsVoiceClone = false,
    this.formats = const <String>[],
    this.formatDefault = '',
    this.languages = const <String>[],
    this.languageDefault = '',
    this.ttsPricePerMillionChars,
    this.ttsCurrency = '',
    this.docsUrl = '',
    this.providerId = '',
  });

  bool get requiresVoice => requirement == AudioVoiceRequirement.required;
  bool get voiceOptional => requirement == AudioVoiceRequirement.optional;

  /// Русский язык по каталогу/голосам (см. [AudioRussianSupport]).
  AudioRussianSupport get russianSupport {
    if (languages.isNotEmpty) {
      final lower = languages.map((e) => e.trim().toLowerCase()).toList();
      if (lower.any((e) => e == 'ru' || e.startsWith('ru-') ||
          e.startsWith('ru_'))) {
        return AudioRussianSupport.supported;
      }
      // Только 'auto' — каталог язык не зафиксировал: честно unknown.
      if (lower.every((e) => e == 'auto')) {
        return AudioRussianSupport.unknown;
      }
      return AudioRussianSupport.unsupported;
    }
    final voiceLangs = <String>{};
    for (final v in voices) {
      final lang = _voiceLanguage(v);
      if (lang != null) voiceLangs.add(lang);
    }
    if (voiceLangs.contains('ru')) return AudioRussianSupport.supported;
    if (voiceLangs.isNotEmpty) return AudioRussianSupport.unsupported;
    return AudioRussianSupport.unknown;
  }

  /// Языковая метка ID голоса, если она в нём явно записана:
  /// префикс локали (`en-US-Harper:MAI-Voice-2` -> en) либо суффикс
  /// (`aura-2-thalia-en` -> en). Имена без метки (Zephyr, Kore,
  /// Wise_Woman) дают null — язык по ним не угадываем.
  static String? _voiceLanguage(String voice) {
    final v = voice.trim();
    final prefix = RegExp(r'^([a-z]{2})[-_][A-Z]{2}(?:[-_:]|$)')
        .firstMatch(v);
    if (prefix != null) return prefix.group(1);
    final suffix = RegExp(r'[-_]([a-z]{2})$').firstMatch(v);
    if (suffix != null) return suffix.group(1);
    return null;
  }

  /// Оценка стоимости озвучки [text] по каталожной цене за символы;
  /// null — цены за символы в каталоге нет.
  double? estimateCostForText(String text) {
    final price = ttsPricePerMillionChars;
    if (price == null || !price.isFinite || price < 0) return null;
    final chars = text.runes.length;
    if (chars <= 0) return null;
    return price * chars / 1000000;
  }

  /// Собирает возможности из записи каталога и известных правил
  /// выбранного провайдера. [isTts] — активная модель является озвучкой
  /// (тип каталога tts).
  static AudioVoiceCapabilities resolve({
    CatalogEntry? entry,
    String? connectionId,
    String modelId = '',
    bool isTts = true,
  }) {
    final id = (entry?.id ?? modelId).trim();
    final cidRaw = (connectionId ?? entry?.connectionId ?? '').trim();
    final cid = cidRaw.toLowerCase();
    final lowerId = id.toLowerCase();
    final isRouterAi = cid.contains('routerai');
    final isPolza = cid.contains('polza');
    final entryType = (entry?.type ?? '').trim().toLowerCase();
    final tts = isTts || entryType == 'tts';

    final media = entry?.mediaParams;

    var voices = _stringsFrom(
      _mediaValue(
        media,
        const <String>[
          'voices',
          // L12-routerai-voices-catalog: официальный список голосов
          // RouterAI, если запись каталога несёт его сырым полем.
          'supported_tts_voices',
          'supported_voices',
          'voice_ids',
          'supported_voice_ids',
        ],
      ),
    );
    if (voices.isEmpty) {
      voices = _stringsFrom(_mediaValue(media, const <String>['voice']));
    }
    voices = _dedupe(voices);

    bool? required = _asBool(
      _mediaValue(
        media,
        const <String>[
          'voice_required',
          'requires_voice',
          'require_voice',
          'tts_voice_required',
        ],
      ),
    );
    final optional = _asBool(
      _mediaValue(media, const <String>['voice_optional', 'optional_voice']),
    );
    if (required == null && optional != null) {
      required = !optional;
    }
    final voiceConstraint = _mediaValue(media, const <String>['voice']);
    if (required == null && voiceConstraint is Map) {
      final r = _asBool(voiceConstraint['required'] ??
          voiceConstraint['is_required']);
      if (r != null) required = r;
      final o = _asBool(voiceConstraint['optional'] ??
          voiceConstraint['is_optional']);
      if (required == null && o != null) required = !o;
    }

    bool? clone = _asBool(
      _mediaValue(
        media,
        const <String>[
          'supports_voice_cloning',
          'voice_cloning',
          'supported_voice_cloning',
          'supports_input_references',
        ],
      ),
    );
    if (clone == null) {
      final rawClone = _mediaValue(
        media,
        const <String>['voice_cloning', 'input_references'],
      );
      if (rawClone is Map) {
        final enabled = _asBool(rawClone['enabled'] ??
            rawClone['supported'] ??
            rawClone['available']);
        if (enabled != null) clone = enabled;
      }
    }
    if (clone == null && entry != null) {
      final supported = entry.supportedParams
          .map((e) => e.trim().toLowerCase())
          .toSet();
      if (supported.contains('input_references') ||
          supported.contains('voice_cloning')) {
        clone = true;
      }
    }

    if (tts) {
      if (isRouterAi) {
        // Живая документация RouterAI, раздел «Синтез речи (TTS)»:
        // voice — обязательный (Да*), не передаётся вместе с
        // input_references. Набор голосов по моделям в документации не
        // перечислен — только каталог API / ручной ID голоса.
        required ??= true;
        clone ??= _routerAiDocClone(lowerId);
      } else if (isPolza) {
        // Живая документация Polza, POST /v1/audio/speech: voice — Да.
        required ??= true;
      }
    }
    clone ??= false;

    final req = required == true
        ? AudioVoiceRequirement.required
        : required == false
            ? AudioVoiceRequirement.optional
            : AudioVoiceRequirement.unknown;

    final languages = _dedupe(_stringsFrom(
      _mediaValue(
        media,
        const <String>['language_codes', 'language_code', 'languages'],
      ),
    ));
    final languageDefault = _stringFrom(
      _mediaValue(media, const <String>['language_code_default']),
    );
    final formatDefaultRaw = _stringFrom(
      _mediaValue(media, const <String>['response_format_default']),
    ).toLowerCase();
    final formats = _formatsFor(id, media, isRouterAi: isRouterAi);
    final ttsPrice = _ttsPrice(media);
    return AudioVoiceCapabilities(
      modelId: id,
      voices: voices,
      requirement: req,
      supportsVoiceClone: clone,
      formats: formats,
      formatDefault:
          formats.contains(formatDefaultRaw) ? formatDefaultRaw : '',
      languages: languages,
      languageDefault:
          languages.contains(languageDefault) ? languageDefault : '',
      ttsPricePerMillionChars: ttsPrice.$1,
      ttsCurrency: ttsPrice.$2,
      docsUrl: isRouterAi
          ? 'https://routerai.ru/docs/guides/overview/multimodal/text-to-speech'
          : isPolza
              ? 'https://polza.ai/docs/api-reference/audio/speech'
              : '',
      providerId: isRouterAi
          ? 'routerai'
          : isPolza
              ? 'polza'
              : cidRaw,
    );
  }

  /// Параметры снимка запроса TTS: выбранный голос/формат/локальные
  /// ссылки на образец. Исполнитель читает ИХ, а не изменяемую глобальную
  /// сессию AudioSelectionStore. Base64 образца в снимок не попадает.
  Map<String, dynamic> requestParameters({
    String? voice,
    String? format,
    String? language,
    List<String> samplePaths = const <String>[],
  }) {
    final v = (voice ?? '').trim();
    final f = (format ?? '').trim().toLowerCase();
    // Формат — только из каталога/документации провайдера ([formats]).
    // Список пуст (Polza-модель без response_format в каталоге) —
    // поле response_format в запрос НЕ отправляется: придуманные
    // MP3/WAV давали тишину и шипение.
    final effectiveFormat = formats.contains(f)
        ? f
        : (formatDefault.isNotEmpty
            ? formatDefault
            : (formats.isNotEmpty ? formats.first : ''));
    // Язык — только значение из каталога; выбор вне списка (или
    // модель без language_code) поле не создаёт.
    final lang = (language ?? '').trim();
    final effectiveLanguage = languages.contains(lang)
        ? lang
        : (languages.contains('ru')
            ? 'ru'
            : (languageDefault.isNotEmpty ? languageDefault : ''));
    final paths = <String>[
      for (final p in samplePaths)
        if (p.trim().isNotEmpty) p.trim(),
    ];
    return <String, dynamic>{
      'voice_contract': requirement.name,
      if (providerId.isNotEmpty) 'audio_provider': providerId,
      if (v.isNotEmpty && paths.isEmpty) 'voice': v,
      if (effectiveFormat.isNotEmpty) 'response_format': effectiveFormat,
      if (effectiveLanguage.isNotEmpty) 'language_code': effectiveLanguage,
      // Цена за символы из каталога — снимок для честной оценки
      // стоимости после генерации, если провайдер не вернёт факт.
      if (ttsPricePerMillionChars != null)
        'tts_per_million_characters': ttsPricePerMillionChars,
      if (ttsPricePerMillionChars != null && ttsCurrency.isNotEmpty)
        'tts_currency': ttsCurrency,
      if (supportsVoiceClone) 'supports_voice_clone': true,
      if (paths.isNotEmpty) 'audio_sample_paths': paths,
    };
  }

  /// Кодирует локальный аудиообразец в input_audio-часть сообщения
  /// (сырой base64 + формат файла) БЕЗ зависимости от глобального флага
  /// ChatService.activeModelAcceptsAudioInput.
  static Future<Map<String, dynamic>?> inputAudioPartFromFile(
    String path,
  ) async {
    final p = path.trim();
    if (p.isEmpty) return null;
    final f = File(p);
    if (!await f.exists()) return null;
    final bytes = await f.readAsBytes();
    if (bytes.isEmpty) return null;
    return <String, dynamic>{
      'type': 'input_audio',
      'input_audio': <String, dynamic>{
        'data': base64Encode(bytes),
        'format': audioFormatFromPath(p),
      },
    };
  }

  /// Собирает content последнего пользовательского сообщения с
  /// образцом голоса. Используется и при отправке, и при повторе из
  /// снимка — кодирование не зависит от глобального флага активной
  /// модели. Нет читаемых образцов — возвращается исходный текст.
  static Future<dynamic> buildUserContentWithAudioSample(
    String text,
    List<String> samplePaths,
  ) async {
    final parts = <Map<String, dynamic>>[];
    if (text.isNotEmpty) {
      parts.add(<String, dynamic>{'type': 'text', 'text': text});
    }
    for (final path in samplePaths) {
      final part = await inputAudioPartFromFile(path);
      if (part != null) parts.add(part);
    }
    if (parts.isEmpty) return text;
    if (parts.length == 1 && parts.first['type'] == 'text') return text;
    return parts;
  }

  /// Формат аудиофайла по расширению (wav, mp3, m4a, ogg, flac, aac,
  /// webm). Расширение — локальный факт файла, не выдуманный пресет.
  static String audioFormatFromPath(String path) {
    final name = path.replaceAll('\\', '/').split('/').last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return 'wav';
    final ext = name.substring(dot + 1).trim().toLowerCase();
    if (ext.isEmpty) return 'wav';
    if (ext == 'mpeg') return 'mp3';
    if (ext == 'mp4') return 'm4a';
    return ext;
  }

  /// Форматы выходного аудио.
  ///
  /// L12-polza-tts-catalog: каталог (`response_formats` /
  /// `parameters.response_format.values`) — единственный источник
  /// для Polza и прочих провайдеров, значения сохраняются КАК ЕСТЬ
  /// (mp3/wav/flac/opus/pcm/aac — wav больше не превращается в pcm).
  /// Каталог формат не дал — список пуст, приложение формат не
  /// изобретает. Исключение — документированный контракт RouterAI:
  /// response_format mp3/pcm, Gemini TTS и heygen — только pcm.
  static List<String> _formatsFor(
    String modelId,
    Map<String, dynamic>? media, {
    bool isRouterAi = false,
  }) {
    final fromCatalog = _stringsFrom(
      _mediaValue(
        media,
        const <String>[
          'response_formats',
          'response_format',
          'supported_response_formats',
          'audio_formats',
        ],
      ),
    );
    if (fromCatalog.isNotEmpty) {
      final out = <String>[];
      for (final raw in fromCatalog) {
        final f = raw.trim().toLowerCase();
        if (f.isNotEmpty && !out.contains(f)) out.add(f);
      }
      if (out.isNotEmpty) return out;
    }
    if (!isRouterAi) return const <String>[];
    final l = modelId.toLowerCase();
    if (l.contains('heygen') ||
        ((l.contains('google') || l.contains('gemini')) &&
            l.contains('tts'))) {
      return const <String>['pcm'];
    }
    return const <String>['mp3', 'pcm'];
  }

  /// Цена за миллион символов и валюта: плоские ключи mediaParams
  /// (парсер Polza) либо сырые блоки цен каталога
  /// (`top_provider_pricing_raw` / `model_pricing_raw` /
  /// `pricing_raw`) — старый кэш каталога тоже читается.
  static (double?, String) _ttsPrice(Map<String, dynamic>? media) {
    if (media == null) return (null, '');
    final flat = _asDouble(media['tts_per_million_characters']);
    if (flat != null) {
      return (flat, _stringFrom(media['tts_currency']));
    }
    for (final key in const <String>[
      'top_provider_pricing_raw',
      'model_pricing_raw',
      'pricing_raw',
    ]) {
      final pricing = media[key];
      if (pricing is Map) {
        final price = _asDouble(pricing['tts_per_million_characters']);
        if (price != null) {
          return (price, _stringFrom(pricing['currency']));
        }
      }
    }
    return (null, '');
  }

  static double? _asDouble(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim().replaceAll(',', '.'));
    return null;
  }

  static String _stringFrom(Object? v) =>
      v is String ? v.trim() : (v == null ? '' : v.toString().trim());

  /// Документированная таблица клонирования RouterAI (раздел
  /// «Клонирование голоса по образцу»):
  ///  - да: bytedance-seed/seed-audio-1-0, fish-audio/s2.1-pro,
  ///    fish-audio/drama-3, heygen/heygen-voice-1 (и -turbo);
  ///  - нет: fish-audio/s2-pro, mistralai/voxtral-mini-tts-*,
  ///    elevenlabs/*, google/gemini-*-tts.
  static bool _routerAiDocClone(String lowerId) {
    if (lowerId.contains('fish-audio/s2-pro') &&
        !lowerId.contains('fish-audio/s2.1-pro')) {
      return false;
    }
    if (lowerId.contains('elevenlabs/')) return false;
    if (lowerId.contains('mistralai/voxtral-mini-tts-')) return false;
    if (lowerId.contains('google/gemini') && lowerId.contains('tts')) {
      return false;
    }
    return lowerId.contains('bytedance-seed/seed-audio-1-0') ||
        lowerId.contains('fish-audio/s2.1-pro') ||
        lowerId.contains('fish-audio/drama-3') ||
        lowerId.contains('heygen/heygen-voice-1');
  }

  static Object? _mediaValue(
    Map<String, dynamic>? media,
    List<String> keys,
  ) {
    if (media == null) return null;
    for (final k in keys) {
      final v = media[k];
      if (v != null) return v;
    }
    final nested = media['parameters'];
    if (nested is Map) {
      for (final k in keys) {
        final v = nested[k];
        if (v != null) return v;
      }
    }
    return null;
  }

  static bool? _asBool(Object? v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final s = v.trim().toLowerCase();
      if (s == 'true' || s == '1' || s == 'yes' || s == 'required') {
        return true;
      }
      if (s == 'false' || s == '0' || s == 'no' || s == 'optional') {
        return false;
      }
    }
    return null;
  }

  static List<String> _stringsFrom(Object? raw) {
    if (raw is List) {
      return <String>[
        for (final e in raw)
          if (e != null && e.toString().trim().isNotEmpty)
            e.toString().trim(),
      ];
    }
    if (raw is Map) {
      final values = raw['values'] ?? raw['enum'];
      if (values is List) return _stringsFrom(values);
      final labels = raw['value_labels'];
      if (labels is Map) {
        return <String>[
          for (final entry in labels.entries)
            if ((entry.value ?? entry.key).toString().trim().isNotEmpty)
              (entry.value ?? entry.key).toString().trim(),
        ];
      }
    }
    return const <String>[];
  }

  static List<String> _dedupe(List<String> input) {
    final out = <String>[];
    for (final item in input) {
      final s = item.trim();
      if (s.isNotEmpty && !out.contains(s)) out.add(s);
    }
    return out;
  }
}
