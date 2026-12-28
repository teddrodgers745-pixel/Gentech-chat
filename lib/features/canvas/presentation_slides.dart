// Copyright (c) 2026 Minkail. All rights reserved.

// L61-presentation-formats: разбор презентации слайдами текстом
// (markdown скрипта L60: «## Слайд N. Заголовок», тезисы списком,
// «Заметка:» докладчика) в структуру слайдов. Один разбор на все
// итоги презентации: PPTX (заметки в notes слайда), альбомный PDF
// (заметки на слайд не печатаются) и текстовый просмотр слайдов
// внутри приложения. Markdown-исходник при этом не меняется:
// заметки в нём сохраняются.

import 'canvas_document.dart' show stripModelFilePreamble;
import 'document_types.dart' show normalizeDocumentMarkdown;

/// Один слайд презентации: заголовок, тезисы и заметка докладчика.
class PresentationSlide {
  final String title;
  final List<String> bullets;

  /// Заметка докладчика; пустая — заметки нет. В PPTX уходит в
  /// notes слайда, в PDF на слайд не печатается.
  final String notes;

  /// Титульный слайд: название и подзаголовок, тезисы без маркеров.
  final bool isTitle;

  const PresentationSlide({
    required this.title,
    this.bullets = const <String>[],
    this.notes = '',
    this.isTitle = false,
  });
}

final RegExp _noteRe = RegExp(
  r'^\s*(?:[-*+]\s+)?(?:\*\*|__)?'
  r'(?:заметк[аи](?:\s+докладчика)?|speaker\s+notes?|notes?)'
  r'(?:\*\*|__)?\s*[:：]\s*(.*)$',
  caseSensitive: false,
);

final RegExp _bareDomainOnlyRe = RegExp(
  r'^(?:[a-z0-9-]+\.)+(?:com|org|net|ru|gov|edu|io|ai|info|biz|'
  r'me|co|uk|de|fr|jp|cn|su|рф)\.?$',
  caseSensitive: false,
);

