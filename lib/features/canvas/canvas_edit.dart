// Copyright (c) 2026 Minkail. All rights reserved.

import 'canvas_document.dart';

/// Canvas v1: контракт правки документа моделью.
///
/// Экран Canvas не знает про провайдеров: он зовёт [CanvasEditRunner],
/// который собирает chat_screen из текущего подключения, модели и
/// настроек существующими сервисами (ChatService.sendMessageResult).
/// В тестах runner подменяется фейком — живая модель в CI не зовётся.

class CanvasEditRequest {
  /// Инструкция пользователя: «короче и жёстче», «переведи» и т.п.
  final String instruction;

  final CanvasDocType type;
  final String language;
  final String title;

  /// Весь текущий текст документа (для правки целиком и контекста).
  final String documentText;

  /// Выделенный фрагмент; null — инструкция применяется ко всему
  /// документу.
  final String? fragment;

  const CanvasEditRequest({
    required this.instruction,
    required this.type,
    required this.language,
    required this.title,
    required this.documentText,
    this.fragment,
  });

  bool get isFragment => fragment != null;
}

class CanvasEditOutcome {
  /// Новый текст фрагмента (или всего документа при правке целиком),
  /// уже без обёртки ```, если модель её добавила.
  final String text;

  /// Готовая строка стоимости как в чате («≈ 0,43 ₽ · 1714 ток.»);
  /// '' — провайдер стоимость не сообщил, выдумывать нечего.
  final String costLabel;

  const CanvasEditOutcome({required this.text, this.costLabel = ''});
}

typedef CanvasEditRunner = Future<CanvasEditOutcome> Function(
    CanvasEditRequest request);

/// Сообщения запроса правки. Модель обязана вернуть ТОЛЬКО новый
/// текст: без пояснений, без ограждения ```, без повтора инструкции.
/// Для фрагмента отправляется сам фрагмент и краткий контекст типа
/// документа, а не весь документ: дешевле и модель не переписывает
/// лишнее. Граница v1 честная: далёкий контекст документа модель
/// при фрагментной правке не видит.
List<Map<String, dynamic>> buildCanvasEditMessages(CanvasEditRequest req) {
  final kind = switch (req.type) {
    CanvasDocType.html => 'HTML-документ',
    CanvasDocType.code =>
      req.language.isEmpty ? 'код' : 'код на языке ${req.language}',
    CanvasDocType.markdown => 'markdown-документ',
  };
  final system = 'Ты редактируешь $kind «${req.title}» в Canvas. '
      'Верни ТОЛЬКО новый текст ${req.isFragment ? 'фрагмента' : 'документа'} '
      'целиком: без пояснений, без ограждения ```, без повтора инструкции '
      'и без служебных пометок. Сохраняй формат, язык и разметку исходника, '
      'если инструкция не требует обратного. Ничего не добавляй от себя '
      'сверх инструкции.';
  final user = req.isFragment
      ? 'Инструкция: ${req.instruction}\n\n'
          'Фрагмент документа, который нужно переписать:\n'
          '<<<\n${req.fragment}\n>>>'
      : 'Инструкция: ${req.instruction}\n\n'
          'Документ целиком:\n<<<\n${req.documentText}\n>>>';
  return <Map<String, dynamic>>[
    <String, dynamic>{'role': 'system', 'content': system},
    <String, dynamic>{'role': 'user', 'content': user},
  ];
}

/// Нормализация ответа модели: обрезка пробелов по краям и снятие
/// обёртки ``` для кода/HTML и правки целиком. Для markdown-фрагмента
/// ограждение может быть содержимым, его не трогаем.
String normalizeCanvasEditResult(CanvasEditRequest req, String raw) {
  var text = raw.trim();
  final stripFence = req.type != CanvasDocType.markdown || !req.isFragment;
  if (stripFence) text = stripWrappingFence(text);
  return text;
}
