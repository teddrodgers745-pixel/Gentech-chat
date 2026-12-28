// Copyright (c) 2026 Minkail. All rights reserved.

// L34-file-card: метаданные готового файла, собранного приложением
// из документа Canvas и показанного карточкой в чате (Tedd,
// 2026-12-25: «И в самом чате появляется файл правильно?»).
//
// Сами байты лежат в приватной папке приложения ([localPath]),
// в сообщении хранятся только метаданные: имя, формат, размер,
// число страниц для PDF и хэш исходного текста документа. По хэшу
// карточка честно показывает, что документ в Canvas изменили после
// генерации, и предлагает пересобрать файл, а не подменяет его молча.

import 'dart:convert';

import 'package:crypto/crypto.dart';

class GeneratedFileMeta {
  /// Имя файла для пользователя и для Download («CRISPR-сегодня.pdf»).
  final String fileName;

  /// Код формата: 'pdf', 'md', 'txt', 'html' или расширение кода
  /// ('dart', 'py', ...). Совпадает с расширением [fileName].
  final String format;

  final String mimeType;
  final int sizeBytes;

  /// Число страниц PDF, если генератор его отдал; null — не показываем,
  /// а не выдумываем.
  final int? pageCount;

  /// Байты файла в приватной папке приложения. Переживает перезапуск;
  /// «Сохранить в Download» и «Поделиться» читают отсюда.
  final String localPath;

  /// SHA-256 текста документа, из которого собран файл.
  final String sourceHash;

  final DateTime createdAt;

  const GeneratedFileMeta({
    required this.fileName,
    required this.format,
    required this.mimeType,
    required this.sizeBytes,
    required this.localPath,
    required this.sourceHash,
    required this.createdAt,
    this.pageCount,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'fileName': fileName,
        'format': format,
        'mimeType': mimeType,
        'sizeBytes': sizeBytes,
        if (pageCount != null) 'pageCount': pageCount,
        'localPath': localPath,
        'sourceHash': sourceHash,
        'createdAt': createdAt.toIso8601String(),
      };

  /// Терпимый разбор: битая или неполная запись — null, карточка не
  /// показывается, чат не падает. Старые чаты поля не имеют вовсе.
  static GeneratedFileMeta? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = Map<String, dynamic>.from(raw);
    String str(String key) {
      final v = j[key];
      return v is String ? v : '';
    }

    final fileName = str('fileName');
    final format = str('format');
    final localPath = str('localPath');
    final sourceHash = str('sourceHash');
    final size = j['sizeBytes'];
    if (fileName.isEmpty ||
        format.isEmpty ||
        localPath.isEmpty ||
        sourceHash.isEmpty ||
        size is! num) {
      return null;
    }
    final pages = j['pageCount'];
    return GeneratedFileMeta(
      fileName: fileName,
      format: format,
      mimeType: str('mimeType').isEmpty
          ? 'application/octet-stream'
          : str('mimeType'),
      sizeBytes: size.toInt(),
      pageCount: pages is num && pages > 0 ? pages.toInt() : null,
      localPath: localPath,
      sourceHash: sourceHash,
      createdAt:
          DateTime.tryParse(str('createdAt')) ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// Хэш исходного текста документа для проверки устаревания файла.
String generatedFileSourceHash(String text) =>
    sha256.convert(utf8.encode(text)).toString();

/// Документ изменили после генерации файла.
bool isGeneratedFileStale(GeneratedFileMeta meta, String currentText) =>
    meta.sourceHash != generatedFileSourceHash(currentText);

/// Человеческая подпись формата для карточки и листа выбора.
String generatedFileFormatLabel(String format) {
  switch (format.trim().toLowerCase()) {
    case 'pdf':
      return 'PDF';
    case 'md':
    case 'markdown':
      return 'Markdown';
    case 'txt':
      return 'Текст';
    case 'html':
    case 'htm':
      return 'HTML';
    case 'docx':
      return 'DOCX';
    case 'xlsx':
      return 'XLSX';
    case 'pptx':
      return 'PPTX';
    case 'csv':
      return 'CSV';
    default:
      return format.trim().toUpperCase();
  }
}

/// Размер файла одной короткой строкой: «48 КБ», «1,2 МБ».
String generatedFileSizeLabel(int bytes) {
  if (bytes < 1024) return '$bytes Б';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.round()} КБ';
  final mb = kb / 1024;
  return '${mb.toStringAsFixed(1).replaceAll('.', ',')} МБ';
}

/// Подпись страниц с русским склонением: «1 страница», «3 страницы»,
/// «12 страниц».
String generatedFilePagesLabel(int pages) {
  final mod10 = pages % 10;
  final mod100 = pages % 100;
  if (mod10 == 1 && mod100 != 11) return '$pages страница';
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return '$pages страницы';
  }
  return '$pages страниц';
}

/// Подпись слайдов PPTX с русским склонением: «1 слайд»,
/// «3 слайда», «12 слайдов». pageCount у PPTX — число слайдов.
String generatedFileSlidesLabel(int slides) {
  final mod10 = slides % 10;
  final mod100 = slides % 100;
  if (mod10 == 1 && mod100 != 11) return '$slides слайд';
  if (mod10 >= 2 && mod10 <= 4 && (mod100 < 12 || mod100 > 14)) {
    return '$slides слайда';
  }
  return '$slides слайдов';
}

/// Подпись числа страниц/слайдов по формату файла.
String generatedFileCountLabel(String format, int count) =>
    format.trim().toLowerCase() == 'pptx'
        ? generatedFileSlidesLabel(count)
        : generatedFilePagesLabel(count);
