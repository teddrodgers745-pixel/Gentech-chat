// Локальный плагин GenTech Chat: сохранение файла в публичную
// папку Download/GenTech через MediaStore Downloads (Android 10+,
// без разрешений). На Android ниже 10 и других платформах канала
// нет или он возвращает null — вызывающий код уходит в фолбэк
// в папку приложения.

import 'dart:typed_data';

import 'package:flutter/services.dart';

class GentechDownloads {
  static const MethodChannel _channel = MethodChannel('app.gentech/downloads');

  /// Сохраняет [bytes] как Download/GenTech/[fileName].
  /// Возвращает человеческий путь вида «Download/GenTech/имя.pdf»
  /// (с фактическим именем, если MediaStore переименовал дубль)
  /// или null, если публичная папка недоступна.
  static Future<String?> saveToDownloads({
    required String fileName,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'saveToDownloads',
      <String, dynamic>{
        'fileName': fileName,
        'mimeType': mimeType,
        'bytes': bytes,
      },
    );
    return result?['path'] as String?;
  }
}
