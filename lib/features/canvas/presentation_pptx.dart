// Copyright (c) 2026 Minkail. All rights reserved.

// L61-presentation-formats: локальный экспортёр PPTX презентации
// (Tedd, живой тест #1079: «для слайда же нужен pptx»). Открытый
// OOXML собирается на устройстве из готового текста слайдов
// существующей зависимостью archive (та же, что читает
// DOCX/XLSX/PPTX в document_extractor) — без сервера, без новой
// зависимости и без повторного запроса модели. Слайд: заголовок +
// тезисы списком, заметка докладчика — в notes слайда, а не на
// слайде. Тема тёплый графит/медь, шрифт Calibri (кириллица есть
// в PowerPoint и аналогах), слайд 16:9.

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'presentation_slides.dart';

const String _graphite = '211D1A';
const String _paper = 'F7F2EA';
const String _bodyText = 'E8DED2';
const String _copper = 'D99A5C';
const String _muted = 'B8AFA3';
const String _font = 'Calibri';

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

const String _xmlHead = '<?xml version="1.0" encoding="UTF-8" '
    'standalone="yes"?>\n';

String _rels(List<(String, String, String)> rels) =>
    '${_xmlHead}<Relationships xmlns="http://schemas.openxmlformats.'
    'org/package/2006/relationships">'
    '${rels.map((r) => '<Relationship Id="${r.$1}" Type="${r.$2}" '
        'Target="${r.$3}"/>').join()}'
    '</Relationships>';

const String _relBase =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

String _runProps({
  required int sizePt,
  required String color,
  bool bold = false,
}) =>
    'lang="ru-RU" sz="${sizePt * 100}"${bold ? ' b="1"' : ''} '
    'dirty="0"><a:solidFill><a:srgbClr val="$color"/></a:solidFill>'
    '<a:latin typeface="$_font"/><a:ea typeface="$_font"/>'
    '<a:cs typeface="$_font"/>';

String _paragraph(
  String text, {
  required int sizePt,
  required String color,
  bool bold = false,
  bool bullet = false,
  int spaceAfterPt = 10,
}) {
  final pPr = bullet
      ? '<a:pPr marL="228600" indent="-228600">'
          '<a:lnSpc><a:spcPct val="115000"/></a:lnSpc>'
          '<a:spcAft><a:spcPts val="${spaceAfterPt * 100}"/></a:spcAft>'
          '<a:buClr><a:srgbClr val="$_copper"/></a:buClr>'
          '<a:buFont typeface="Arial" pitchFamily="34" charset="0"/>'
          '<a:buChar char="•"/></a:pPr>'
      : '<a:pPr><a:lnSpc><a:spcPct val="115000"/></a:lnSpc>'
          '<a:spcAft><a:spcPts val="${spaceAfterPt * 100}"/></a:spcAft>'
          '<a:buNone/></a:pPr>';
  return '<a:p>$pPr<a:r><a:rPr '
      '${_runProps(sizePt: sizePt, color: color, bold: bold)}</a:rPr>'
      '<a:t>${_esc(text)}</a:t></a:r>'
      '<a:endParaRPr ${_runProps(sizePt: sizePt, color: color, bold: bold)}'
      '</a:endParaRPr></a:p>';
}

String _shape({
  required int id,
  required String name,
  String? placeholderType,
  int? placeholderIndex,
  required int x,
  required int y,
  required int cx,
  required int cy,
  String? fill,
  String paragraphs = '',
  String anchor = 't',
}) {
  final ph = placeholderType == null
      ? ''
      : '<p:nvPr><p:ph type="$placeholderType"'
          '${placeholderIndex == null ? '' : ' idx="$placeholderIndex"'}/>'
          '</p:nvPr>';
  final fillXml = fill == null
      ? '<a:noFill/>'
      : '<a:solidFill><a:srgbClr val="$fill"/></a:solidFill>';
  final txBody = paragraphs.isEmpty
      ? ''
      : '<p:txBody><a:bodyPr wrap="square" anchor="$anchor">'
          '<a:normAutofit fontScale="90000" lnSpcReduction="10000"/>'
          '</a:bodyPr><a:lstStyle/>$paragraphs</p:txBody>';
  return '<p:sp><p:nvSpPr><p:cNvPr id="$id" name="${_esc(name)}"/>'
      '<p:cNvSpPr/>$ph</p:nvSpPr>'
      '<p:spPr><a:xfrm><a:off x="$x" y="$y"/>'
      '<a:ext cx="$cx" cy="$cy"/></a:xfrm>'
      '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>$fillXml'
      '<a:ln><a:noFill/></a:ln></p:spPr>$txBody</p:sp>';
}

