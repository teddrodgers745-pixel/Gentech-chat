// Copyright (c) 2026 Minkail. All rights reserved.

// P0: (1) защита истории чатов от перезаписи при повреждённом JSON
// (ChatStore + Storage.getChats/setChats), (2) парсер тарифов
// RouterAI по контракту pricing_units без угадывания по величине.
//
// Значения цен — живой каталог GET https://routerai.ru/api/v1/models
// 2026-12-30: whisper-1 prompt 0.01067053 token, gpt-5.5-pro
// completion 0.0230483448 token, recraft-v4-pro image_output за
// image, flux.2-pro image_pricing за megapixel, lyria request.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_common_ffi.dart';

import '../lib/app_state.dart';
import '../lib/core/history/history_db.dart';
import '../lib/core/catalog/parsing/routerai_parser.dart';
import '../lib/core/storage.dart';
import '../lib/models/chat.dart';

Map<String, dynamic> _chatJson(String id, String title) =>
    <String, dynamic>{
      'id': id,
      'title': title,
      'updatedAt': '2026-12-01T10:00:00.000',
      'createdAt': '2026-12-01T09:00:00.000',
      'messages': <dynamic>[],
    };

Future<SharedPreferences> _prefs(Map<String, Object> values) async {
  SharedPreferences.setMockInitialValues(values);
  ChatHistoryGuard.markOk();
  return SharedPreferences.getInstance();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // SQLite-история: ChatStore в тестах работает с временной базой
  // через FFI-реализацию sqflite_common (платформенного канала нет).
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  var dbSeq = 0;
  ChatStore testStore() {
    dbSeq++;
    final dir =
        Directory.systemTemp.createTempSync('gentech_p0_$dbSeq');
    return ChatStore(
      historyDb: HistoryDb(path: '${dir.path}/history.db'),
    );
  }

  group('P0-T-HISTORY: повреждённая история не перезаписывается', () {
    test('битый JSON: бэкап, блокировка записи, новые чаты не затирают',
        () async {
      const broken = '[{"id":"c1","title":"Важный"'; // обрезанный JSON
      final p = await _prefs(<String, Object>{
        'chats': broken,
        'currentChat': 'c1',
      });
      final store = testStore();
      await store.load();

      expect(store.historyRecoveryNeeded, isTrue);
      expect(store.chats, isEmpty);
      expect(store.salvagedChats, isEmpty);
      // Исходная строка сохранена в резервный ключ как есть.
      expect(p.getString(ChatHistoryGuard.backupKey), broken);
      expect(p.getString('chats'), broken);

      // Новый чат + сохранение НЕ затирают исходные данные.
      store.createChat();
      await store.save();
      expect(p.getString('chats'), broken,
          reason: 'до решения пользователя запись заблокирована');
      expect(p.getString('currentChat'), 'c1',
          reason: 'указатель текущего чата тоже не перезаписан');

      // Решение «начать заново»: блокировка снята, новый чат записан
      // в SQLite, исходная строка и резервная копия не тронуты.
      await store.discardCorruptHistory();
      expect(store.historyRecoveryNeeded, isFalse);
      expect(store.usingSqlite, isTrue);
      expect(store.chats.length, 1);
      expect(p.getString('chats'), broken,
          reason: 'исходный JSON в этом срезе не удаляется');
      expect(p.getString(ChatHistoryGuard.backupKey), broken);
    });

    test('частичный JSON: читаемые чаты восстанавливаются по решению',
        () async {
      final raw = jsonEncode(<dynamic>[
        _chatJson('c1', 'Целый чат'),
        <String, dynamic>{'title': 'Без id — битая запись'},
        _chatJson('c2', 'Второй целый'),
        'не объект',
      ]);
      final p = await _prefs(<String, Object>{'chats': raw});
      final store = testStore();
      await store.load();

      expect(store.historyRecoveryNeeded, isTrue);
      // Частичный список в основную историю сам не попал.
      expect(store.chats, isEmpty);
      expect(
        store.salvagedChats.map((c) => c.id),
        <String>['c1', 'c2'],
      );
      expect(p.getString(ChatHistoryGuard.backupKey), raw);

      // Новый чат в режиме восстановления не теряется при восстановлении.
      final fresh = store.createChat();
      await store.restoreSalvagedHistory();
      expect(store.historyRecoveryNeeded, isFalse);
      expect(
        store.chats.map((c) => c.id).toSet(),
        <String>{'c1', 'c2', fresh.id},
      );
      expect(store.usingSqlite, isTrue);
      expect(p.getString('chats'), raw,
          reason: 'исходный JSON не переписывается после миграции');
      expect(p.getString(ChatHistoryGuard.backupKey), raw,
          reason: 'резервная копия не удаляется после восстановления');
    });

    test('нормальная история: как раньше, без режима восстановления',
        () async {
      final raw = jsonEncode(<dynamic>[
        _chatJson('c1', 'Первый'),
        _chatJson('c2', 'Второй'),
      ]);
      final p = await _prefs(<String, Object>{
        'chats': raw,
        'currentChat': 'c2',
      });
      final store = testStore();
      await store.load();

      expect(store.historyRecoveryNeeded, isFalse);
      expect(store.chats.map((c) => c.id).toSet(), <String>{'c1', 'c2'});
      expect(store.current?.id, 'c2');
      expect(p.getString(ChatHistoryGuard.backupKey), isNull);

      expect(store.usingSqlite, isTrue,
          reason: 'нормальная история мигрирует в SQLite');
      store.createChat();
      await store.save();
      expect(store.chats.length, 3);
      expect(p.getString('chats'), raw,
          reason: 'исходный JSON остаётся снимком до миграции');
    });

    test('первый запуск без ключа chats: пусто, запись разрешена',
        () async {
      final p = await _prefs(<String, Object>{});
      final store = testStore();
      await store.load();
      expect(store.historyRecoveryNeeded, isFalse);
      expect(store.chats, isEmpty);
      expect(store.usingSqlite, isTrue);
      store.createChat();
      await store.save();
      expect(store.chats, hasLength(1));
      expect(p.getString('chats'), isNull,
          reason: 'новая история пишется в SQLite, не в JSON');
    });

    test('Storage: второй путь чтения/записи под тем же guard', () async {
      const broken = 'не json вообще';
      final p = await _prefs(<String, Object>{'chats': broken});
      await storage.init();

      final chats = await storage.getChats();
      expect(chats, isEmpty);
      expect(ChatHistoryGuard.recoveryNeeded, isTrue);
      expect(p.getString(ChatHistoryGuard.backupKey), broken);

      final written = await storage.setChats(<Chat>[Chat(id: 'new')]);
      expect(written, isFalse, reason: 'запись заблокирована');
      expect(p.getString('chats'), broken);
      ChatHistoryGuard.markOk();
    });

    test('Storage: частичный JSON отдаёт читаемые, запись заблокирована',
        () async {
      final raw = jsonEncode(<dynamic>[
        _chatJson('c1', 'Целый'),
        42,
      ]);
      final p = await _prefs(<String, Object>{'chats': raw});
      await storage.init();

      final chats = await storage.getChats();
      expect(chats.map((c) => c.id), <String>['c1']);
      expect(await storage.setChats(chats), isFalse);
      expect(p.getString('chats'), raw,
          reason: 'частичный список не записан поверх исходного');
      ChatHistoryGuard.markOk();
    });
  });

  group('P0-T-ROUTERAI-PRICE: масштаб по единице, не по величине', () {
    Map<String, dynamic> entry(
      Map<String, dynamic> pricing,
      Map<String, dynamic>? units, {
      Map<String, dynamic> extra = const <String, dynamic>{},
    }) =>
        <String, dynamic>{
          'id': 'vendor/model',
          'architecture': <String, dynamic>{
            'input_modalities': <String>['text'],
            'output_modalities': <String>['text'],
          },
          'pricing': pricing,
          if (units != null) 'pricing_units': units,
          ...extra,
        };

    test('граница 0,01: token масштабируется при любой величине', () {
      // Живые значения: whisper-1 prompt и gpt-5.5-pro completion —
      // обе >= 0,01 и обе за токен; эвристика v < 0,01 их не трогала.
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{
            'prompt': 0.01067053,
            'completion': 0.0230483448,
          },
          <String, dynamic>{'prompt': 'token', 'completion': 'token'},
        ),
        'routerai',
      )!;
      expect(e.priceIn, closeTo(10670.53, 0.001));
      expect(e.priceOut, closeTo(23048.3448, 0.001));
      expect(e.currency, 'RUB');
    });

    test('ровно 0,01 и больше: тоже за токен, если единица token', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{'prompt': 0.01, 'completion': 0.5},
          <String, dynamic>{'prompt': 'token', 'completion': 'token'},
        ),
        'routerai',
      )!;
      expect(e.priceIn, closeTo(10000, 0.001));
      expect(e.priceOut, closeTo(500000, 0.001));
    });

    test('вход и выход независимы: разные единицы по сторонам', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{'prompt': 0.000001, 'completion': 2.5},
          <String, dynamic>{'prompt': 'token', 'completion': 'second'},
        ),
        'routerai',
      )!;
      expect(e.priceIn, closeTo(1, 0.000001));
      // Цена за секунду НЕ кладётся в цену за миллион токенов.
      expect(e.priceOut, isNull);
      final byUnit =
          e.mediaParams['pricing_by_unit'] as Map<String, dynamic>;
      expect((byUnit['completion'] as Map)['price'], 2.5);
      expect((byUnit['completion'] as Map)['unit'], 'second');
      expect((byUnit['prompt'] as Map)['unit'], 'token');
    });

    test('без pricing_units масштаб не угадывается', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{
            'prompt': 0.0000015,
            'completion': 0.000002,
          },
          null,
        ),
        'routerai',
      )!;
      expect(e.priceIn, isNull);
      expect(e.priceOut, isNull);
      expect(e.mediaPrice, isNull);
      expect(e.priceSource, isNull);
    });

    test('картинка: image_output за image — mediaPrice, не токены', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{'image_output': 26.676325},
          <String, dynamic>{'image_output': 'image'},
        ),
        'routerai',
      )!;
      expect(e.priceIn, isNull);
      expect(e.priceOut, isNull);
      expect(e.mediaPrice, 26.676325);
      expect(e.pricingUnit, 'image');
      expect(e.currency, 'RUB');
      expect(e.priceSource, isNotNull);
    });

    test('мегапиксель: базовый вариант image_pricing flux.2-pro', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{
            'prompt': 0.0,
            'completion': 0.0,
            'image_output': 0.000781532958984375,
          },
          <String, dynamic>{
            'prompt': 'token',
            'completion': 'token',
            'image_output': 'token',
          },
          extra: <String, dynamic>{
            'image_pricing': <Map<String, dynamic>>[
              <String, dynamic>{
                'unit': 'megapixel',
                'variant': null,
                'price': 3.201159,
              },
            ],
          },
        ),
        'routerai',
      )!;
      expect(e.mediaPrice, 3.201159);
      expect(e.pricingUnit, 'megapixel');
      // Единица варианта не потеряна рядом с ценой варианта.
      final units =
          e.mediaParams['pricing_variant_units'] as Map<String, dynamic>;
      expect(units['default'], 'megapixel');
      final variants =
          e.mediaParams['pricing_variants'] as Map<String, dynamic>;
      expect(variants['default'], 3.201159);
    });

    test('секунда и запрос: каждая единица как есть', () {
      final video = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{
            'prompt': 0.0,
            'seconds': 2.9877484,
            'completion': 0.0,
          },
          <String, dynamic>{
            'prompt': 'token',
            'seconds': 'second',
            'completion': 'token',
          },
        ),
        'routerai',
      )!;
      expect(video.mediaPrice, 2.9877484);
      expect(video.pricingUnit, 'second');

      final music = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{
            'prompt': 0.0,
            'request': 10.67053,
            'completion': 0.0,
          },
          <String, dynamic>{
            'prompt': 'token',
            'request': 'request',
            'completion': 'token',
          },
        ),
        'routerai',
      )!;
      expect(music.mediaPrice, 10.67053);
      expect(music.pricingUnit, 'request');
    });

    test('два медиа-тарифа: mediaPrice не выбирается наугад', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{'seconds': 1.5, 'request': 30.0},
          <String, dynamic>{'seconds': 'second', 'request': 'request'},
        ),
        'routerai',
      )!;
      expect(e.mediaPrice, isNull);
      expect(e.pricingUnit, isNull);
      final byUnit =
          e.mediaParams['pricing_by_unit'] as Map<String, dynamic>;
      expect((byUnit['seconds'] as Map)['unit'], 'second');
      expect((byUnit['request'] as Map)['price'], 30.0);
    });

    test('per_million одна сторона + token другая — обе заполнены', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{
            'prompt_per_million': 11.74,
            'completion': 0.000002,
          },
          <String, dynamic>{'completion': 'token'},
        ),
        'routerai',
      )!;
      expect(e.priceIn, 11.74);
      expect(e.priceOut, closeTo(2, 0.000001));
    });

    test('ноль за токен — честный ноль, не null и не масштаб', () {
      final e = RouterAiParser.parseEntry(
        entry(
          <String, dynamic>{'prompt': 0.0, 'completion': 0.0},
          <String, dynamic>{'prompt': 'token', 'completion': 'token'},
        ),
        'routerai',
      )!;
      expect(e.priceIn, 0);
      expect(e.priceOut, 0);
    });
  });
}
