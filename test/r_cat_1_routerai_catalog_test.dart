// Copyright (c) 2026 Minkail. All rights reserved.

// R-CAT-1-catalog: парсинг каталога RouterAI (architecture
// input/output_modalities, max_image_references, image_pricing /
// video_pricing / pricing_units) и запрет выдуманных пресетов.
//
// Фикстуры — значения ЖИВОГО каталога
// GET https://routerai.ru/api/v1/models (проверены 2026-12-05, evidence
// п.8 аудита; supported_aspect_ratios recraft-v4-pro — дословно из живого
// ответа, 12 значений). Никакие значения не выдуманы.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../lib/core/catalog/catalog_entry.dart';
import '../lib/core/catalog/parsing/routerai_parser.dart';
import '../lib/core/generation/active_model_controller.dart';
import '../lib/core/models/active_model_capabilities.dart';
import '../lib/core/models/param_spec.dart';

/// supported_aspect_ratios recraft/recraft-v4-pro из живого каталога
/// (GET /api/v1/models, дословно; 12 значений).
const List<String> _liveRecraftAspectRatios = <String>[
  '1:1',
  '2:1',
  '1:2',
  '3:2',
  '2:3',
  '4:3',
  '3:4',
  '5:4',
  '4:5',
  '16:9',
  '9:16',
  'auto',
];

Map<String, dynamic> _llamaFixture() => <String, dynamic>{
      'id': 'meta-llama/llama-3.3-70b-instruct',
      'name': 'Meta: Llama 3.3 70B Instruct',
      'context_length': 131072,
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text'],
        'output_modalities': <String>['text'],
      },
      'pricing': <String, dynamic>{
        'prompt': 0.000010839166,
        'completion': 0.0000346853312,
      },
      'pricing_units': <String, dynamic>{
        'prompt': 'token',
        'completion': 'token',
      },
      'supported_parameters': <String>['max_tokens', 'temperature', 'tools'],
    };

Map<String, dynamic> _recraftFixture() => <String, dynamic>{
      'id': 'recraft/recraft-v4-pro',
      'name': 'Recraft: Recraft V4 Pro',
      'context_length': null,
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text', 'image'],
        'output_modalities': <String>['image'],
      },
      'pricing': <String, dynamic>{'image_output': 27.097915},
      'pricing_units': <String, dynamic>{'image_output': 'image'},
      'supported_parameters': <String>[
        'aspect_ratio', 'n', 'input_references',
      ],
      'supported_aspect_ratios': List<String>.of(_liveRecraftAspectRatios),
      'max_image_references': 1,
      'supported_image_sizes': null,
      'supported_qualities': null,
      'supported_output_formats': null,
      'max_image_count': 6,
      'supported_image_references': true,
      'image_seed': false,
      'supports_negative_prompt': false,
      'image_pricing': <Map<String, dynamic>>[
        <String, dynamic>{'unit': 'image', 'variant': null, 'price': 27.097915},
      ],
    };

Map<String, dynamic> _geminiImageFixture() => <String, dynamic>{
      'id': 'google/gemini-2.5-flash-image',
      'name': 'Google: Gemini 2.5 Flash Image',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['image', 'text'],
        'output_modalities': <String>['image', 'text'],
      },
      'max_image_references': 3,
      'pricing': <String, dynamic>{'image_output': 0.0032517498},
      'pricing_units': <String, dynamic>{'image_output': 'token'},
      'image_pricing': <Map<String, dynamic>>[
        <String, dynamic>{
          'unit': 'token',
          'variant': null,
          'price': 0.0032517498,
        },
      ],
    };

Map<String, dynamic> _seedanceFixture() => <String, dynamic>{
      'id': 'bytedance/seedance-2.0',
      'name': 'ByteDance: Seedance 2.0',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text', 'image', 'video', 'audio'],
        'output_modalities': <String>['video'],
      },
      'max_image_references': 9,
      // pricing_units из живого каталога: seconds — 'second' (не 'token'),
      // поэтому цены за токен НЕ масштабируются x1 000 000.
      'pricing_units': <String, dynamic>{'seconds': 'second'},
      'video_pricing': <Map<String, dynamic>>[
        <String, dynamic>{
          'unit': 'token',
          'variant': null,
          'resolution': null,
          'price': 0.00075874162,
        },
        <String, dynamic>{'resolution': '1080p', 'price': 0.000834615782},
      ],
    };

