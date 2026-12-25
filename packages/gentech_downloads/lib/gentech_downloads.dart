// Локальный плагин GenTech Chat: сохранение файла в публичную
// папку Download/GenTech через MediaStore Downloads (Android 10+,
// без разрешений) и рендер страниц PDF системным PdfRenderer для
// встроенного просмотрщика файла (L36). На Android ниже 10 и
// других платформах канала нет или он возвращает null —
// вызывающий код уходит в фолбэк в папку приложения / честно
// показывает ошибку рендера.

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

  /// Число страниц PDF по пути файла (PdfRenderer). Бросает
  /// PlatformException, если файл не открывается как PDF.
  static Future<int> pdfPageCount(String path) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'pdfPageCount',
      <String, dynamic>{'path': path},
    );
    final count = result?['pageCount'];
    if (count is! num || count <= 0) {
      throw StateError('PdfRenderer не отдал число страниц');
    }
    return count.toInt();
  }

  /// PNG одной страницы PDF шириной около [width] пикселей.
  /// Страница нумеруется с нуля. Рендер локальный, файл никуда
  /// не отправляется.
  static Future<Uint8List> pdfRenderPage({
    required String path,
    required int page,
    required int width,
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'pdfRenderPage',
      <String, dynamic>{'path': path, 'page': page, 'width': width},
    );
    final bytes = result?['bytes'];
    if (bytes is! Uint8List || bytes.isEmpty) {
      throw StateError('PdfRenderer не отдал страницу');
    }
    return bytes;
  }
}
