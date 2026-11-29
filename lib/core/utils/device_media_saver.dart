// Copyright (c) 2026 Minkail. All rights reserved.
//
// J3-download-mediastore: сохранение скачанного медиа с регистрацией в
// системной галерее (MediaStore на Android).
//
// ПРИЧИНА БАГА: байты писались raw File.writeAsBytes в
// /storage/emulated/0/Download без уведомления MediaScannerConnection /
// MediaStore. На Android 10+ файл, записанный напрямую в общее хранилище,
// НЕ индексируется — галерея системы его не показывает (пользователь
// находил ролик только файловым менеджером).
//
// РЕШЕНИЕ: пакет gal — Gal.putVideo/putImage делает insert в MediaStore,
// файл появляется в галерее сразу, без пересканирования. Если галерея
// недоступна (нет реализации плагина/прав/места), сохраняются прежние
// фолбэки (raw Downloads -> FilePicker -> Downloads/Documents), а флаг
// DeviceMediaSaveResult.inGallery даёт UI повод показать ЧЕСТНОЕ
// сообщение («в галерею не добавлено»), а не ложное «сохранено».

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';

/// Результат сохранения медиа на устройство.
class DeviceMediaSaveResult {
  /// Файл успешно сохранён (в галерею либо на диск).
  final bool saved;

  /// Файл зарегистрирован в системной галерее (MediaStore): галерея
  /// системы видит его без пересканирования.
  final bool inGallery;

  /// Путь сохранённого файла (пуст, если сохранение шло через галерею).
  final String path;

  /// Имя сохранённого файла.
  final String fileName;

  const DeviceMediaSaveResult({
    required this.saved,
    required this.inGallery,
    required this.path,
    required this.fileName,
  });
}

/// Хук сохранения в системную галерею: в проде — пакет gal (insert в
/// MediaStore на Android, библиотека Photos на iOS/macOS); в тестах
/// подменяется моком — это гейт того, что путь сохранения уведомляет
/// галерею (J3-T-VIDEO-GALLERY / J3-T-IMAGE-GALLERY).
///
/// Возвращает true, если медиа принято галереей.
Future<bool> Function(
  Uint8List bytes, {
  required String fileName,
  required bool isVideo,
}) saveToGalleryHook = _saveToGalleryViaGal;

/// Продовая реализация хука: пакет gal.
///
/// Пишет байты во временный файл с исходным именем (расширение нужно
/// gal для проверки формата), затем putVideo/putImage — insert в
/// MediaStore. Временный файл удаляется при любом исходе.
Future<bool> _saveToGalleryViaGal(
  Uint8List bytes, {
  required String fileName,
  required bool isVideo,
}) async {
  File? tmp;
  try {
    final dir = await getTemporaryDirectory();
    tmp = File('${dir.path}/$fileName');
    await tmp.writeAsBytes(bytes, flush: true);
    if (isVideo) {
      await Gal.putVideo(tmp.path);
    } else {
      await Gal.putImage(tmp.path);
    }
    try {
      await tmp.delete();
    } catch (_) {}
    return true;
  } on GalException {
    // Нет доступа / нет места / формат не поддержан — фолбэк на запись
    // файла на диск с честным сообщением пользователю.
    await _safeDeleteTmp(tmp);
    return false;
  } catch (_) {
    // В тестовом окружении и на платформах без реализации плагина —
    // MissingPluginException и пр.: галерея недоступна, файл сохраняем
    // на диск прежними фолбэками.
    await _safeDeleteTmp(tmp);
    return false;
  }
}

Future<void> _safeDeleteTmp(File? tmp) async {
  if (tmp == null) return;
  try {
    if (await tmp.exists()) await tmp.delete();
  } catch (_) {}
}

/// Сохраняет видео (галерея MediaStore -> Downloads -> FilePicker ->
/// path_provider).
Future<DeviceMediaSaveResult> saveVideoBytesToDevice({
  required Uint8List bytes,
  required String fileName,
}) =>
    saveMediaBytesToDevice(bytes: bytes, fileName: fileName, isVideo: true);

/// Сохраняет изображение (галерея MediaStore -> Downloads -> FilePicker
/// -> path_provider).
Future<DeviceMediaSaveResult> saveImageBytesToDevice({
  required Uint8List bytes,
  required String fileName,
}) =>
    saveMediaBytesToDevice(bytes: bytes, fileName: fileName, isVideo: false);

/// Сохраняет медиа (картинку/видео) на устройство:
/// 1) приоритет — системная галерея (insert в MediaStore через gal):
///    файл сразу виден в галерее без пересканирования (Android 10+);
/// 2) фолбэки: raw-запись в Downloads (Android), системный диалог
///    сохранения (FilePicker), Downloads/Documents (path_provider).
///
/// При недоступной галерее файл всё равно сохраняется на диск, а
/// [DeviceMediaSaveResult.inGallery] == false даёт UI повод показать
/// честное сообщение (не ложное «сохранено в галерею»).
Future<DeviceMediaSaveResult> saveMediaBytesToDevice({
  required Uint8List bytes,
  required String fileName,
  required bool isVideo,
}) async {
  if (bytes.isEmpty) {
    return DeviceMediaSaveResult(
      saved: false,
      inGallery: false,
      path: '',
      fileName: fileName,
    );
  }
  try {
    if (await saveToGalleryHook(
      bytes,
      fileName: fileName,
      isVideo: isVideo,
    )) {
      return DeviceMediaSaveResult(
        saved: true,
        inGallery: true,
        path: '',
        fileName: fileName,
      );
    }
  } catch (_) {
    // Хук не должен ломать сохранение — продолжаем фолбэки.
  }

  final pickerType = isVideo ? FileType.video : FileType.image;
  var savedPath = '';
  if (Platform.isAndroid) {
    try {
      final dlDir = Directory('/storage/emulated/0/Download');
      if (await dlDir.exists()) {
        final outFile = File('${dlDir.path}/$fileName');
        await outFile.writeAsBytes(bytes, flush: true);
        savedPath = outFile.path;
      }
    } catch (_) {
      savedPath = '';
    }
  }

  if (savedPath.isEmpty) {
    try {
      final picked = await FilePicker.platform.saveFile(
        dialogTitle: isVideo ? 'Сохранить видео' : 'Сохранить изображение',
        fileName: fileName,
        type: pickerType,
        bytes: bytes,
      );
      if (picked != null && picked.isNotEmpty) {
        final f = File(picked);
        if (!await f.exists() || await f.length() == 0) {
          await f.writeAsBytes(bytes, flush: true);
        }
        savedPath = picked;
      }
    } catch (_) {
      savedPath = '';
    }
  }

  if (savedPath.isEmpty) {
    final dir = await getDownloadsDirectory() ??
        await getApplicationDocumentsDirectory();
    final outFile = File('${dir.path}/$fileName');
    await outFile.writeAsBytes(bytes, flush: true);
    savedPath = outFile.path;
  }

  return DeviceMediaSaveResult(
    saved: savedPath.isNotEmpty,
    inGallery: false,
    path: savedPath,
    fileName: fileName,
  );
}