Map<String, dynamic> _grokTtsFixture() => <String, dynamic>{
      'id': 'x-ai/grok-voice-tts-1.0',
      'name': 'xAI: Grok Voice TTS 1.0',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text'],
        'output_modalities': <String>['speech'],
      },
    };

Map<String, dynamic> _voxtralFixture() => <String, dynamic>{
      'id': 'mistralai/voxtral-mini-transcribe-3-0',
      'name': 'Mistral: Voxtral Mini Transcribe 3',
      'context_length': 65536,
      'architecture': <String, dynamic>{
        'input_modalities': <String>['audio'],
        'output_modalities': <String>['transcription'],
      },
      'pricing': <String, dynamic>{
        'prompt': 0.006322843220278,
        'seconds': 0.006322843220278,
        'completion': 0.0,
      },
      'pricing_units': <String, dynamic>{
        'prompt': 'token',
        'seconds': 'second',
        'completion': 'token',
      },
    };

List<Map<String, dynamic>> _liveFixtures() => <Map<String, dynamic>>[
      _llamaFixture(),
      _recraftFixture(),
      _geminiImageFixture(),
      _seedanceFixture(),
      _grokTtsFixture(),
      _voxtralFixture(),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('R-CAT-1-T-TYPES: типы и цены из живого каталога RouterAI', () {
    test('типы выводятся из architecture.output_modalities, валюта RUB',
        () {
      final body = jsonEncode(<String, dynamic>{
        'data': _liveFixtures(),
      });
      final entries =
          RouterAiParser.parseCatalogResponse(body, 'routerai');
      expect(entries.length, 6, reason: 'все 6 живых записей разобраны');
      final byId = <String, CatalogEntry>{
        for (final e in entries) e.id: e,
      };

      // Текстовая модель: тип 'chat', цены в рублях (в каталоге поля
      // currency нет — дефолт 'RUB'), цена за один токен масштабируется
      // x1 000 000 (pricing_units.prompt == 'token').
      final llama = byId['meta-llama/llama-3.3-70b-instruct']!;
      expect(llama.type, 'chat');
      expect(llama.typeSource, CatalogTypeSources.catalog);
      expect(llama.currency, 'RUB');
      expect(llama.priceIn, closeTo(10.839166, 0.00001));
      expect(llama.priceOut, closeTo(34.6853312, 0.00001));
      expect(llama.modalities, <String>['text']);

      // Синхронная image-модель: тип 'image', лимит референсов из
      // max_image_references, пропорции из supported_aspect_ratios,
      // разрешения и качества НЕ выдуманы (supported_image_sizes /
      // supported_qualities == null -> пустые списки).
      final recraft = byId['recraft/recraft-v4-pro']!;
      expect(recraft.type, 'image');
      expect(recraft.maxReferenceImages, 1);
      expect(recraft.aspectRatios, _liveRecraftAspectRatios);
      expect(recraft.resolutions, isEmpty);
      expect(recraft.qualities, isEmpty);
      // Базовый вариант variant == null сохранён под ключом 'default'
      // (раньше запись отбрасывалась и карта оставалась пустой).
      final pricingVariants = recraft.mediaParams['pricing_variants'];
      expect(pricingVariants, isA<Map>());
      expect((pricingVariants as Map)['default'], 27.097915);
      expect(recraft.mediaParams['max_image_references'], 1);

      // Диалоговая модель с выходом-изображением: тип 'chat', Vision
      // работает (input_modalities содержит 'image'), флаг
      // chat_image_output выставлен.
      final gemini = byId['google/gemini-2.5-flash-image']!;
      expect(gemini.type, 'chat');
      expect(gemini.typeSource, CatalogTypeSources.catalog);
      expect(gemini.modalities, contains('image'));
      expect(gemini.mediaParams['chat_image_output'], isTrue);
      expect(gemini.maxReferenceImages, 3);

      // Видео-модель: тип 'video'.
      final seedance = byId['bytedance/seedance-2.0']!;
      expect(seedance.type, 'video');
      expect(seedance.maxReferenceImages, 9);
      // Сырые блоки цен сохранены (условия тиров не потеряны).
      final videoPricingRaw = seedance.mediaParams['video_pricing_raw'];
      expect(videoPricingRaw, isA<List>());
      expect((videoPricingRaw as List).length, 2);
      expect(
        (seedance.mediaParams['pricing_units'] as Map)['seconds'],
        'second',
      );

      // Озвучка и распознавание: типы 'tts' / 'stt' как есть.
      expect(byId['x-ai/grok-voice-tts-1.0']!.type, 'tts');
      expect(
        byId['mistralai/voxtral-mini-transcribe-3-0']!.type,
        'stt',
      );
    });

    test('неизвестные модальности не превращаются в выдуманный тип', () {
      final entry = RouterAiParser.parseEntry(
        <String, dynamic>{
          'id': 'baseten/joey-1',
          'architecture': <String, dynamic>{
            'input_modalities': <String>['text', 'image'],
            'output_modalities': <String>['decisions'],
          },
        },
        'routerai',
      )!;
      expect(entry.type, '', reason: "выход 'decisions' не маппится");
      expect(entry.typeSource, CatalogTypeSources.unknown);
      expect(entry.modalities, <String>['text', 'image']);
    });
  });

  group('R-CAT-1-T-PANEL: чипы панели recraft-v4-pro — только каталог', () {
    test('пропорции из каталога, скрепка 1 референс, дефолтов нет', () {
      final entry = RouterAiParser.parseEntry(
        Map<String, dynamic>.from(_recraftFixture()),
        'routerai',
      )!;

      // Панель показывает ТОЛЬКО каталоговые чипы пропорций.
      expect(entry.aspectRatios, _liveRecraftAspectRatios);
      // supported_image_sizes и supported_qualities == null в живом
      // каталоге -> чипы разрешения и качества НЕ показываются
      // (никаких выдуманных дефолтов вроде '720p'/'1080p').
      expect(entry.resolutions, isEmpty);
      expect(entry.qualities, isEmpty);
      // Скрепка референсов: лимит 1 из max_image_references.
      expect(entry.maxReferenceImages, 1);

      // Даже резервный путь (defaultMediaParams) не может подменить
      // каталоговый набор: пропорции сохраняются, выдуманные
      // разрешения/качества не появляются.
      final catalogParams = ModelParameters(
        type: 'image',
        aspectRatios: List<String>.of(entry.aspectRatios),
        durations: null,
        resolutions: List<String>.of(entry.resolutions),
        sizes: const <String>[],
        qualities: List<String>.of(entry.qualities),
        constraints: const <String>[],
        confidence: 'connection',
        isUserDefined: false,
      );
      final guarded = ActiveModelController.defaultMediaParams(
        ActiveModelKind.image,
        'recraft/recraft-v4-pro',
        catalogParams,
      );
      expect(guarded.aspectRatios, _liveRecraftAspectRatios);
      expect(guarded.resolutions, isEmpty);
      expect(guarded.qualities, isEmpty);
    });
  });

  group('R-CAT-1-T-CACHE: новые поля переживают дисковый кэш', () {
    test('сериализация toJson/fromJson сохраняет тип, модальности, цены',
        () {
      final recraft = RouterAiParser.parseEntry(
        Map<String, dynamic>.from(_recraftFixture()),
        'routerai',
      )!;
      final restored = CatalogEntry.fromJson(
        jsonDecode(jsonEncode(recraft.toJson())) as Map<dynamic, dynamic>,
      );
      expect(restored.type, 'image');
      expect(restored.typeSource, CatalogTypeSources.catalog);
      expect(restored.maxReferenceImages, 1);
      expect(restored.modalities, <String>['text', 'image']);
      expect(restored.aspectRatios, _liveRecraftAspectRatios);
      expect(
        (restored.mediaParams['pricing_variants'] as Map)['default'],
        27.097915,
      );
      expect(
        (restored.mediaParams['pricing_raw'] as Map)['image_output'],
        27.097915,
      );
      expect(
        (restored.mediaParams['pricing_units'] as Map)['image_output'],
        'image',
      );
      expect(restored.mediaParams['image_pricing_raw'], isA<List>());

      // Диалоговая image-модель: тип 'chat' из architecture переживает
      // сериализацию вместе с typeSource=catalog (rawType == type).
      final gemini = RouterAiParser.parseEntry(
        Map<String, dynamic>.from(_geminiImageFixture()),
        'routerai',
      )!;
      final geminiRestored = CatalogEntry.fromJson(
        jsonDecode(jsonEncode(gemini.toJson())) as Map<dynamic, dynamic>,
      );
      expect(geminiRestored.type, 'chat');
      expect(geminiRestored.typeSource, CatalogTypeSources.catalog);
      expect(geminiRestored.mediaParams['chat_image_output'], isTrue);
    });
  });
}
