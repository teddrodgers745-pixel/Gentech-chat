// Локальный плагин GenTech Chat: сохранение файла в публичную
// папку Download/GenTech через MediaStore Downloads (Android 10+,
// без разрешений), рендер страниц PDF системным PdfRenderer для
// встроенного просмотрщика файла (L36), печать HTML в настоящий
// PDF локальным WebView (L42) и foreground service генерации с
// уведомлением (L42). На Android ниже 10 и других платформах
// канала нет или он возвращает null — вызывающий код уходит в
// фолбэк в папку приложения / честно показывает ошибку.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class GentechDownloads {
  static const MethodChannel _channel = MethodChannel('app.gentech/downloads');
  static int _printJobSeq = 0;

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
  /// L42+L44: печатает HTML в настоящий PDF печатным адаптером
  /// Chromium (PrintDocumentAdapter, A4, без системного диалога)
  /// и возвращает байты с числом страниц. JavaScript и внешние
  /// загрузки запрещены нативно: документ автономен, сети у
  /// печати нет. Ошибка печати — PlatformException, документ
  /// вызывающего кода не теряется.
  static Future<({Uint8List bytes, int? pageCount})> htmlToPdf({
    required String html,
    required String title,
    String? jobGroup,

    /// L61: альбомный A4 для PDF презентации (слайд на страницу);
    /// остальные документы — книжный A4 как раньше.
    bool landscape = false,
  }) async {
    // L54: ожидание в очереди и выполнение считаются раздельно:
    // нативный таймаут выполнения 60 с стартует с начала задания,
    // Dart ждёт очередь + выполнение (до 5 мин) и по истечении
    // отменяет именно это задание в нативной очереди, а не бросает
    // его висеть. Раньше Dart-таймаут 70 с от вызова убивал второе
    // задание, пока первое ещё печаталось.
    final jobId = 'print-${++_printJobSeq}';
    final result = await _channel
        .invokeMapMethod<String, dynamic>(
          'htmlToPdf',
          <String, dynamic>{
            'html': html,
            'title': title,
            'jobId': jobId,
            'jobGroup': jobGroup,
            'landscape': landscape,
          },
        )
        .timeout(const Duration(minutes: 5), onTimeout: () async {
          try {
            await _channel.invokeMethod<bool>(
                'cancelHtmlToPdf', <String, dynamic>{'jobId': jobId});
          } catch (_) {}
          throw TimeoutException('Печать в PDF заняла слишком долго');
        });
    final bytes = result?['bytes'];
    if (bytes is! Uint8List || bytes.isEmpty) {
      throw StateError('Печать HTML не отдала PDF');
    }
    // L43: битый/пустой результат карточку не подменяет.
    if (bytes.length < 5 ||
        String.fromCharCodes(bytes.sublist(0, 5)) != '%PDF-') {
      throw StateError('Печать HTML отдала не PDF');
    }
    final count = result?['pageCount'];
    return (
      bytes: bytes,
      pageCount: count is num && count > 0 ? count.toInt() : null,
    );
  }

  /// L46: настоящий разбор PDF через PDFBox-Android в плагине:
  /// ссылки-аннотации (включая сжатые объектные потоки
  /// Chromium/Skia, которые текстовый разбор не видит) и, если
  /// задан [query], совпадения поиска с координатами слов для
  /// подсветки в просмотрщике. Возвращает карты канала:
  /// {links: [...], hits: [...], hasText: bool}. Прямоугольники
  /// ссылок — в пунктах PDF, начало слева внизу; прямоугольники
  /// совпадений — слева сверху, как рендер страницы.
  static Future<Map<String, dynamic>?> pdfInspect({
    required String path,
    String? query,
  }) {
    // Без Future.timeout: нативный разбор в фоновом потоке,
    // а таймер в fake-async тестах вешал pumpAndSettle.
    return _channel.invokeMapMethod<String, dynamic>(
      'pdfInspect',
      <String, dynamic>{'path': path, 'query': query},
    );
  }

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

/// L49-A: секреты в Android Keystore.
///
/// Значение шифруется AES-256-GCM ключом, который генерируется и
/// живёт только внутри Android Keystore (alias gentech_secrets_v1,
/// не экспортируется); в приватном файле приложения лежит только
/// шифртекст с IV. На платформах без канала методы бросают
/// MissingPluginException — вызывающий код обязан считать хранилище
/// недоступным и НЕ писать секрет в plain SharedPreferences.
class GentechSecureSecrets {
  static const MethodChannel _channel = MethodChannel('app.gentech/downloads');

  /// Читает секрет по имени; null — секрета нет.
  static Future<String?> read(String name) =>
      _channel.invokeMethod<String>('secretRead', <String, dynamic>{
        'name': name,
      });

  /// Пишет секрет. true — нативная сторона подтвердила запись.
  static Future<bool> write(String name, String value) async {
    final ok = await _channel.invokeMethod<bool>(
      'secretWrite',
      <String, dynamic>{'name': name, 'value': value},
    );
    return ok ?? false;
  }

  /// Удаляет секрет. true — нативная сторона подтвердила удаление.
  static Future<bool> delete(String name) async {
    final ok = await _channel.invokeMethod<bool>(
      'secretDelete',
      <String, dynamic>{'name': name},
    );
    return ok ?? false;
  }
}

/// L42: foreground service на время активной генерации.
///
/// Одна служба и одно уведомление «GenTech генерирует ответ» на все
/// параллельные генерации по чатам: [sync] получает общее число
/// живых генераций, служба стартует при первой, обновляет счётчик
/// и останавливается при нуле, в простое не висит. Разрешение
/// уведомлений запрашивается один раз за процесс при первой
/// генерации; отказ службу не запускает и генерацию не ломает —
/// в фоне честно работает прежний прерванный ответ с «Продолжить».
class GenerationForegroundService {
  static const MethodChannel _channel = MethodChannel('app.gentech/downloads');

  static Future<void> _chain = Future<void>.value();
  static bool _running = false;
  static bool _permissionAsked = false;
  static bool _permissionGranted = false;

  /// Синхронизирует службу с числом живых генераций. Вызовы
  /// сериализуются: быстрые старт/стоп не гоняются между собой.
  static Future<void> sync(int activeGenerations) {
    _chain = _chain.then((_) => _sync(activeGenerations)).catchError((_) {});
    return _chain;
  }

  static Future<void> _sync(int activeGenerations) async {
    try {
      if (activeGenerations <= 0) {
        if (_running) {
          await _channel.invokeMethod<bool>(
            'generationService',
            <String, dynamic>{'count': 0},
          );
          _running = false;
        }
        return;
      }
      if (!_permissionGranted) {
        if (_permissionAsked) return;
        _permissionAsked = true;
        _permissionGranted =
            await _channel.invokeMethod<bool>('notificationPermission') ??
                false;
        if (!_permissionGranted) return;
      }
      final started = await _channel.invokeMethod<bool>(
        'generationService',
        <String, dynamic>{'count': activeGenerations},
      );
      _running = started ?? false;
    } catch (_) {
      // Канала нет (не Android/тесты) или система запретила старт:
      // генерация продолжается, фон деградирует до L41.
      _running = false;
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _chain = Future<void>.value();
    _running = false;
    _permissionAsked = false;
    _permissionGranted = false;
  }

  @visibleForTesting
  static bool get runningForTest => _running;
}
