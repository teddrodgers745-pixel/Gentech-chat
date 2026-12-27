// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../security/secure_secret_store.dart';

/// Запись асинхронной задачи генерации (видео или изображения), которая
/// переживает перезапуск приложения: идентификатор задачи у провайдера,
/// адрес и ключ провайдера, модель, промпт и текущий прогресс. Хранится
/// в SharedPreferences, чтобы после перезапуска опрос можно было
/// продолжить с того же места.
class AsyncJobRecord {
  /// Вид задачи: генерация изображения (I1-image-job-persistence).
  static const String kindImage = 'image';

  /// Вид задачи: видео. Значение по умолчанию — записи без kind
  /// (старый формат SharedPreferences) читаются как видео.
  static const String kindVideo = 'video';

  /// Вид задачи: ПРЕРВАННЫЙ синхронный запрос генерации изображения
  /// (L4-routerai-image-restore).
  ///
  /// RouterAI-картинка идёт через синхронный POST {base}/images (R-MEDIA-1):
  /// задач и jobId у провайдера НЕТ, ополлить нечего. Исполнитель сохраняет
  /// такую запись ДО отправки запроса с ЛОКАЛЬНЫМ идентификатором
  /// ('imgsync-...'), чтобы при жёстком убийстве приложения генерация не
  /// исчезала молча: после перезапуска чат показывает карточку «Генерация
  /// прердана» с явным «Повторить» (новый запрос по инициативе пользователя).
  /// Перезапуск приложения такие записи НИКОГДА не переотправляет.
  static const String kindImageSync = 'image_sync';

  /// Вид задачи ('image' | 'video' | 'image_sync').
  ///
  /// I1-image-job-persistence: старые записи БЕЗ kind читаются как
  /// 'video' — обратная совместимость, видео не ломается.
  final String kind;

  /// Идентификатор задачи у провайдера. Для kind == 'image_sync'
  /// (L4-routerai-image-restore) — ЛОКАЛЬНЫЙ идентификатор in-flight
  /// запроса, у провайдера его не существует.
  final String jobId;

  /// Base URL провайдера на момент создания задачи.
  final String baseUrl;

  /// API-ключ провайдера (нужен для авторизованного опроса статуса;
  /// для 'image_sync' — для явного «Повторить» новым запросом).
  final String apiKey;

  /// Модель, для которой создана задача.
  final String model;

  /// Промпт задачи.
  final String prompt;

  /// Последний известный прогресс в процентах (0..100).
  final double progress;

  /// Момент создания задачи (для 'image_sync' — время старта запроса;
  /// устаревшие записи старше 24 часов выбрасываются, а не воскрешаются).
  final DateTime createdAt;

  /// Параметры генерации, снятые с запроса (aspect_ratio, quality, ...).
  /// L4-routerai-image-restore: нужны для явного «Повторить» прерванного
  /// синхронного запроса; пустая карта — параметров не было.
  ///
  /// A2-8-T-REFS: запись повтора хранит ссылку на референс ЛОКАЛЬНЫМ
  /// ПУТЁМ ('images_paths'), а НЕ base64 (data:URI раздувает
  /// SharedPreferences). Случайно попавший 'images' (base64) отбрасывается
  /// при создании записи — [AsyncJobRecord._withoutBase64References].
  final Map<String, dynamic> parameters;

  /// A2-3-cancel-keep: задача остановлена локально («стоп» из интерфейса).
  /// Серверная задача при этом ЖИВА и оплачена, поэтому запись НЕ удаляется,
  /// а помечается отменённой. «Возобновить» продолжит опрос того же jobId
  /// без нового POST и без повторной оплаты. Автоматическое восстановление
  /// после перезапуска такие записи пропускает, пока пользователь явно не
  /// нажмёт «Возобновить».
  final bool cancelled;

  AsyncJobRecord({
    this.kind = kindVideo,
    required this.jobId,
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    required this.prompt,
    this.progress = 0,
    DateTime? createdAt,
    Map<String, dynamic> parameters = const <String, dynamic>{},
    this.cancelled = false,
  })  : parameters = _withoutBase64References(parameters),
        createdAt = createdAt ?? DateTime.now();

  /// A2-8-T-REFS: base64-референсы ('images') в хранилище не попадают —
  /// вместо них запросы хранят локальные пути ('images_paths'). Ключ
  /// 'images' отбрасывается при создании записи, чтобы base64-блоб
  /// никогда не записывался в SharedPreferences.
  static Map<String, dynamic> _withoutBase64References(
    Map<String, dynamic> params,
  ) {
    // L49-A: параметры записи не должны нести секреты в plain JSON.
    const secretKeys = <String>{
      'apiKey',
      'api_key',
      'authorization',
      'access_token',
      'token',
      'secret',
      'password',
    };
    final hasSecret = params.keys.any(
      (k) => secretKeys.contains(k.toLowerCase()),
    );
    if (!params.containsKey('images') && !hasSecret) return params;
    return Map<String, dynamic>.of(params)
      ..remove('images')
      ..removeWhere((k, _) => secretKeys.contains(k.toLowerCase()));
  }