const String _groupProps =
    '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/>'
    '</p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/>'
    '<a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/>'
    '<a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>';

int _bulletSize(PresentationSlide slide) {
  final chars = slide.bullets.fold<int>(0, (sum, b) => sum + b.length);
  if (slide.bullets.length <= 4 && chars <= 260) return 28;
  if (slide.bullets.length <= 6 && chars <= 520) return 24;
  if (slide.bullets.length <= 8 && chars <= 800) return 20;
  // L63: много тезисов — уплотняем дальше в пределах читаемости,
  // чтобы все целиком помещались на слайде.
  if (slide.bullets.length <= 10 && chars <= 1100) return 16;
  return 14;
}

String _slideXml(PresentationSlide slide, int number, int total) {
  final titleSize = slide.isTitle ? 44 : 38;
  final titleY = slide.isTitle ? 1371600 : 548640;
  final bodyY = slide.isTitle ? 3200400 : 1828800;
  final size = _bulletSize(slide);
  final body = slide.bullets
      .map(
        (b) => _paragraph(
          b,
          sizePt: slide.isTitle ? 24 : size,
          color: slide.isTitle ? _copper : _bodyText,
          bullet: !slide.isTitle,
          spaceAfterPt: 12,
        ),
      )
      .join();
  return '${_xmlHead}<p:sld xmlns:a="http://schemas.openxmlformats.'
      'org/drawingml/2006/main" xmlns:r="$_relBase" '
      'xmlns:p="http://schemas.openxmlformats.org/presentationml/'
      '2006/main"><p:cSld><p:bg><p:bgPr><a:solidFill>'
      '<a:srgbClr val="$_graphite"/></a:solidFill>'
      '<a:effectLst/></p:bgPr></p:bg><p:spTree>$_groupProps'
      '${_shape(
    id: 2,
    name: 'Заголовок',
    placeholderType: 'title',
    x: 685800,
    y: titleY,
    cx: 10820400,
    cy: 1371600,
    paragraphs:
        _paragraph(slide.title, sizePt: titleSize, color: _paper, bold: true),
  )}'
      '${_shape(id: 3, name: 'Акцент', x: 685800, y: slide.isTitle ? 2743200 : 1645920, cx: 1371600, cy: 68580, fill: _copper)}'
      '${body.isEmpty ? '' : _shape(id: 4, name: 'Тезисы', placeholderType: 'body', placeholderIndex: 1, x: 685800, y: bodyY, cx: 10820400, cy: 4114800, paragraphs: body)}'
      '${_shape(
    id: 5,
    name: 'Номер слайда',
    x: 10972800,
    y: 6126480,
    cx: 548640,
    cy: 365760,
    paragraphs: _paragraph('$number / $total', sizePt: 12, color: _muted),
  )}'
      '</p:spTree></p:cSld>'
      '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>';
}

String _notesSlideXml(PresentationSlide slide) {
  final paragraphs = slide.notes
      .split(RegExp(r'\n+'))
      .where((p) => p.trim().isNotEmpty)
      .map(
        (p) =>
            _paragraph(p.trim(), sizePt: 14, color: '26221E', spaceAfterPt: 8),
      )
      .join();
  return '${_xmlHead}<p:notes xmlns:a="http://schemas.openxmlformats.'
      'org/drawingml/2006/main" xmlns:r="$_relBase" '
      'xmlns:p="http://schemas.openxmlformats.org/presentationml/'
      '2006/main"><p:cSld><p:spTree>$_groupProps'
      '${_shape(id: 2, name: 'Слайд', placeholderType: 'sldImg', x: 685800, y: 457200, cx: 5486400, cy: 3086100)}'
      '${_shape(id: 3, name: 'Заметки докладчика', placeholderType: 'body', placeholderIndex: 1, x: 685800, y: 4023360, cx: 6858000, cy: 3657600, paragraphs: paragraphs)}'
      '</p:spTree></p:cSld>'
      '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:notes>';
}

