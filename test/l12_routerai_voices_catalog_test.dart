// Copyright (c) 2026 Minkail. All rights reserved.

// L12-routerai-voices-catalog: голоса TTS RouterAI из каталога
// supported_tts_voices (добавлен провайдером 2026-12-18), а не со
// страницы модели. Страница (L11) и ручной ввод остаются запасными
// путями только для supported_tts_voices: null.
//
// Приёмка:
//  - список в каталоге → mediaParams['voices'] и чипсы caps.voices в
//    порядке каталога, без сортировки и выдуманных значений;
//  - supported_tts_voices: null → голосов в записи нет, caps.voices
//    пуст (композер уходит в запасной путь, тупика нет);
//  - пустой массив не ломает разбор и не даёт голосов;
//  - дубли и пустые строки из каталога не попадают в чипсы дважды.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import '../lib/core/catalog/catalog_entry.dart';
import '../lib/core/catalog/parsing/routerai_parser.dart';
import '../lib/core/generation/audio_voice_capabilities.dart';

CatalogEntry _entryFromCatalogJson(Map<String, dynamic> model) {
  final entries = RouterAiParser.parseCatalogResponse(
    jsonEncode(<String, dynamic>{'data': <Map<String, dynamic>>[model]}),
    'routerai',
  );
  expect(entries, hasLength(1));
  return entries.single;
}

Map<String, dynamic> _ttsModel(Map<String, dynamic> extra) =>
    <String, dynamic>{
      'id': 'test/tts-voices',
      'architecture': <String, dynamic>{
        'input_modalities': <String>['text'],
        'output_modalities': <String>['speech'],
      },
      ...extra,
    };

void main() {
  test('L12-VOICES-T-LIST: supported_tts_voices даёт голоса в порядке '
      'каталога', () {
    final entry = _entryFromCatalogJson(_ttsModel(<String, dynamic>{
      'supported_tts_voices': <String>['george', 'sarah'],
    }));
    expect(entry.type, 'tts');
    expect(entry.mediaParams['voices'], <String>['george', 'sarah']);

    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.voices, <String>['george', 'sarah']);
  });

  test('L12-VOICES-T-NULL: supported_tts_voices null — голосов нет, '
      'запасной путь не заблокирован', () {
    final entry = _entryFromCatalogJson(_ttsModel(<String, dynamic>{
      'supported_tts_voices': null,
    }));
    expect(entry.type, 'tts');
    expect(entry.mediaParams.containsKey('voices'), isFalse);

    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.voices, isEmpty);
  });

  test('L12-VOICES-T-EMPTY: пустой массив не ломает разбор', () {
    final entry = _entryFromCatalogJson(_ttsModel(<String, dynamic>{
      'supported_tts_voices': <String>[],
    }));
    expect(entry.mediaParams.containsKey('voices'), isFalse);

    final caps = AudioVoiceCapabilities.resolve(
      entry: entry,
      connectionId: 'routerai',
      modelId: entry.id,
    );
    expect(caps.voices, isEmpty);
  });

  test('L12-VOICES-T-DEDUPE: дубли и пустые строки не повторяются в '
      'голосах', () {
    final entry = _entryFromCatalogJson(_ttsModel(<String, dynamic>{
      'supported_tts_voices': <String>['eve', '', 'eve', 'ara'],
    }));
    expect(entry.mediaParams['voices'], <String>['eve', 'ara']);
  });
}
