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

/// L62: ссылка с полным адресом. На слайде видна только короткая
/// подпись, полный адрес собирается в слайд источников в конце
/// (Tedd, живой тест #1082: тезисы с полными URL в скобках
/// превращали слайды в обрывки с сырым адресом на полслайда).
typedef PresentationLink = ({String label, String url});

final RegExp _mdLinkRe = RegExp(
  r'\[([^\]]+)\]\((https?://(?:[^()\s]|\([^()\s]*\))*)\)',
);
final RegExp _labelUrlRe = RegExp(
  r'([^\s(]+)\s*\((https?://(?:[^()\s]|\([^()\s]*\))*)\)',
);
final RegExp _bareUrlRe = RegExp(r'https?://[^\s\]\)]+');

String _hostLabel(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  final clean = host.startsWith('www.') ? host.substring(4) : host;
  return clean.isEmpty ? 'источник' : clean;
}

String _trimUrlTail(String url) =>
    url.replaceAll(RegExp(r'[.,;:]+$'), '');

/// Короткие подписи ссылок в тексте + собранные полные адреса.
/// [label](url) → label, «домен (url)» → домен, голый URL → хост.
/// Текст тезиса при этом не срезается.
({String text, List<PresentationLink> links}) shortenPresentationLinks(
  String raw,
) {
  final links = <PresentationLink>[];
  void collect(String label, String url) {
    final cleanUrl = _trimUrlTail(url.trim());
    if (cleanUrl.isEmpty) return;
    final cleanLabel = label.trim();
    links.add((
      label: cleanLabel.isEmpty || cleanLabel == cleanUrl
          ? _hostLabel(cleanUrl)
          : cleanLabel,
      url: cleanUrl,
    ));
  }

  var out = raw.replaceAllMapped(_mdLinkRe, (m) {
    collect(m.group(1)!, m.group(2)!);
    final label = m.group(1)!.trim();
    return label == m.group(2)!.trim() ? _hostLabel(m.group(2)!) : label;
  });
  out = out.replaceAllMapped(_labelUrlRe, (m) {
    collect(m.group(1)!, m.group(2)!);
    return m.group(1)!;
  });
  out = out.replaceAllMapped(_bareUrlRe, (m) {
    final url = _trimUrlTail(m.group(0)!);
    collect(_hostLabel(url), url);
    return _hostLabel(url);
  });
  return (text: out, links: links);
}

/// L62: нормализация результата правки презентации моделью.
/// Голые URL и «домен (url)» приводятся к markdown-ссылке
/// [подпись](полный адрес): на слайде потом видна подпись,
/// адрес не теряется и уходит в слайд источников при разборе.
String normalizePresentationEditText(String raw) {
  final lines = raw.replaceAll('\r\n', '\n').split('\n');
  var inFence = false;
  final out = <String>[];
  for (final line in lines) {
    if (RegExp(r'^\s*(```|~~~)').hasMatch(line)) {
      inFence = !inFence;
      out.add(line);
      continue;
    }
    if (inFence) {
      out.add(line);
      continue;
    }
    var fixed = line.replaceAllMapped(_labelUrlRe, (m) {
      // Уже markdown-ссылку [label](url) не трогаем: перед '('
      // там ']', а не подпись словом.
      if (m.group(1)!.endsWith(']')) return m.group(0)!;
      return '[${m.group(1)}](${_trimUrlTail(m.group(2)!)})';
    });
    // Голые URL вне markdown-ссылок — в ссылку с подписью-хостом.
    fixed = fixed.replaceAllMapped(
      RegExp(r'(?<!\]\()https?://[^\s\]\)]+'),
      (m) {
        final url = _trimUrlTail(m.group(0)!);
        final tail = m.group(0)!.substring(url.length);
        return '[${_hostLabel(url)}]($url)$tail';
      },
    );
    out.add(fixed);
  }
  return out.join('\n').trim();
}

/// Inline-разметка markdown → видимый текст тезиса: ссылка только
/// короткой подписью (полный адрес собирает разбор в слайд
/// источников), жирный/код без знаков.
String presentationPlainText(String raw) {
  var out = raw.trim();
  out = out.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1)!,
  );
  out = shortenPresentationLinks(out).text;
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

/// Видимый текст слайда источников: разметка снята, полные
/// адреса остаются как есть.
String presentationPlainTextKeepUrls(String raw) {
  var out = raw.trim();
  out = out
      .replaceAllMapped(RegExp(r'\*\*([^*]+)\*\*'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'__([^_]+)__'), (m) => m.group(1)!)
      .replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1)!)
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
  final clean = normalizeDocumentMarkdown(
    stripModelFilePreamble(text),
    collectSources: false,
  );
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

  // L62: полные адреса ссылок со всех слайдов — в слайд
  // источников в конце; на самих слайдах только подписи.
  final collectedLinks = <PresentationLink>[];
  final collectedUrls = <String>{};
  void collectLinks(List<PresentationLink> links) {
    for (final link in links) {
      if (collectedUrls.add(link.url)) collectedLinks.add(link);
    }
  }

  bool isSourcesSlide() => RegExp(
        r'источник|sources|references|литература',
        caseSensitive: false,
      ).hasMatch(title);

  String plainCollecting(String raw) {
    if (isSourcesSlide()) {
      // Слайд источников: полные адреса остаются видимыми,
      // собираем их только для дедупа с остальными слайдами.
      collectLinks(shortenPresentationLinks(raw).links);
      var full = raw.trim();
      full = full.replaceAllMapped(
        _mdLinkRe,
        (m) => m.group(1)!.trim() == m.group(2)!.trim()
            ? m.group(2)!
            : '${m.group(1)} — ${m.group(2)}',
      );
      return presentationPlainTextKeepUrls(full);
    }
    final shortened = shortenPresentationLinks(raw);
    collectLinks(shortened.links);
    return presentationPlainText(shortened.text);
  }

  void addBullet(String raw) {
    var item = plainCollecting(raw);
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
      final rest = plainCollecting(note.group(1)!);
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
          .map((c) => plainCollecting(c))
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
      final rest = plainCollecting(plain);
      if (rest.isNotEmpty) notes.add(rest);
      continue;
    }
    addBullet(plain);
  }
  flush();
  // L62: полные адреса — последним слайдом источников. Уже есть
  // такой слайд — недостающие адреса дописываются в него, дубли
  // по URL не плодятся; нет — добавляется новый в конец.
  if (collectedLinks.isNotEmpty && slides.isNotEmpty) {
    final sourcesIndex = slides.indexWhere(
      (s) => RegExp(r'источник|sources|references|литература',
              caseSensitive: false)
          .hasMatch(s.title),
    );
    String sourceBullet(PresentationLink link) =>
        link.label == _hostLabel(link.url)
            ? link.url
            : '${link.label} — ${link.url}';
    if (sourcesIndex >= 0) {
      final existing = slides[sourcesIndex];
      final present = existing.bullets.join(' ');
      final missing = <String>[
        for (final link in collectedLinks)
          if (!present.contains(link.url)) sourceBullet(link),
      ];
      if (missing.isNotEmpty) {
        slides[sourcesIndex] = PresentationSlide(
          title: existing.title,
          bullets: <String>[...existing.bullets, ...missing],
          notes: existing.notes,
          isTitle: existing.isTitle,
        );
      }
    } else {
      slides.add(PresentationSlide(
        title: 'Источники',
        bullets: <String>[
          for (final link in collectedLinks) sourceBullet(link),
        ],
      ));
    }
  }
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