/// Inline-разметка markdown → видимый текст тезиса: ссылки текстом
/// (адрес не теряем, если текст не адрес), жирный/код без знаков.
String presentationPlainText(String raw) {
  var out = raw.trim();
  out = out.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1)!,
  );
  out = out.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\(([^)]+)\)'),
    (m) => m.group(1) == m.group(2)
        ? m.group(1)!
        : '${m.group(1)} (${m.group(2)})',
  );
  out = out
      .replaceAllMapped(RegExp(r'\*\*([^*]+)\*\*'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'__([^_]+)__'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'~~([^~]+)~~'), (m) => m.group(1)!)
      .replaceAll(RegExp(r'</?[a-zA-Z][^>]*>'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return out;
}

String _cleanSlideTitle(String raw) {
  var title = presentationPlainText(raw);
  // «Слайд 2. Заголовок» → «Заголовок»: номер слайда виден и так,
  // в заголовке он служебный.
  title = title.replaceFirst(
    RegExp(r'^(?:слайд|slide)\s+\d+\s*[.:)—-]\s*', caseSensitive: false),
    '',
  );
  return title.trim();
}

/// Разбор markdown-презентации в слайды. Нормализация L60 внутри:
/// голые домены источников (doi.org без адреса) убираются или
/// честно помечаются до разбора, адрес не выдумывается.
List<PresentationSlide> parsePresentationSlides(
  String text, {
  String fallbackTitle = 'Презентация',
}) {
  final clean = normalizeDocumentMarkdown(stripModelFilePreamble(text));
  final lines = clean.split('\n');

  final slides = <PresentationSlide>[];
  var title = '';
  var bullets = <String>[];
  var notes = <String>[];
  var isTitle = false;
  var started = false;
  var inNotes = false;
  var inFence = false;

  void flush() {
    if (!started) return;
    final t = title.trim();
    // Блок «# Название» без тезисов перед слайдами — название
    // презентации, а не пустой титульный слайд-дубль.
    final onlyHeading = bullets.isEmpty && notes.isEmpty;
    if (!(onlyHeading && slides.isEmpty && isTitle)) {
      slides.add(
        PresentationSlide(
          title: t.isEmpty ? fallbackTitle : t,
          bullets: List<String>.unmodifiable(bullets),
          notes: notes.join(' ').trim(),
          isTitle: isTitle,
        ),
      );
    }
    title = '';
    bullets = <String>[];
    notes = <String>[];
    isTitle = false;
    started = false;
    inNotes = false;
  }

  void addBullet(String raw) {
    var item = presentationPlainText(raw);
    // «Подзаголовок: …» титульного слайда — сам подзаголовок.
    item = item.replaceFirst(
      RegExp(r'^подзаголовок\s*[:：]\s*', caseSensitive: false),
      '',
    );
    if (item.isEmpty) return;
    // Голый домен без адреса тезисом не становится (страховка к
    // нормализации: doi.org на слайде Хэйфлика).
    if (_bareDomainOnlyRe.hasMatch(item)) return;
    bullets.add(item);
  }

  for (final rawLine in lines) {
    final line = rawLine.trim();
    if (RegExp(r'^(```|~~~)').hasMatch(line)) {
      inFence = !inFence;
      continue;
    }
    if (inFence) {
      if (line.isNotEmpty) {
        if (!started) {
          started = true;
          title = fallbackTitle;
        }
        addBullet(line);
      }
      continue;
    }
    final h2 = RegExp(r'^##\s+(.+)$').firstMatch(line);
    final h1 = RegExp(r'^#\s+(.+)$').firstMatch(line);
    if (h2 != null || (h1 != null && started)) {
      flush();
      started = true;
      isTitle = slides.isEmpty && h1 != null;
      title = _cleanSlideTitle((h2 ?? h1)!.group(1)!);
      continue;
    }
    if (h1 != null) {
      started = true;
      isTitle = true;
      title = _cleanSlideTitle(h1.group(1)!);
      continue;
    }
    if (line.isEmpty) {
      inNotes = false;
      continue;
    }
    if (!started) {
      started = true;
      title = fallbackTitle;
    }
    final note = _noteRe.firstMatch(line);
    if (note != null) {
      inNotes = true;
      final rest = presentationPlainText(note.group(1)!);
      if (rest.isNotEmpty) notes.add(rest);
      continue;
    }
    final listItem = RegExp(r'^(?:[-*+]|\d+[.)])\s+(.+)$').firstMatch(line);
    if (listItem != null) {
      inNotes = false;
      addBullet(listItem.group(1)!);
      continue;
    }
    // Таблица на слайде: строка ячейками через разделитель,
    // разделитель шапки не тезис.
    if (line.contains('|') && (line.startsWith('|') || line.contains(' | '))) {
      final cells = line
          .split('|')
          .map((c) => presentationPlainText(c))
          .where((c) => c.isNotEmpty)
          .toList();
      if (cells.isNotEmpty &&
          !cells.every((c) => RegExp(r'^:?-{3,}:?$').hasMatch(c))) {
        inNotes = false;
        addBullet(cells.join(' · '));
      }
      continue;
    }
    final subHeading = RegExp(r'^#{3,6}\s+(.+)$').firstMatch(line);
    if (subHeading != null) {
      inNotes = false;
      addBullet(subHeading.group(1)!);
      continue;
    }
    final plain = line.replaceFirst(RegExp(r'^>\s?'), '');
    if (inNotes) {
      // Продолжение заметки следующей строкой — в заметку, а не
      // на слайд.
      final rest = presentationPlainText(plain);
      if (rest.isNotEmpty) notes.add(rest);
      continue;
    }
    addBullet(plain);
  }
  flush();
  if (slides.isEmpty) {
    return <PresentationSlide>[
      PresentationSlide(title: fallbackTitle, isTitle: true),
    ];
  }
  // Первый слайд скрипта — титульный, даже если модель не выделила
  // его заголовком первого уровня.
  final first = slides.first;
  if (!first.isTitle) {
    slides[0] = PresentationSlide(
      title: first.title,
      bullets: first.bullets,
      notes: first.notes,
      isTitle: true,
    );
  }
  return slides;
}