  /// L49-A: plain JSON без ключа: apiKey задачи хранит Keystore
  /// (ActiveJobsStore), поле оставлено пустым для совместимости.
  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind,
        'jobId': jobId,
        'baseUrl': baseUrl,
        'apiKey': '',
        'model': model,
        'prompt': prompt,
        'progress': progress,
        'createdAt': createdAt.toIso8601String(),
        'parameters': parameters,
        'cancelled': cancelled,
      };

  AsyncJobRecord copyWith({
    double? progress,
    bool? cancelled,
    DateTime? createdAt,
    String? apiKey,
  }) {
    return AsyncJobRecord(
      kind: kind,
      jobId: jobId,
      baseUrl: baseUrl,
      apiKey: apiKey ?? this.apiKey,
      model: model,
      prompt: prompt,
      progress: progress ?? this.progress,
      createdAt: createdAt ?? this.createdAt,
      parameters: parameters,
      cancelled: cancelled ?? this.cancelled,
    );
  }

  /// Разбор карты параметров; null/битые значения — пустая карта.
  static Map<String, dynamic> _paramsFrom(Object? raw) {
    if (raw is Map) {
      return <String, dynamic>{
        for (final e in raw.entries) e.key.toString(): e.value,
      };
    }
    return const <String, dynamic>{};
  }

  factory AsyncJobRecord.fromJson(Map<String, dynamic> j) {
    final rawKind = (j['kind'] as String?)?.trim().toLowerCase();
    return AsyncJobRecord(
      // I1-image-job-persistence: неизвестное/отсутствующее значение kind
      // читается как видео — старые записи остаются рабочими.
      // L4-routerai-image-restore: 'image_sync' — прерванный синхронный
      // запрос картинки.
      kind: rawKind == kindImage
          ? kindImage
          : rawKind == kindImageSync
              ? kindImageSync
              : kindVideo,
      jobId: (j['jobId'] as String?) ?? '',
      baseUrl: (j['baseUrl'] as String?) ?? '',
      apiKey: (j['apiKey'] as String?) ?? '',
      model: (j['model'] as String?) ?? '',
      prompt: (j['prompt'] as String?) ?? '',
      progress: (j['progress'] as num?)?.toDouble() ?? 0,
      createdAt:
          DateTime.tryParse((j['createdAt'] as String?) ?? '') ??
              DateTime.now(),
      parameters: _paramsFrom(j['parameters']),
      cancelled: j['cancelled'] == true || j['canceled'] == true,
    );
  }
}

/// Хранилище активных асинхронных задач. Все операции терпимы
/// к сбоям хранилища: ошибка записи/чтения не роняет генерацию.
///
/// Read-modify-write операции (save / updateProgress / remove)
/// СЕРИАЛИЗОВАНЫ очередью (R6-audio-robustness-2, п.4): параллельные
/// задачи не теряют обновления друг друга, как это было бы при
/// независимых «прочитал — изменил — записал» над одним списком.
///
/// F1-fix-tests-heal1: [_readAll] возвращает ВЫРАЩИВАЕМЫЙ список
/// (раньше возвращался const-литерал — неизменяемый): read-modify-write
/// операции мутируют прочитанный список (add / []= / removeWhere),
/// и на пустом хранилище save() падал с
/// «Unsupported operation: Cannot add to an unmodifiable list».
///
/// A2-3-cancel-keep: добавлены markCancelled / markActive. Отмена
/// сохраняет запись с cancelled=true до терминального исхода задачи;
/// удаление происходит только при успехе/фатальной ошибке/финальном
/// исходе, как и раньше.
///
/// A2-7-stale + A2-7-fix: записи старше 24 часов при чтении удаляются
/// из SharedPreferences — stale-задача не опрашивается вечно. При этом
/// ([A2-7-fix-stale-visibility]) [loadAll] включает удалённые stale-записи
/// в ВОЗВРАЩАЕМЫЙ снимок один последний раз: restore-путь должен УВИДЕТЬ
/// устаревшую запись, чтобы довести её карточку до честного
/// «Генерация прердана», а не оставить «Создание изображения» висеть.
class ActiveJobsStore {
  ActiveJobsStore._();

  static final ActiveJobsStore instance = ActiveJobsStore._();

  static const String _key = 'active_async_jobs';

  /// A2-7-stale: предельный возраст записи. Записи старше этого срока
  /// при чтении удаляются из хранилища.
  static const Duration _maxAge = Duration(hours: 24);