String _themeXml() => '${_xmlHead}<a:theme xmlns:a="http://schemas.'
    'openxmlformats.org/drawingml/2006/main" name="GenTech">'
    '<a:themeElements>'
    '<a:clrScheme name="GenTech">'
    '<a:dk1><a:srgbClr val="$_graphite"/></a:dk1>'
    '<a:lt1><a:srgbClr val="$_paper"/></a:lt1>'
    '<a:dk2><a:srgbClr val="3A332C"/></a:dk2>'
    '<a:lt2><a:srgbClr val="$_bodyText"/></a:lt2>'
    '<a:accent1><a:srgbClr val="B87333"/></a:accent1>'
    '<a:accent2><a:srgbClr val="$_copper"/></a:accent2>'
    '<a:accent3><a:srgbClr val="8A7B68"/></a:accent3>'
    '<a:accent4><a:srgbClr val="6B655D"/></a:accent4>'
    '<a:accent5><a:srgbClr val="9A4E24"/></a:accent5>'
    '<a:accent6><a:srgbClr val="C9BBA6"/></a:accent6>'
    '<a:hlink><a:srgbClr val="D99A5C"/></a:hlink>'
    '<a:folHlink><a:srgbClr val="B8AFA3"/></a:folHlink>'
    '</a:clrScheme>'
    '<a:fontScheme name="GenTech">'
    '<a:majorFont><a:latin typeface="$_font"/>'
    '<a:ea typeface="$_font"/><a:cs typeface="$_font"/></a:majorFont>'
    '<a:minorFont><a:latin typeface="$_font"/>'
    '<a:ea typeface="$_font"/><a:cs typeface="$_font"/></a:minorFont>'
    '</a:fontScheme>'
    '<a:fmtScheme name="GenTech">'
    '<a:fillStyleLst>'
    '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
    '<a:solidFill><a:schemeClr val="phClr"><a:tint val="60000"/>'
    '</a:schemeClr></a:solidFill>'
    '<a:solidFill><a:schemeClr val="phClr"><a:shade val="60000"/>'
    '</a:schemeClr></a:solidFill>'
    '</a:fillStyleLst>'
    '<a:lnStyleLst>'
    '${List<String>.filled(3, '<a:ln w="9525" cap="flat" cmpd="sng" '
        'algn="ctr"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
        '<a:prstDash val="solid"/></a:ln>').join()}'
    '</a:lnStyleLst>'
    '<a:effectStyleLst>'
    '${List<String>.filled(3, '<a:effectStyle><a:effectLst/></a:effectStyle>').join()}'
    '</a:effectStyleLst>'
    '<a:bgFillStyleLst>'
    '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
    '<a:solidFill><a:schemeClr val="phClr"><a:tint val="60000"/>'
    '</a:schemeClr></a:solidFill>'
    '<a:solidFill><a:schemeClr val="phClr"><a:shade val="60000"/>'
    '</a:schemeClr></a:solidFill>'
    '</a:bgFillStyleLst>'
    '</a:fmtScheme></a:themeElements><a:objectDefaults/>'
    '<a:extraClrSchemeLst/></a:theme>';

String _textStyle(String tag, int sizePt, String color, {bool bold = false}) =>
    '<p:$tag><a:lvl1pPr algn="l"><a:defRPr '
    '${_runProps(sizePt: sizePt, color: color, bold: bold)}</a:defRPr>'
    '</a:lvl1pPr></p:$tag>';

