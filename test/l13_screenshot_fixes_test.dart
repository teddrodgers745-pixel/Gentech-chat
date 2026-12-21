// L13: исправления по скриншотам живого теста #933 (2026-12-22).
//  - стоимость RouterAI: total_cost в конверте data.*, строкой,
//    вложенно — раньше признавалась только плоская числовая форма,
//    повторы GET бессильны против формы ответа;
//  - предупреждение о русском только по language_code без ru,
//    локали голосов (MAI en-US/...) — unknown;
//  - дефолтный голос каталога читается в capabilities.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../lib/core/catalog/catalog_entry.dart';
import '../lib/core/generation/audio_executors.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';

void main() {
  group('L13-COST-SHAPES: формы total_cost RouterAI', () {
    Future<double?> costOf(String body) async {
      final client = MockClient((req) async {
        expect(req.url.path, endsWith('/generation'));
        expect(req.url.queryParameters['id'], 'g1');
        return http.Response(body, 200,
            headers: {'content-type': 'application/json'});
      });
      final cost = await AudioSpeechExecutor.fetchGenerationCost(
        baseUrl: 'https://routerai.ru/api/v1',
        apiKey: 'sk-test',
        generationId: 'g1',
        client: client,
      );
      return cost?.cost;
    }

    test('плоская числовая форма', () async {
      expect(await costOf('{"total_cost": 0.42}'), 0.42);
    });
    test('конверт data.* как у /credits и /key', () async {
      expect(await costOf('{"data": {"total_cost": 0.42}}'), 0.42);
    });
    test('строковое число с точкой и запятой', () async {
      expect(await costOf('{"data": {"total_cost": "0.42"}}'), 0.42);
      expect(await costOf('{"total_cost": "0,42"}'), 0.42);
    });
    test('вложенно data.usage.total_cost', () async {
      expect(
          await costOf('{"data": {"usage": {"total_cost": 1.5}}}'), 1.5);
    });
    test('null/отсутствие — честно неизвестно', () async {
      expect(await costOf('{"data": {"total_cost": null}}'), isNull);
      expect(await costOf('{"data": {}}'), isNull);
    });
    test('отрицательная сумма не принимается', () async {
      expect(await costOf('{"data": {"total_cost": -1}}'), isNull);
    });
  });

  group('L13-RUSSIAN: предупреждение только по language_code', () {
    test('MAI: локали голосов без ru — unknown, не unsupported', () {
      const caps = AudioVoiceCapabilities(
        voices: [
          'en-US-Harper:MAI-Voice-2',
          'es-MX-Valeria:MAI-Voice-2',
        ],
      );
      expect(caps.russianSupport, AudioRussianSupport.unknown);
    });
    test('language_code без ru — unsupported', () {
      const caps = AudioVoiceCapabilities(languages: ['en', 'de']);
      expect(caps.russianSupport, AudioRussianSupport.unsupported);
    });
    test('language_code с ru — supported', () {
      const caps = AudioVoiceCapabilities(languages: ['ru', 'en']);
      expect(caps.russianSupport, AudioRussianSupport.supported);
    });
    test('только auto — unknown', () {
      const caps = AudioVoiceCapabilities(languages: ['auto']);
      expect(caps.russianSupport, AudioRussianSupport.unknown);
    });
  });

  test('L13-VOICE-DEFAULT: дефолт каталога попадает в capabilities', () {
    final caps = AudioVoiceCapabilities.resolve(
      entry: const CatalogEntry(
        connectionId: 'polza',
        id: 'google/gemini-3.8-flash-tts',
        name: 'Gemini TTS',
        type: 'tts',
        mediaParams: {
          'voices': ['Zephyr', 'Puck'],
          'voice_default': 'Zephyr',
        },
      ),
      connectionId: 'polza',
    );
    expect(caps.voiceDefault, 'Zephyr');
  });

  test('json sanity', () {
    expect(jsonDecode('{"a":1}'), isA<Map>());
    expect(Platform.operatingSystem, isNotEmpty);
  });
}