  /// A2-7-fix: true — запись старше предельного срока, подлежит сбросу:
  /// не опрашивается и не воскрешается (карточка «Генерация прердана»).
  static bool isStale(AsyncJobRecord record, {DateTime? now}) =>
      (now ?? DateTime.now()).difference(record.createdAt) > _maxAge;

  /// Хвост очереди сериализации: следующая операция стартует только
  /// после полного завершения предыдущей (ошибки не останавливают
  /// очередь).
  Future<void> _queue = Future<void>.value();

  /// Выполняет [action] строго после завершения всех предыдущих
  /// операций хранилища.
  Future<T> _synchronized<T>(Future<T> Function() action) {
    final result = _queue.then((_) => action());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Все сохранённые задачи (в порядке добавления). Чтение также
  /// сериализуется, чтобы видеть согласованный снимок списка.
  ///
  /// A2-7-fix-stale-visibility: записи старше 24 часов удаляются из
  /// хранилища при этом чтении, но включаются в результат последнего
  /// снимка — restore-путь (restoreInterruptedSyncImages /
  /// restorePendingJobs) обязан увидеть устаревшую запись и довести её
  /// карточку до «Генерация прердана». Потребители, которым stale
  /// воскрешать нельзя (опрос/поиск живой задачи/явный resume),
  /// проверяют [isStale]. Записывающие операции (save / updateProgress /
  /// remove / markCancelled / markActive) читают БЕЗ stale — они не
  /// возвращают выброшенное в хранилище.
  Future<List<AsyncJobRecord>> loadAll() =>
      _synchronized(() => _readAll(includeStale: true));

  /// L50: стартовый проход по legacy plain-ключам задач.
  ///
  /// Файл настроек входит в Android Backup, поэтому plain-ключ
  /// задачи не должен оставаться в нём до первого [loadAll] экрана
  /// чата. В отличие от [loadAll], stale-записи здесь НЕ выбрасываются
  /// и не «расходуются»: сырой JSON переписывается на месте с пустым
  /// apiKey, остальные поля записей сохраняются как были, а ключи
  /// мигрируют в Keystore (или память процесса).
  Future<void> sweepLegacyPlainKeys() => _synchronized(() async {
        try {
          final p = await SharedPreferences.getInstance();
          final raw = p.getString(_key);
          if (raw == null || raw.isEmpty) return;
          final decoded = jsonDecode(raw);
          if (decoded is! List) return;
          var changed = false;
          for (final e in decoded) {
            if (e is! Map) continue;
            final key = (e['apiKey'] as String?) ?? '';
            if (key.trim().isEmpty) continue;
            final jobId = (e['jobId'] as String?) ?? '';
            if (jobId.isNotEmpty) {
              await secureSecrets.writeVerified(
                SecretNames.jobApiKey(jobId),
                key,
              );
            }
            e['apiKey'] = '';
            changed = true;
          }
          if (changed) {
            await p.setString(_key, jsonEncode(decoded));
          }
        } catch (_) {
          // Хранилище недоступно — проход повторится при loadAll.
        }
      });

  Future<List<AsyncJobRecord>> _readAll({bool includeStale = false}) async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_key);
      // Пустое хранилище — свежий выращиваемый список (НЕ const):
      // вызывающий код (save/updateProgress/remove) мутирует его
      // после чтения. const-список ронял save с
      // «Cannot add to an unmodifiable list».
      if (raw == null || raw.isEmpty) {
        secureSecrets.pruneMemory('job.', const <String>{});
        return <AsyncJobRecord>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <AsyncJobRecord>[];
      final out = <AsyncJobRecord>[];
      final kept = <AsyncJobRecord>[];
      final now = DateTime.now();
      var hasStale = false;
      var hasLegacyKey = false;
      for (final e in decoded) {
        if (e is! Map) continue;
        try {
          var record = AsyncJobRecord.fromJson(Map<String, dynamic>.from(e));
          // L49-A/L50: ключ задачи — Keystore. Legacy plain-ключ
          // мигрирует, а plain-список переписывается без ключей
          // всегда: файл настроек входит в Android Backup.
          final secretName = SecretNames.jobApiKey(record.jobId);
          if (record.apiKey.trim().isNotEmpty) {
            hasLegacyKey = true;
            await secureSecrets.writeVerified(
              secretName,
              record.apiKey,
            );
          } else {
            final key = await secureSecrets.read(secretName);
            if (key != null && key.isNotEmpty) {
              record = record.copyWith(apiKey: key);
            }
          }
          // A2-7-stale: комментарий у AsyncJobRecord.createdAt обещает,
          // что записи старше 24 часов выбрасываются, а не воскрешаются.
          if (now.difference(record.createdAt) > _maxAge) {
            hasStale = true;
            // A2-7-fix-stale-visibility: в restore-снимок stale попадает
            // ОДИН последний раз — чтобы его карточка была честно закрыта;
            // в записывающих чтениях (includeStale == false) — нет.
            if (includeStale) out.add(record);
            continue;
          }
          out.add(record);
          kept.add(record);
        } catch (_) {
          // Битая запись пропускается.
        }
      }
      secureSecrets.pruneMemory(
        'job.',
        <String>{for (final j in kept) SecretNames.jobApiKey(j.jobId)},
      );
      if (hasStale) {
        // A2-7-stale: stale-записи удаляются из хранилища при чтении,
        // чтобы не возвращаться при следующем восстановлении.
        await _persist(kept);
      } else if (hasLegacyKey) {
        // L50: plain переписывается без ключей всегда.
        await _persist(kept);
      }
      return out;
    } catch (_) {
      return <AsyncJobRecord>[];
    }
  }

  Future<void> _persist(List<AsyncJobRecord> jobs) async {
    try {
      final p = await SharedPreferences.getInstance();
      // L49-A: ключи — в Keystore, plain JSON — без ключей (toJson).
      // Секреты задач, исчезнувших из списка, удаляются.
      final previousIds = <String>{};
      try {
        final raw = p.getString(_key);
        final decoded = raw == null ? null : jsonDecode(raw);
        if (decoded is List) {
          for (final e in decoded) {
            if (e is Map && e['jobId'] != null) {
              previousIds.add(e['jobId'].toString());
            }
          }
        }
      } catch (_) {}
      final keepIds = <String>{for (final j in jobs) j.jobId};
      for (final job in jobs) {
        final name = SecretNames.jobApiKey(job.jobId);
        if (job.apiKey.trim().isEmpty) {
          await secureSecrets.delete(name);
        } else {
          await secureSecrets.writeVerified(name, job.apiKey);
        }
      }
      for (final removedId in previousIds.difference(keepIds)) {
        await secureSecrets.delete(SecretNames.jobApiKey(removedId));
      }
      await p.setString(
        _key,
        jsonEncode(jobs.map((j) => j.toJson()).toList()),
      );
    } catch (_) {
      // Хранилище недоступно — задача просто не восстановится.
    }
  }

  /// Добавляет задачу либо обновляет существующую с тем же jobId.
  Future<void> save(AsyncJobRecord record) =>
      _synchronized(() async {
        final jobs = await _readAll();
        final i = jobs.indexWhere((j) => j.jobId == record.jobId);
        if (i >= 0) {
          jobs[i] = record;
        } else {
          jobs.add(record);
        }
        await _persist(jobs);
      });

  /// Обновляет прогресс задачи (запись создаётся заново: поля final).
  /// I1-image-job-persistence: вид задачи [AsyncJobRecord.kind]
  /// сохраняется — раньше записи воссоздавались без него.
  /// L4-routerai-image-restore: параметры запроса тоже сохраняются.
  /// A2-3-cancel-keep: флаг cancelled также сохраняется.
  Future<void> updateProgress(String jobId, double progress) =>
      _synchronized(() async {
        final jobs = await _readAll();
        final i = jobs.indexWhere((j) => j.jobId == jobId);
        if (i < 0) return;
        jobs[i] = jobs[i].copyWith(progress: progress);
        await _persist(jobs);
      });

  /// Удаляет задачу из хранилища (успех, фатальная ошибка сервера,
  /// терминальный исход). Для локальной отмены НЕ используется —
  /// вызывается [markCancelled].
  Future<void> remove(String jobId) => _synchronized(() async {
        final jobs = await _readAll();
        final before = jobs.length;
        jobs.removeWhere((j) => j.jobId == jobId);
        if (jobs.length != before) await _persist(jobs);
      });

  /// A2-3-cancel-keep: помечает задачу отменённой, НЕ удаляя её.
  /// Запись остаётся в хранилище до терминального исхода, чтобы
  /// «Возобновить» мог продолжить опрос той же оплаченной задачи.
  Future<void> markCancelled(String jobId) => _setCancelled(jobId, true);

  /// Снимает флаг отмены перед явным возобновлением («Возобновить»
  /// либо restorePendingJobs(includeCancelled: true)). Если во время
  /// возобновления приложение будет убито, запись снова считается
  /// обычной pending-задачей и подхватывается автоматически.
  Future<void> markActive(String jobId) => _setCancelled(jobId, false);

  Future<void> _setCancelled(String jobId, bool value) =>
      _synchronized(() async {
        final jobs = await _readAll();
        final i = jobs.indexWhere((j) => j.jobId == jobId);
        if (i < 0) return;
        jobs[i] = jobs[i].copyWith(cancelled: value);
        await _persist(jobs);
      });
}
