// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'canvas_document.dart';

/// Canvas v1: локальное хранение документов и версий.
///
/// Паттерн приложения — SharedPreferences с JSON-строкой на сущность
/// (как настройки и override-сторы). Документ Canvas невелик
/// (предел [kCanvasMaxChars] символов), версий держим не больше
/// [kCanvasMaxVersions] и суммарно не больше [kCanvasMaxStoredChars]
/// символов текста: старые версии честно обрезаются с начала,
/// текущая не трогается никогда.

const int kCanvasMaxVersions = 30;
const int kCanvasMaxStoredChars = 2000000;

/// Абстракция хранилища для тестов: перезапуск приложения в тесте —
/// новый [CanvasStore] поверх того же фейкового backend.
abstract class CanvasStorageBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

class SharedPreferencesCanvasBackend implements CanvasStorageBackend {
  const SharedPreferencesCanvasBackend();

  @override
  Future<String?> read(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  @override
  Future<void> write(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    final ok = await prefs.setString(key, value);
    // L47-аудит: незаписанные данные не должны рапортоваться
    // успехом — версии терялись молча.
    if (!ok) {
      throw StateError('Не удалось записать документ Canvas');
    }
  }
}

class CanvasStore {
  final CanvasStorageBackend _backend;

  CanvasStore([CanvasStorageBackend? backend])
      : _backend = backend ?? const SharedPreferencesCanvasBackend();

  static String _key(String docId) => 'canvas_doc_$docId';

  /// Документ по id или null, если его ещё не открывали / запись битая.
  /// Битая запись не роняет приложение: Canvas откроется заново из
  /// ответа модели.
  Future<CanvasDocument?> load(String docId) async {
    try {
      final raw = await _backend.read(_key(docId));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final doc =
          CanvasDocument.fromJson(Map<String, dynamic>.from(decoded));
      if (doc.id.isEmpty || doc.versions.isEmpty) return null;
      return doc;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(CanvasDocument doc) async {
    _trimVersions(doc);
    await _backend.write(_key(doc.id), jsonEncode(doc.toJson()));
  }

  /// Открыть документ ответа: существующий с версиями, если уже
  /// открывали, иначе создать из кандидата и сохранить.
  Future<CanvasDocument> openOrCreate({
    required String chatId,
    required String messageId,
    required CanvasCandidate candidate,
  }) async {
    final id = CanvasDocument.idFor(chatId, messageId);
    final existing = await load(id);
    if (existing != null) {
      // L60: документ создан до типов содержимого, а кандидат тип
      // знает (сообщение хранит его): дописываем тип, версии и
      // текст не трогаем.
      if (existing.contentType.isEmpty &&
          candidate.contentType.isNotEmpty) {
        existing.contentType = candidate.contentType;
        await save(existing);
      }
      return existing;
    }
    // L47-аудит: битая запись не затирается кандидатом молча —
    // сохраняем её копию рядом, чтобы версии можно было спасти.
    try {
      final raw = await _backend.read(_key(id));
      if (raw != null && raw.isNotEmpty) {
        await _backend.write('${_key(id)}_corrupt_backup', raw);
      }
    } catch (_) {}
    final doc = CanvasDocument.fromCandidate(
      chatId: chatId,
      messageId: messageId,
      candidate: candidate,
    );
    await save(doc);
    return doc;
  }

  /// Добавляет версию и сохраняет. Текст, совпадающий с текущей
  /// версией, новой версии не создаёт (ручное «сохранить» без правок
  /// не плодит дубли). Возвращает true, если версия добавлена.
  /// Документ длиннее [kCanvasMaxChars] отклоняется исключением —
  /// интерфейс показывает честную причину, хранилище не портится.
  Future<bool> appendVersion(
    CanvasDocument doc, {
    required String text,
    required String origin,
    DateTime? now,
  }) async {
    if (text.length > kCanvasMaxChars) {
      throw CanvasTooLargeException(text.length);
    }
    if (doc.versions.isNotEmpty && doc.text == text) return false;
    final before = List<CanvasVersion>.of(doc.versions);
    doc.versions.add(CanvasVersion(
      text: text,
      createdAt: now ?? DateTime.now(),
      origin: origin,
    ));
    try {
      await save(doc);
    } catch (_) {
      // L47-аудит: версия не всплывёт при следующем сохранении,
      // если UI честно сказал «не удалось».
      doc.versions
        ..clear()
        ..addAll(before);
      rethrow;
    }
    return true;
  }

  /// Откат к версии [index]: её текст становится новой версией с
  /// пометкой происхождения, история при этом не теряется.
  Future<bool> rollbackTo(
    CanvasDocument doc,
    int index, {
    DateTime? now,
  }) async {
    if (index < 0 || index >= doc.versions.length) return false;
    final target = doc.versions[index];
    if (target.text == doc.text) return false;
    final stamp = _formatStamp(target.createdAt);
    return appendVersion(
      doc,
      text: target.text,
      origin: 'Откат к версии от $stamp',
      now: now,
    );
  }

  void _trimVersions(CanvasDocument doc) {
    while (doc.versions.length > kCanvasMaxVersions) {
      doc.versions.removeAt(0);
    }
    var total = doc.versions.fold<int>(0, (sum, v) => sum + v.text.length);
    while (doc.versions.length > 1 && total > kCanvasMaxStoredChars) {
      total -= doc.versions.first.text.length;
      doc.versions.removeAt(0);
    }
  }

  static String _formatStamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.day)}.${two(t.month)} ${two(t.hour)}:${two(t.minute)}';
  }
}

class CanvasTooLargeException implements Exception {
  final int length;
  const CanvasTooLargeException(this.length);

  @override
  String toString() =>
      'Документ слишком большой для Canvas: $length символов '
      'при пределе $kCanvasMaxChars.';
}
