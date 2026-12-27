// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/artifact.dart';
import '../security/endpoint_policy.dart';
import 'artifact_repository.dart';

/// Материализация артефактов: скачивание изображения по URL из ответа
/// провайдера в локальный файл (Documents/GenTech/images).
///
/// Зачем: ссылки на картинки у провайдеров часто временные (истекают
/// через часы), а чат хранится долго. Локальная копия гарантирует, что
/// сгенерированное изображение останется видимым в истории.
///
/// L1-video-player-init-timeout: молчаливые отказы materializeVideo
/// (без единого лога) не позволяли понять, почему скачивание видео не
/// удалось: не-200 статус, пустое тело, превышение лимита, неподходящий
/// Content-Type, таймаут или ошибка записи. Теперь каждая причина
/// пишется в debugPrint; поведение для вызывающего кода НЕ изменилось
/// (null -> fallback на удалённый URL).
///
/// R-MEDIA-1: materializeVideo принимает [headers] — готовое видео
/// RouterAI (GET /api/v1/videos/{id}/content) требует
/// Authorization: Bearer, без него routerai.ru отвечает 401.
///
/// L3-routerai-video-load: materializeVideo принимает опциональный
/// [onHttpStatus] — HTTP-статус ответа скачивания доносится вызывающему
/// коду, чтобы ошибка называла СТАДИЮ («загрузка файла, HTTP 401»),
/// а не общее «не удалось».
///
/// A2-4-retry: materializeVideo дополнительно принимает [onFailure] —
/// реальную причину неудачного скачивания (нет ответа / 200 с не-видео
/// телом / пустое тело / превышение лимита), чтобы карточка ошибки
/// называла причину, а не только HTTP-код.
abstract final class ArtifactMaterializer {
  static const Duration _timeout = Duration(seconds: 90);

  /// Верхний предел размера скачиваемого файла.
  static const int _maxBytes = 25 * 1024 * 1024;

