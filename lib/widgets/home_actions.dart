// Copyright (c) 2026 Minkail. All rights reserved.

// L67-first-launch: главная пустого чата — четыре равных действия
// (решение Tedd 2026-12-28, макет 1 «шаг 2») вместо прежних
// стартовых карточек-подстановок. Каждое действие ведёт в уже
// существующий инструмент/чат, новых режимов не вводится:
//  - «Исследовать тему» — инструмент «Глубокое исследование»;
//  - «Разобрать документ» — инструмент «Разбор документа» + выбор файла;
//  - «Создать PDF» — «Создание документа» с типом «Документ»
//    (главный формат типа — PDF, #1087);
//  - «Написать текст» — обычный чат без инструмента.
// Геометрия чата с сообщениями не меняется: виджет живёт только на
// пустом экране. Цвета — из палитры приложения, светлая тема цела.

import 'package:flutter/material.dart';

import '../theme.dart';

/// Действие главной пустого экрана.
enum HomeAction {
  research('Исследовать тему', 'Отчёт с источниками и ссылками',
      Icons.travel_explore_rounded),
  documentReview('Разобрать документ', 'Прикрепите файл — разберём его',
      Icons.description_outlined),
  createPdf('Создать PDF', 'Документ, который можно править',
      Icons.picture_as_pdf_outlined),
  writeText('Написать текст', 'Обычный чат с моделью',
      Icons.edit_note_rounded);

  const HomeAction(this.title, this.subtitle, this.icon);

  final String title;
  final String subtitle;
  final IconData icon;

  /// Id существующего инструмента плюсика, который включает действие;
  /// null — обычный чат без инструмента («Написать текст»).
  String? get chatToolId => switch (this) {
        HomeAction.research => 'deep_research',
        HomeAction.documentReview => 'document_review',
        HomeAction.createPdf => 'create_document',
        HomeAction.writeText => null,
      };
}

/// Сетка 2×2 равных карточек действий. Равенство — одинаковые
/// Expanded-колонки и одна высота ряда через IntrinsicHeight.
class HomeActions extends StatelessWidget {
  final Palette palette;
  final ValueChanged<HomeAction> onAction;

  const HomeActions({
    super.key,
    required this.palette,
    required this.onAction,
  });

  Widget _card(HomeAction action) {
    final p = palette;
    return Expanded(
      child: Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          key: ValueKey<String>('home_action_${action.name}'),
          borderRadius: BorderRadius.circular(18),
          onTap: () => onAction(action),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: p.border),
            ),
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(action.icon, size: 24, color: p.accent),
                const SizedBox(height: 12),
                Text(
                  action.title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  action.subtitle,
                  style: TextStyle(fontSize: 12.5, color: p.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _card(HomeAction.research),
              const SizedBox(width: 10),
              _card(HomeAction.documentReview),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _card(HomeAction.createPdf),
              const SizedBox(width: 10),
              _card(HomeAction.writeText),
            ],
          ),
        ),
      ],
    );
  }
}
