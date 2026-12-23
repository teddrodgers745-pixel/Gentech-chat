// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';
// ignore: unused_import
import 'package:flutter_svg/flutter_svg.dart';

/// Единый селектор Reasoning Effort: уровни размышлений, их подписи
/// и перевод в поля API провайдера.
///
/// Уровни образуют полный цикл из шести позиций:
/// off -> low -> medium -> high -> xhigh -> max -> off
/// (метод [ReasoningLevel.next]). Индекс enum используется как позиция
/// слайдера в интерфейсе.
enum ReasoningLevel {
  off,
  low,
  medium,
  high,
  xhigh,
  max;

  /// Следующий базовый уровень по циклу off -> medium -> high -> off.
  /// Уровни low/xhigh/max возвращаются к ближайшему базовому уровню.
  ReasoningLevel next() => switch (this) {
        ReasoningLevel.off => ReasoningLevel.medium,
        ReasoningLevel.low => ReasoningLevel.medium,
        ReasoningLevel.medium => ReasoningLevel.high,
        ReasoningLevel.high => ReasoningLevel.off,
        ReasoningLevel.xhigh => ReasoningLevel.off,
        ReasoningLevel.max => ReasoningLevel.off,
      };
}

/// Подписи, иконки и цвета уровня для интерфейса.
extension ReasoningLevelX on ReasoningLevel {
  /// Стабильный строковый идентификатор (совпадает с именем enum).
  String get id => name;

  /// Короткая подпись для капсулы «Мышление» и слайдера.
  String get label => switch (this) {
        ReasoningLevel.off => 'Off',
        ReasoningLevel.low => 'Low',
        ReasoningLevel.medium => 'Medium',
        ReasoningLevel.high => 'High',
        ReasoningLevel.xhigh => 'XHigh',
        ReasoningLevel.max => 'Max',
      };

  /// Иконка уровня: у каждого уровня своя.
  IconData get icon => switch (this) {
        ReasoningLevel.off => Icons.power_settings_new,
        ReasoningLevel.low => Icons.bolt,
        ReasoningLevel.medium => Icons.balance,
        ReasoningLevel.high => Icons.local_fire_department,
        ReasoningLevel.xhigh => Icons.whatshot,
        ReasoningLevel.max => Icons.all_inclusive,
      };

  /// Виджет-иконка уровня для капсулы: размер 20 — заметнее, при этом
  /// подпись «Medium» гарантированно влезает в капсулу (minWidth 112).
  Widget get iconWidget => Icon(icon, size: 20, color: color);

  /// Цвет уровня для иконки капсулы. L18-reasoning-colors: у
  /// каждого уровня свой различимый цвет (решение Tedd: меняющиеся
  /// цвета вернуть), Medium золотой вместо зелёного. Minimal в
  /// enum нет, его нейтральный цвет задан в капсуле композера.
  Color get color => switch (this) {
        ReasoningLevel.off => Color(0xFFB8AFA4),
        ReasoningLevel.low => Color(0xFF38BDF8),
        ReasoningLevel.medium => Color(0xFFFFCA28),
        ReasoningLevel.high => Color(0xFFFF8A3D),
        ReasoningLevel.xhigh => Color(0xFFFF6B6B),
        ReasoningLevel.max => Color(0xFFC084FC),
      };
}

/// Перевод уровня размышлений в payload запроса к провайдеру.
abstract final class ReasoningMapper {
  /// Уровень по строковому идентификатору; неизвестное значение — off
  /// (в том числе старые сохранённые уровни 'minimal').
  static ReasoningLevel fromId(String id) {
    final s = id.trim().toLowerCase();
    for (final l in ReasoningLevel.values) {
      if (l.name == s) return l;
    }
    return ReasoningLevel.off;
  }

  /// Известен ли идентификатор уровня.
  ///
  /// Захардкоженного списка усилий больше нет: список усилий — только из
  /// каталога модели. Незнакомое значение не подменяется и не блокируется:
  /// оно уходит в запрос как есть, провайдер решает сам.
  ///
  /// Если передан [known] (например, caps.reasoningLevels из каталога),
  /// проверяется принадлежность именно этому списку; без него блокировки
  /// нет — валидировать нечем.
  static bool isKnownId(String id, {Iterable<String>? known}) {
    final s = id.trim().toLowerCase();
    if (s.isEmpty) return false;
    if (known == null) return true;
    for (final k in known) {
      if (k.trim().toLowerCase() == s) return true;
    }
    return false;
  }

  /// Уровни из списка строк каталога модели: дубликаты убираются,
  /// порядок — от off к максимуму (порядок слайдера).
  static List<ReasoningLevel> levelsFromNames(List<String> names) {
    final out = <ReasoningLevel>[];
    for (final n in names) {
      final l = fromId(n);
      if (!out.contains(l)) out.add(l);
    }
    out.sort((a, b) => a.index.compareTo(b.index));
    return out;
  }

  /// Payload уровня размышлений для тела запроса /chat/completions:
  ///  - [ReasoningLevel.off] — пустая карта (поле не отправляется);
  ///  - идентификатор с префиксом владельца ('vendor/model', формат
  ///    каталогов-агрегаторов) — поле reasoning: {effort: ...};
  ///  - остальные (прямые OpenAI-совместимые провайдеры) —
  ///    reasoning_effort: '...'.
  ///
  /// H3-reasoning-catalog: уровень уходит КАК ЕСТЬ — прежняя нормализация
  /// (low -> medium, xhigh/max -> high) убрана: усечение уровней запрещено
  /// правилом «только каталог». Провайдер нормализует значение сам
  /// (документация Polza).
  static Map<String, dynamic> mapToApi(
    ReasoningLevel level,
    String modelId,
  ) {
    if (level == ReasoningLevel.off) return const <String, dynamic>{};
    final effort = level.name;
    final id = modelId.trim().toLowerCase();
    if (id.contains('/')) {
      return <String, dynamic>{
        'reasoning_effort': effort,
        'reasoning': <String, dynamic>{'effort': effort},
      };
    }
    return <String, dynamic>{'reasoning_effort': effort};
  }
}