  /// Скачивает [url] и сохраняет содержимое в Documents/GenTech/images.
  /// Возвращает абсолютный путь файла либо null: сеть недоступна, ответ
  /// не похож на изображение, ошибка записи. Вызывающий код в случае
  /// null продолжает работать с исходной ссылкой.
  static Future<String?> materialize(
    String url, {
    http.Client? client,
    String prompt = '',
    String modelId = '',
    double? cost,
  }) async {
    final trimmed = url.trim();
    if (trimmed.startsWith('data:')) {
      return materializeDataUrl(
        trimmed,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
    }
    final u = Uri.tryParse(trimmed);
    if (u == null || (u.scheme != 'http' && u.scheme != 'https')) return null;
    final own = client == null;
    final c = client ?? http.Client();
    try {
      final resp = await c.get(u).timeout(_timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      final bytes = resp.bodyBytes;
      if (bytes.isEmpty || bytes.length > _maxBytes) return null;
      if (!_looksLikeImage(bytes)) return null;
      final docs = await getApplicationDocumentsDirectory();
      final folder = Directory('${docs.path}/GenTech/images');
      await folder.create(recursive: true);
      final file = File(
        '${folder.path}/img_${DateTime.now().millisecondsSinceEpoch}'
        '${_extFrom(resp)}',
      );
      await file.writeAsBytes(bytes, flush: true);
      await registerImage(
        file.path,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
      return file.path;
    } catch (_) {
      return null;
    } finally {
      if (own) c.close();
    }
  }

  /// Сохраняет строку вида data:image/...;base64,... в локальный файл
  /// Documents/GenTech/images. Возвращает путь файла либо null, если
  /// строка не является data URL изображения, декодирование не удалось
  /// или содержимое не похоже на картинку.
  static Future<String?> materializeDataUrl(
    String dataUrl, {
    String prompt = '',
    String modelId = '',
    double? cost,
  }) async {
    final m = RegExp(
      r'^data:image/([a-zA-Z0-9.+-]+);base64,(.+)$',
      dotAll: true,
    ).firstMatch(dataUrl.trim());
    if (m == null) return null;
    final mime = m.group(1)!.toLowerCase();
    final raw = m.group(2)!.replaceAll(RegExp(r'\s'), '');
    if (raw.isEmpty) return null;
    final bytes = base64Decode(raw);
    if (bytes.isEmpty || bytes.length > _maxBytes) return null;
    if (!_looksLikeImage(bytes)) return null;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final folder = Directory('${docs.path}/GenTech/images');
      await folder.create(recursive: true);
      final file = File(
        '${folder.path}/img_${DateTime.now().millisecondsSinceEpoch}'
        '${_extFromMime(mime)}',
      );
      await file.writeAsBytes(bytes, flush: true);
      await registerImage(
        file.path,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// Регистрирует сохранённое изображение в [ArtifactRepository]:
  /// артефакт попадает в JSON-индекс галереи. Ошибка регистрации
  /// не влияет на результат материализации.
  static Future<void> registerImage(
    String path, {
    String prompt = '',
    String modelId = '',
    double? cost,
  }) async {
    try {
      await ArtifactRepository.instance.register(Artifact(
        id: _newId(),
        kind: Artifact.kindImage,
        localPath: path,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      ));
    } catch (_) {}
  }

  /// Регистрирует сохранённое видео в [ArtifactRepository].
  static Future<void> registerVideo(
    String path, {
    String prompt = '',
    String modelId = '',
    double? cost,
  }) async {
    try {
      await ArtifactRepository.instance.register(Artifact(
        id: _newId(),
        kind: Artifact.kindVideo,
        localPath: path,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      ));
    } catch (_) {}
  }

  /// Локальный генератор идентификаторов артефактов: микросекундная
  /// метка времени плюс счётчик — без внешних зависимостей.
  static int _idSeq = 0;
  static String _newId() {
    _idSeq++;
    return 'art_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
        '_$_idSeq';
  }

  /// Расширение файла по mime-типу из data URL; по умолчанию .png.
  static String _extFromMime(String mime) {
    if (mime.contains('jpeg') || mime.contains('jpg')) return '.jpg';
    if (mime.contains('webp')) return '.webp';
    if (mime.contains('gif')) return '.gif';
    if (mime.contains('bmp')) return '.bmp';
    return '.png';
  }

  /// По магическим байтам: PNG, JPEG, GIF, BMP и WEBP (RIFF....WEBP).
  /// Защита от сохранения HTML-страницы ошибки как картинки.
  static bool _looksLikeImage(List<int> b) {
    if (b.length < 4) return false;
    if (b[0] == 0x89 && b[1] == 0x50) return true; // PNG
    if (b[0] == 0xFF && b[1] == 0xD8) return true; // JPEG
    if (b[0] == 0x47 && b[1] == 0x49) return true; // GIF
    if (b[0] == 0x42 && b[1] == 0x4D) return true; // BMP
    if (b.length >= 12 &&
        b[0] == 0x52 && b[1] == 0x49 && // 'RI'
        b[8] == 0x57 && b[9] == 0x45) {
      return true; // WEBP (RIFF....WEBP)
    }
    return false;
  }

  /// Расширение по Content-Type, затем по пути URL; по умолчанию .png.
  static String _extFrom(http.Response resp) {
    final ct = (resp.headers['content-type'] ?? '').toLowerCase();
    if (ct.contains('jpeg') || ct.contains('jpg')) return '.jpg';
    if (ct.contains('webp')) return '.webp';
    if (ct.contains('gif')) return '.gif';
    final path = resp.request?.url.path.toLowerCase() ?? '';
    for (final e in const ['.png', '.jpg', '.jpeg', '.webp', '.gif']) {
      if (path.endsWith(e)) return e == '.jpeg' ? '.jpg' : e;
    }
    return '.png';
  }

  // ---------- видео ----------

  /// Таймаут и лимит размера для видео (ролики заметно больше картинок).
  static const Duration _videoTimeout = Duration(seconds: 300);
  static const int _maxVideoBytes = 200 * 1024 * 1024;

  /// Скачивает видео [url] и сохраняет в Documents/GenTech/videos.
  /// Возвращает абсолютный путь файла либо null: сеть недоступна,
  /// содержимое не похоже на видео, ошибка записи.
  ///
  /// L1-video-player-init-timeout: каждая причина отказа пишется в лог
  /// (debugPrint) — HTTP-статус, Content-Type, размер тела, истёкший
  /// таймаут, ошибка записи. Поведение для вызывающего кода не
  /// изменилось: null -> вызывающий код продолжает работать с
  /// исходной удалённой ссылкой.
  ///
  /// R-MEDIA-1: [headers] передаются в GET (Authorization для
  /// content-эндпоинта RouterAI); null — запрос без заголовков,
  /// прежний контракт.
  ///
  /// L3-routerai-video-load: [onHttpStatus] вызывается сразу после
  /// получения ответа со статусом и Content-Type — вызывающий код
  /// строит текст ошибки стадии скачивания (например «HTTP 401»).
  /// Не вызывается при сетевом сбое/таймауте — статуса нет.
  ///
  /// A2-4-retry: [onFailure] вызывается для каждой причины отказа —
  /// вызывающий код получает человекочитаемую причину для текста
  /// карточки, debugSnippets и JSONL-журнала.
  static Future<String?> materializeVideo(
    String url, {
    http.Client? client,
    String prompt = '',
    String modelId = '',
    double? cost,
    Map<String, String>? headers,
    void Function(int statusCode, String contentType)? onHttpStatus,
    void Function(String reason)? onFailure,
  }) async {
    final trimmed = url.trim();
    if (trimmed.startsWith('data:')) {
      final path = await _materializeVideoDataUrl(
        trimmed,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
      if (path == null) {
        onFailure?.call('data URL видео декодировать не удалось');
      }
      return path;
    }
    final u = Uri.tryParse(trimmed);
    if (u == null || (u.scheme != 'http' && u.scheme != 'https')) {
      onFailure?.call('некорректная ссылка на видео');
      return null;
    }
    final own = client == null;
    final c = client ?? http.Client();
    try {
      // L49-A: редиректы обрабатываются вручную. Секретные заголовки
      // остаются только на том же origin; переход на другой хост
      // (CDN провайдера) идёт уже без Authorization.
      var currentUri = u;
      var currentHeaders = headers ?? const <String, String>{};
      http.Response resp;
      var redirects = 0;
      while (true) {
        final request = http.Request('GET', currentUri)
          ..followRedirects = false
          ..headers.addAll(currentHeaders);
        resp = await c
            .send(request)
            .then(http.Response.fromStream)
            .timeout(_videoTimeout);
        final location = resp.headers['location']?.trim() ?? '';
        final isRedirect = resp.statusCode == 301 ||
            resp.statusCode == 302 ||
            resp.statusCode == 303 ||
            resp.statusCode == 307 ||
            resp.statusCode == 308;
        if (!isRedirect || location.isEmpty || redirects >= 3) break;
        final next = currentUri.resolve(location);
        if ((next.scheme != 'http' && next.scheme != 'https') ||
            next.host.isEmpty ||
            next.userInfo.isNotEmpty) {
          break;
        }
        if (!EndpointPolicy.sameOrigin(
          currentUri.toString(),
          next.toString(),
        )) {
          currentHeaders = <String, String>{
            for (final e in currentHeaders.entries)
              if (!EndpointPolicy.isSecretHeaderName(e.key)) e.key: e.value,
          };
        }
        currentUri = next;
        redirects++;
      }
      final ct = (resp.headers['content-type'] ?? '').toLowerCase();
      // L3-routerai-video-load: статус скачивания доносится вызывающему
      // коду (стадия «загрузка файла») до любой обработки ответа.
      onHttpStatus?.call(resp.statusCode, ct);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        debugPrint(
          '[ArtifactMaterializer] materializeVideo: HTTP '
          '${resp.statusCode} (content-type: ${ct.isEmpty ? '<нет>' : ct}) '
          'для ${u.host}${u.path} — возвращаю null',
        );
        onFailure?.call('сервер вернул код ${resp.statusCode}');
        return null;
      }
      final bytes = resp.bodyBytes;
      if (bytes.isEmpty) {
        debugPrint(
          '[ArtifactMaterializer] materializeVideo: пустое тело ответа '
          '(HTTP ${resp.statusCode}, content-type: '
          '${ct.isEmpty ? '<нет>' : ct}) для ${u.host}${u.path} — '
          'возвращаю null',
        );
        onFailure?.call(
          'сервер вернул код ${resp.statusCode}, но тело ответа пустое',
        );
        return null;
      }
      if (bytes.length > _maxVideoBytes) {
        debugPrint(
          '[ArtifactMaterializer] materializeVideo: файл слишком большой '
          '(${bytes.length} байт > лимита $_maxVideoBytes) для '
          '${u.host}${u.path} — возвращаю null',
        );
        onFailure?.call(
          'файл больше лимита (${_maxVideoBytes ~/ (1024 * 1024)} МБ)',
        );
        return null;
      }
      if (!_looksLikeVideo(bytes, resp)) {
        debugPrint(
          '[ArtifactMaterializer] materializeVideo: содержимое не похоже '
          'на видео (content-type: ${ct.isEmpty ? '<нет>' : ct}, первые '
          'байты: ${_firstBytesHex(bytes)}) для ${u.host}${u.path} — '
          'возвращаю null',
        );
        onFailure?.call(
          'сервер вернул код ${resp.statusCode}, '
          'но содержимое не является видео',
        );
        return null;
      }
      final docs = await getApplicationDocumentsDirectory();
      final folder = Directory('${docs.path}/GenTech/videos');
      await folder.create(recursive: true);
      final file = File(
        '${folder.path}/vid_${DateTime.now().millisecondsSinceEpoch}'
        '${_videoExt(resp, trimmed)}',
      );
      await file.writeAsBytes(bytes, flush: true);
      await registerVideo(
        file.path,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
      return file.path;
    } on TimeoutException {
      debugPrint(
        '[ArtifactMaterializer] materializeVideo: истёк таймаут '
        '${_videoTimeout.inSeconds}s скачивания ${u.host}${u.path} — '
        'возвращаю null',
      );
      onFailure?.call(
        'нет ответа от сервера (таймаут ${_videoTimeout.inSeconds} с)',
      );
      return null;
    } catch (e, st) {
      // L1: раньше здесь было молчаливое `catch (_) { return null; }` —
      // причина падения скачивания (сеть, DNS, ошибка записи) была
      // невидима ни в логе, ни в debugSnippets.
      debugPrint(
        '[ArtifactMaterializer] materializeVideo: ошибка скачивания/'
        'записи ${u.host}${u.path}: $e\n$st',
      );
      onFailure?.call('ошибка скачивания или записи файла: $e');
      return null;
    } finally {
      if (own) c.close();
    }
  }

  /// Первые байты ответа в hex — для диагностики «не похоже на видео».
  static String _firstBytesHex(List<int> b) {
    final n = b.length < 16 ? b.length : 16;
    return b
        .sublist(0, n)
        .map((x) => x.toRadixString(16).padLeft(2, '0'))
        .join(' ');
  }

  /// Сохраняет data URL вида data:video/mp4;base64,... в локальный файл.
  static Future<String?> _materializeVideoDataUrl(
    String dataUrl, {
    String prompt = '',
    String modelId = '',
    double? cost,
  }) async {
    final m = RegExp(
      r'^data:video/([a-zA-Z0-9.+-]+);base64,(.+)$',
      dotAll: true,
    ).firstMatch(dataUrl.trim());
    if (m == null) return null;
    final mime = m.group(1)!.toLowerCase();
    final raw = m.group(2)!.replaceAll(RegExp(r'\s'), '');
    if (raw.isEmpty) return null;
    List<int> bytes;
    try {
      bytes = base64Decode(raw);
    } catch (_) {
      return null;
    }
    if (bytes.isEmpty || bytes.length > _maxVideoBytes) return null;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final folder = Directory('${docs.path}/GenTech/videos');
      await folder.create(recursive: true);
      final file = File(
        '${folder.path}/vid_${DateTime.now().millisecondsSinceEpoch}'
        '${_videoExtFromMime(mime)}',
      );
      await file.writeAsBytes(bytes, flush: true);
      await registerVideo(
        file.path,
        prompt: prompt,
        modelId: modelId,
        cost: cost,
      );
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// Похоже ли содержимое на видеофайл: mp4-магия 'ftyp' на смещении 4,
  /// либо Content-Type с video/mp4/octet-stream.
  static bool _looksLikeVideo(List<int> b, http.Response resp) {
    if (b.length >= 12 &&
        b[4] == 0x66 && // 'f'
        b[5] == 0x74 && // 't'
        b[6] == 0x79 && // 'y'
        b[7] == 0x70) {
      return true; // 'ftyp'
    }
    final ct = (resp.headers['content-type'] ?? '').toLowerCase();
    return ct.contains('video') ||
        ct.contains('mp4') ||
        ct.contains('octet-stream');
  }

  static String _videoExtFromMime(String mime) {
    if (mime.contains('webm')) return '.webm';
    if (mime.contains('quicktime') || mime.contains('mov')) return '.mov';
    return '.mp4';
  }

  /// Расширение по Content-Type, затем по пути URL; по умолчанию .mp4.
  static String _videoExt(http.Response resp, String url) {
    final ct = (resp.headers['content-type'] ?? '').toLowerCase();
    if (ct.contains('webm')) return '.webm';
    if (ct.contains('quicktime')) return '.mov';
    final path = url.split('?').first.toLowerCase();
    for (final e in const ['.mp4', '.webm', '.mov']) {
      if (path.endsWith(e)) return e;
    }
    return '.mp4';
  }

  // ---------- R-AUDIO-1: аудио ----------

  /// Тестовый оверрайд каталога документов: unit-тесты исполняются без
  /// платформенных каналов path_provider. null — обычный путь
  /// (getApplicationDocumentsDirectory).
  static String? documentsDirOverride;

  static const int _maxAudioBytes = 50 * 1024 * 1024;

  static int _audioSeq = 0;

  /// Сохраняет синтезированное аудио (TTS RouterAI) в
  /// Documents/GenTech/audio и возвращает абсолютный путь файла
  /// (GenCompleted.localPath -> медиа-часть сообщения чата) либо null
  /// (пустые данные, превышение лимита, ошибка записи).
  static Future<String?> materializeAudioBytes(
    List<int> bytes, {
    required String ext,
    String prompt = '',
    String modelId = '',
  }) async {
    final data = bytes;
    if (data.isEmpty || data.length > _maxAudioBytes) return null;
    final clean =
        ext.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    try {
      final docsPath = documentsDirOverride ??
          (await getApplicationDocumentsDirectory()).path;
      final folder = Directory('$docsPath/GenTech/audio');
      await folder.create(recursive: true);
      _audioSeq++;
      final file = File(
        '${folder.path}/audio_${DateTime.now().millisecondsSinceEpoch}'
        '_$_audioSeq.${clean.isEmpty ? 'mp3' : clean}',
      );
      await file.writeAsBytes(data, flush: true);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// Оборачивает сырой PCM (16 бит, mono) в 44-байтный WAV-контейнер:
  /// google/gemini-*-tts отдают только pcm 24 кГц, heygen-voice-1* —
  /// 44.1 кГц (доки RouterAI «Форматы вывода»). Без WAV-заголовка
  /// сырой байтовый поток не проигрывается плеером.
  ///
  /// R-AUDIO-1-fix-analyze (CI run 47569970964, Analyze Code):
  /// BytesBuilder теперь импортируется ЯВНО из dart:typed_data —
  /// неявное использование через dart:io deprecated
  /// («The ability to import 'BytesBuilder' indirectly is deprecated»).
  static List<int> wrapPcmInWav(
    List<int> pcm, {
    int sampleRate = 24000,
    int channels = 1,
    int bitsPerSample = 16,
  }) {
    final dataLen = pcm.length;
    final bytesPerSample = bitsPerSample ~/ 8;
    final byteRate = sampleRate * channels * bytesPerSample;
    final blockAlign = channels * bytesPerSample;
    final out = BytesBuilder();
    out.add(ascii.encode('RIFF'));
    out.add(_u32(36 + dataLen));
    out.add(ascii.encode('WAVE'));
    out.add(ascii.encode('fmt '));
    out.add(_u32(16));
    out.add(_u16(1)); // PCM
    out.add(_u16(channels));
    out.add(_u32(sampleRate));
    out.add(_u32(byteRate));
    out.add(_u16(blockAlign));
    out.add(_u16(bitsPerSample));
    out.add(ascii.encode('data'));
    out.add(_u32(dataLen));
    out.add(pcm);
    return out.toBytes();
  }

  static List<int> _u32(int v) =>
      <int>[v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255];

  static List<int> _u16(int v) => <int>[v & 255, v >> 8];
}
