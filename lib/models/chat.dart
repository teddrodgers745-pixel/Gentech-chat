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
  })  : updatedAt = updatedAt ?? DateTime.now(),
        createdAt = createdAt ?? DateTime.now(),
        messages = messages ?? [];

  Map<String, dynamic> toJson() => {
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
      );
}