const String _clrMap = '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" '
    'tx2="dk2" accent1="accent1" accent2="accent2" '
    'accent3="accent3" accent4="accent4" accent5="accent5" '
    'accent6="accent6" hlink="hlink" folHlink="folHlink"/>';

String _slideMasterXml() =>
    '${_xmlHead}<p:sldMaster xmlns:a="http://schemas.openxmlformats.'
    'org/drawingml/2006/main" xmlns:r="$_relBase" '
    'xmlns:p="http://schemas.openxmlformats.org/presentationml/'
    '2006/main"><p:cSld><p:bg><p:bgPr><a:solidFill>'
    '<a:srgbClr val="$_graphite"/></a:solidFill><a:effectLst/>'
    '</p:bgPr></p:bg><p:spTree>$_groupProps'
    '${_shape(
      id: 2,
      name: 'Заголовок',
      placeholderType: 'title',
      x: 685800,
      y: 548640,
      cx: 10820400,
      cy: 1371600,
      paragraphs: _paragraph('', sizePt: 38, color: _paper, bold: true),
    )}'
    '${_shape(
      id: 3,
      name: 'Тезисы',
      placeholderType: 'body',
      placeholderIndex: 1,
      x: 685800,
      y: 1828800,
      cx: 10820400,
      cy: 4114800,
      paragraphs: _paragraph('', sizePt: 24, color: _bodyText),
    )}'
    '</p:spTree></p:cSld>$_clrMap'
    '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/>'
    '</p:sldLayoutIdLst>'
    '<p:txStyles>'
    '${_textStyle('titleStyle', 38, _paper, bold: true)}'
    '${_textStyle('bodyStyle', 24, _bodyText)}'
    '${_textStyle('otherStyle', 18, _bodyText)}'
    '</p:txStyles></p:sldMaster>';

String _slideLayoutXml() =>
    '${_xmlHead}<p:sldLayout xmlns:a="http://schemas.openxmlformats.'
    'org/drawingml/2006/main" xmlns:r="$_relBase" '
    'xmlns:p="http://schemas.openxmlformats.org/presentationml/'
    '2006/main" type="titleAndContent" preserve="1">'
    '<p:cSld name="Заголовок и тезисы"><p:spTree>$_groupProps'
    '${_shape(
      id: 2,
      name: 'Заголовок',
      placeholderType: 'title',
      x: 685800,
      y: 548640,
      cx: 10820400,
      cy: 1371600,
      paragraphs: _paragraph('', sizePt: 38, color: _paper, bold: true),
    )}'
    '${_shape(
      id: 3,
      name: 'Тезисы',
      placeholderType: 'body',
      placeholderIndex: 1,
      x: 685800,
      y: 1828800,
      cx: 10820400,
      cy: 4114800,
      paragraphs: _paragraph('', sizePt: 24, color: _bodyText),
    )}'
    '</p:spTree></p:cSld>'
    '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>';

String _notesMasterXml() => '${_xmlHead}<p:notesMaster xmlns:a="http://schemas.'
    'openxmlformats.org/drawingml/2006/main" xmlns:r="$_relBase" '
    'xmlns:p="http://schemas.openxmlformats.org/presentationml/'
    '2006/main"><p:cSld><p:spTree>$_groupProps'
    '${_shape(id: 2, name: 'Слайд', placeholderType: 'sldImg', x: 685800, y: 457200, cx: 5486400, cy: 3086100)}'
    '${_shape(
      id: 3,
      name: 'Заметки докладчика',
      placeholderType: 'body',
      placeholderIndex: 1,
      x: 685800,
      y: 4023360,
      cx: 6858000,
      cy: 3657600,
      paragraphs: _paragraph('', sizePt: 14, color: '26221E'),
    )}'
    '</p:spTree></p:cSld>$_clrMap'
    '<p:notesStyle><a:lvl1pPr><a:defRPr '
    '${_runProps(sizePt: 14, color: '26221E')}</a:defRPr>'
    '</a:lvl1pPr></p:notesStyle></p:notesMaster>';

