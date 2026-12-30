// Copyright (c) 2026 Minkail. All rights reserved.

import 'chat_message.dart';

class Chat {
  final String id;
  String title;
  DateTime updatedAt;
  final DateTime createdAt;
  final List<ChatMessage> messages;

  /// L6a-perchat-model-restore: модель, с которой в этом чате шла
  /// последняя генерация. '' — чат создан до появления поля (миграция)
  /// либо ещё не использовался: при открытии такого чата активная
  /// модель НЕ меняется (текущая глобальная модель сохраняется), а на
  /// сам чат фиксируется текущая активная модель при его активации.
  String modelId;

  /// L49-B8: подключение и провайдер модели чата. Одна строка
  /// модели у двух провайдеров — разные модели: восстановление
  /// чата не подставляет модель в чужое подключение молча.
  /// '' — старый чат без идентичности (миграция).
  String modelConnectionId;
  String modelProviderId;

  /// Суммарная стоимость генераций в этом чате, в рублях: прибавляются
  /// только известные рублёвые списания (cost_rub либо явно RUB), суммы
  /// неизвестной валюты не переводятся наугад. Прибавляется при
  /// завершении генерации ответа, сохраняется вместе с чатом.
  double totalCost;

  /// Финансовый журнал: исторический итог чата до перехода на
  /// журнал (нано-рубли, снимок totalCost на дату перехода) и сумма
  /// операций журнала по этому чату. Не сериализуются: источник —
  /// таблицы finance_baseline/finance_entries, сюда подгружаются
  /// ChatStore.refreshFinanceTotals. null baseline — журнал ещё не
  /// инициализировался, интерфейс показывает прежний totalCost.
  /// После перехода totalCost больше не растёт: новые списания
  /// живут только в журнале, параллельного накопления нет.
  int? financeBaselineNano;
  int financeLedgerNano = 0;
  bool financeHasUnknown = false;

  /// Итог чата для интерфейса в нано-рублях: исторический снимок +
  /// журнал. null — журнал не готов, показывать totalCost.
  int? get financeTotalNano => financeBaselineNano == null
      ? null
      : financeBaselineNano! + financeLedgerNano;

  /// SQLite-история: поля записи чата, неизвестные этой версии
  /// приложения (будущие поля формата). Хранятся как есть и
  /// возвращаются в [toJson]/payload_json без потерь при круге
  /// запись-чтение; известные поля всегда выигрывают у одноимённых.
  final Map<String, dynamic> unknownFields;

  /// SQLite-история: сообщения этого чата уже загружены в память.
  /// При старте загружаются метаданные всех чатов и сообщения
  /// только открытого; остальные подгружаются при открытии
  /// (ChatStore.ensureChatLoaded) и перед операциями, которым
  /// нужна вся история. Пока false, [messages] пуст, а реальное
  /// количество — в [storedMessageCount]; сохранять такой чат
  /// «как есть» нельзя (ChatStore это учитывает и не трогает
  /// сообщения незагруженных чатов).
  bool messagesLoaded;

  /// Количество сообщений в хранилище для незагруженного чата.
  int storedMessageCount;

  /// Вид чата для списка истории ('text'|'image'|'video'|'audio'),
  /// вычисленный при сохранении по модели и частям сообщений.
  /// Нужен drawer-у, пока сообщения чата не загружены; '' — не
  /// вычислялся (старая запись), вид определяется по модели.
  String storedKind;

  Chat({
    required this.id,
    this.title = 'Новый чат',
    DateTime? updatedAt,
    DateTime? createdAt,
    List<ChatMessage>? messages,
    this.modelId = '',
    this.modelConnectionId = '',
    this.modelProviderId = '',
    this.totalCost = 0,
    Map<String, dynamic>? unknownFields,
    this.messagesLoaded = true,
    this.storedMessageCount = 0,
    this.storedKind = '',
  })  : updatedAt = updatedAt ?? DateTime.now(),
        createdAt = createdAt ?? DateTime.now(),
        messages = messages ?? [],
        unknownFields = unknownFields ?? <String, dynamic>{};

  /// Количество сообщений для UI: загруженные — по списку,
  /// незагруженные — по счётчику хранилища.
  int get messageCount =>
      messagesLoaded ? messages.length : storedMessageCount;

  static const Set<String> knownJsonKeys = <String>{
    'id',
    'title',
    'updatedAt',
    'createdAt',
    'modelId',
    'modelConnectionId',
    'modelProviderId',
    'totalCost',
    'messages',
  };

  Map<String, dynamic> toJson() => {
        ...unknownFields,
        'id': id,
        'title': title,
        'updatedAt': updatedAt.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        'modelId': modelId,
        'modelConnectionId': modelConnectionId,
        'modelProviderId': modelProviderId,
        'totalCost': totalCost,
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  /// Метаданные чата без сообщений — payload строки таблицы chats.
  Map<String, dynamic> metaToJson() => {
        ...unknownFields,
        'id': id,
        'title': title,
        'updatedAt': updatedAt.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        'modelId': modelId,
        'modelConnectionId': modelConnectionId,
        'modelProviderId': modelProviderId,
        'totalCost': totalCost,
      };

  factory Chat.fromJson(Map<String, dynamic> j) => Chat(
        id: j['id'] as String,
        title: (j['title'] as String?) ?? 'Новый чат',
        updatedAt: DateTime.tryParse((j['updatedAt'] as String?) ?? '') ?? DateTime.now(),
        createdAt: DateTime.tryParse((j['createdAt'] as String?) ?? '') ?? DateTime.now(),
        // Миграция (L6a): чаты, сохранённые до появления поля модели,
        // читаются без падения и получают пустую модель — активная
        // модель при их открытии сохраняется.
        modelId: (j['modelId'] as String?) ?? '',
        modelConnectionId: (j['modelConnectionId'] as String?) ?? '',
        modelProviderId: (j['modelProviderId'] as String?) ?? '',
        totalCost: (j['totalCost'] as num?)?.toDouble() ?? 0,
        messages: ((j['messages'] as List?) ?? [])
            .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        unknownFields: <String, dynamic>{
          for (final e in j.entries)
            if (!knownJsonKeys.contains(e.key)) e.key: e.value,
        },
      );
}
