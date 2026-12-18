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
  final List<String> formats;
  final String docsUrl;
  final String providerId;

  const AudioVoiceCapabilities({
    this.modelId = '',
    this.voices = const <String>[],
    this.requirement = AudioVoiceRequirement.unknown,
    this.supportsVoiceClone = false,
    this.formats = const <String>['mp3', 'pcm'],
    this.docsUrl = '',
    this.providerId = '',
  });

  bool get requiresVoice => requirement == AudioVoiceRequirement.required;
  bool get voiceOptional => requirement == AudioVoiceRequirement.optional;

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

    return AudioVoiceCapabilities(
      modelId: id,
      voices: voices,
      requirement: req,
      supportsVoiceClone: clone,
      formats: _formatsFor(id, media),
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
    List<String> samplePaths = const <String>[],
  }) {
    final v = (voice ?? '').trim();
    final f = (format ?? '').trim().toLowerCase();
    final effectiveFormat =
        f.isNotEmpty ? f : (formats.isNotEmpty ? formats.first : 'mp3');
    final paths = <String>[
      for (final p in samplePaths)
        if (p.trim().isNotEmpty) p.trim(),
    ];
    return <String, dynamic>{
      'voice_contract': requirement.name,
      if (v.isNotEmpty && paths.isEmpty) 'voice': v,
      if (effectiveFormat.isNotEmpty) 'response_format': effectiveFormat,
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

  /// Форматы, которые реально поддерживает приложение для этой модели:
  /// каталог (`response_formats`) приоритетен, затем документация
  /// провайдера/модели (Gemini TTS и heygen — только pcm).
  static List<String> _formatsFor(
    String modelId,
    Map<String, dynamic>? media,
  ) {
    final fromCatalog = _stringsFrom(
      _mediaValue(
        media,
        const <String>[
          'response_formats',
          'supported_response_formats',
          'audio_formats',
        ],
      ),
    );
    if (fromCatalog.isNotEmpty) {
      final out = <String>[];
      for (final raw in fromCatalog) {
        final f = raw.trim().toLowerCase();
        final app = f == 'wav' ? 'pcm' : f;
        if ((app == 'mp3' || app == 'pcm') && !out.contains(app)) {
          out.add(app);
        }
      }
      if (out.isNotEmpty) return out;
    }
    final l = modelId.toLowerCase();
    if (l.contains('heygen') ||
        ((l.contains('google') || l.contains('gemini')) &&
            l.contains('tts'))) {
      return const <String>['pcm'];
    }
    return const <String>['mp3', 'pcm'];
  }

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
