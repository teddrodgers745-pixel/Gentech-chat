// Copyright (c) 2026 Minkail. All rights reserved.

// Сохранение экспорта Canvas туда, где пользователь файл найдёт:
// публичная папка Download/GenTech через MediaStore (Android 10+,
// без разрешений). Раньше экспорт писался в
// Documents/GenTech/files внутри песочницы приложения — в обычном
// файловом менеджере и папке Download его не было видно (живой
// тест Tedd: «у меня в обычной папке download нет этого md файла»).
// Если MediaStore недоступен (старый Android, не Android, отказ) —
// фолбэк в прежнюю папку приложения, а снек честно показывает
// точный путь в обоих случаях.

import 'dart:io';
import 'dart:typed_data';

typedef CanvasDownloadsSaver = Future<String?> Function({
  required String fileName,
  required String mimeType,
  required Uint8List bytes,
});

class CanvasExportSaved {
  /// Путь для показа пользователю: «Download/GenTech/имя.pdf» для
  /// публичной папки или полный путь фолбэка.
  final String path;
  final bool inPublicDownloads;

  const CanvasExportSaved(this.path, {required this.inPublicDownloads});
}

Future<CanvasExportSaved> saveCanvasExport({
  required String fileName,
  required String mimeType,
  required Uint8List bytes,
  required CanvasDownloadsSaver downloadsSaver,
  required Future<Directory> Function() fallbackDirectory,
}) async {
  try {
    final path = await downloadsSaver(
      fileName: fileName,
      mimeType: mimeType,
      bytes: bytes,
    );
    if (path != null && path.isNotEmpty) {
      return CanvasExportSaved(path, inPublicDownloads: true);
    }
  } catch (_) {
    // MediaStore отказал или плагина нет на платформе — фолбэк ниже,
    // файл важнее места.
  }
  final dir = await fallbackDirectory();
  await dir.create(recursive: true);
  var file = File('${dir.path}/$fileName');
  if (await file.exists()) {
    final dot = fileName.lastIndexOf('.');
    final base = dot > 0 ? fileName.substring(0, dot) : fileName;
    final ext = dot > 0 ? fileName.substring(dot) : '';
    file = File(
      '${dir.path}/${base}_${DateTime.now().millisecondsSinceEpoch}$ext',
    );
  }
  await file.writeAsBytes(bytes, flush: true);
  return CanvasExportSaved(file.path, inPublicDownloads: false);
}

String canvasMimeTypeForFile(String fileName) {
  final dot = fileName.lastIndexOf('.');
  final ext = dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : '';
  return switch (ext) {
    'pdf' => 'application/pdf',
    'md' || 'markdown' => 'text/markdown',
    'html' || 'htm' => 'text/html',
    'json' => 'application/json',
    'csv' => 'text/csv',
    'pptx' => 'application/vnd.openxmlformats-officedocument.'
        'presentationml.presentation',
    'xml' => 'application/xml',
    'txt' ||
    'dart' ||
    'py' ||
    'js' ||
    'ts' ||
    'java' ||
    'kt' ||
    'c' ||
    'cpp' ||
    'h' ||
    'rs' ||
    'go' ||
    'sh' ||
    'yaml' ||
    'yml' ||
    'toml' ||
    'css' =>
      'text/plain',
    _ => 'application/octet-stream',
  };
}