/// Собирает PPTX из готового текста слайдов. Возвращает байты и
/// число слайдов (для карточки: «10 слайдов»).
({Uint8List bytes, int slideCount}) buildPresentationPptx({
  required String title,
  required String text,
}) {
  final slides = parsePresentationSlides(text, fallbackTitle: title);
  final hasNotes = slides.any((s) => s.notes.trim().isNotEmpty);

  final parts = <String, String>{};
  final overrides = <String>[];
  void part(String name, String contentType, String xml) {
    parts[name] = xml;
    overrides.add(
      '<Override PartName="/$name" '
      'ContentType="$contentType"/>',
    );
  }

  const presType = 'application/vnd.openxmlformats-officedocument.'
      'presentationml.presentation.main+xml';
  const slideType = 'application/vnd.openxmlformats-officedocument.'
      'presentationml.slide+xml';
  const notesType = 'application/vnd.openxmlformats-officedocument.'
      'presentationml.notesSlide+xml';

  // Слайды и заметки: номер заметки = номер слайда, так их читает
  // и собственный парсер приложения (round-trip), и PowerPoint.
  for (var i = 0; i < slides.length; i++) {
    final n = i + 1;
    part(
      'ppt/slides/slide$n.xml',
      slideType,
      _slideXml(slides[i], n, slides.length),
    );
    final slideRels = <(String, String, String)>[
      ('rId1', '$_relBase/slideLayout', '../slideLayouts/slideLayout1.xml'),
    ];
    if (slides[i].notes.trim().isNotEmpty) {
      part(
        'ppt/notesSlides/notesSlide$n.xml',
        notesType,
        _notesSlideXml(slides[i]),
      );
      slideRels.add((
        'rId2',
        '$_relBase/notesSlide',
        '../notesSlides/notesSlide$n.xml',
      ));
      parts['ppt/notesSlides/_rels/notesSlide$n.xml.rels'] = _rels([
        ('rId1', '$_relBase/slide', '../slides/slide$n.xml'),
      ]);
    }
    parts['ppt/slides/_rels/slide$n.xml.rels'] = _rels(slideRels);
  }

  part(
    'ppt/slideMasters/slideMaster1.xml',
    'application/vnd.openxmlformats-officedocument.'
        'presentationml.slideMaster+xml',
    _slideMasterXml(),
  );
  parts['ppt/slideMasters/_rels/slideMaster1.xml.rels'] = _rels([
    ('rId1', '$_relBase/slideLayout', '../slideLayouts/slideLayout1.xml'),
    ('rId2', '$_relBase/theme', '../theme/theme1.xml'),
  ]);
  part(
    'ppt/slideLayouts/slideLayout1.xml',
    'application/vnd.openxmlformats-officedocument.'
        'presentationml.slideLayout+xml',
    _slideLayoutXml(),
  );
  parts['ppt/slideLayouts/_rels/slideLayout1.xml.rels'] = _rels([
    ('rId1', '$_relBase/slideMaster', '../slideMasters/slideMaster1.xml'),
  ]);
  part(
    'ppt/theme/theme1.xml',
    'application/vnd.openxmlformats-officedocument.theme+xml',
    _themeXml(),
  );
  if (hasNotes) {
    part(
      'ppt/notesMasters/notesMaster1.xml',
      'application/vnd.openxmlformats-officedocument.'
          'presentationml.notesMaster+xml',
      _notesMasterXml(),
    );
    parts['ppt/notesMasters/_rels/notesMaster1.xml.rels'] = _rels([
      ('rId1', '$_relBase/theme', '../theme/theme1.xml'),
    ]);
  }

  final slideIds = StringBuffer();
  final presRels = <(String, String, String)>[
    ('rId1', '$_relBase/slideMaster', 'slideMasters/slideMaster1.xml'),
  ];
  var nextRel = 2;
  String? notesMasterRel;
  if (hasNotes) {
    notesMasterRel = 'rId${nextRel++}';
    presRels.add((
      notesMasterRel,
      '$_relBase/notesMaster',
      'notesMasters/notesMaster1.xml',
    ));
  }
  for (var i = 0; i < slides.length; i++) {
    final rel = 'rId${nextRel++}';
    presRels.add((rel, '$_relBase/slide', 'slides/slide${i + 1}.xml'));
    slideIds.write('<p:sldId id="${256 + i}" r:id="$rel"/>');
  }
  presRels.add(('rId$nextRel', '$_relBase/theme', 'theme/theme1.xml'));

  part(
    'ppt/presentation.xml',
    presType,
    '${_xmlHead}<p:presentation xmlns:a="http://schemas.'
        'openxmlformats.org/drawingml/2006/main" xmlns:r="$_relBase" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/'
        '2006/main" saveSubsetFonts="1">'
        '<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/>'
        '</p:sldMasterIdLst>'
        '${hasNotes ? '<p:notesMasterIdLst><p:notesMasterId '
            'r:id="$notesMasterRel"/></p:notesMasterIdLst>' : ''}'
        '<p:sldIdLst>$slideIds</p:sldIdLst>'
        // 16:9, как альбомный PDF презентации.
        '<p:sldSz cx="12192000" cy="6858000" type="screen16x9"/>'
        '<p:notesSz cx="6858000" cy="9144000"/>'
        '</p:presentation>',
  );
  parts['ppt/_rels/presentation.xml.rels'] = _rels(presRels);

  part(
    'docProps/core.xml',
    'application/vnd.openxmlformats-package.core-properties+xml',
    '${_xmlHead}<cp:coreProperties xmlns:cp="http://schemas.'
        'openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/">'
        '<dc:title>${_esc(title)}</dc:title>'
        '<dc:creator>GenTech Chat</dc:creator>'
        '<cp:lastModifiedBy>GenTech Chat</cp:lastModifiedBy>'
        '</cp:coreProperties>',
  );
  part(
    'docProps/app.xml',
    'application/vnd.openxmlformats-officedocument.'
        'extended-properties+xml',
    '${_xmlHead}<Properties xmlns="http://schemas.openxmlformats.'
        'org/officeDocument/2006/extended-properties">'
        '<Application>GenTech Chat</Application>'
        '<Slides>${slides.length}</Slides></Properties>',
  );

  parts['_rels/.rels'] = _rels([
    ('rId1', '$_relBase/officeDocument', 'ppt/presentation.xml'),
    (
      'rId2',
      'http://schemas.openxmlformats.org/package/2006/relationships/'
          'metadata/core-properties',
      'docProps/core.xml',
    ),
    ('rId3', '$_relBase/extended-properties', 'docProps/app.xml'),
  ]);
  parts['[Content_Types].xml'] =
      '${_xmlHead}<Types xmlns="http://schemas.openxmlformats.org/'
      'package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.'
      'openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '${overrides.join()}</Types>';

  final archive = Archive();
  // [Content_Types] первым, как принято в OOXML-пакетах.
  final names = parts.keys.toList()
    ..sort((a, b) {
      if (a == '[Content_Types].xml') return -1;
      if (b == '[Content_Types].xml') return 1;
      return a.compareTo(b);
    });
  for (final name in names) {
    archive.addFile(ArchiveFile.string(name, parts[name]!));
  }
  final bytes = ZipEncoder().encode(archive);
  return (bytes: Uint8List.fromList(bytes), slideCount: slides.length);
}

/// Текст слайдов без заметок — для запасного PDF-генератора,
/// который печатает markdown как есть: заметки докладчика на
/// слайд PDF не попадают и запасным путём.
String presentationTextWithoutNotes(
  String text, {
  String fallbackTitle = 'Презентация',
}) {
  final slides = parsePresentationSlides(text, fallbackTitle: fallbackTitle);
  return slides
      .map(
        (s) => <String>[
          '## ${s.title}',
          for (final b in s.bullets) '- $b',
        ].join('\n'),
      )
      .join('\n\n');
}

/// Кодировка для тестов/диагностики: части пакета по именам.
Map<String, String> presentationPptxParts(Uint8List bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  return <String, String>{
    for (final f in archive.files)
      if (!f.name.endsWith('/')) f.name: utf8.decode(f.content as List<int>),
  };
}
