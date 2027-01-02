// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../../app_state.dart';
import '../auth/polza_auth_service.dart';
import '../auth/routerai_auth_service.dart';
import '../generation/curated_parameter_catalog.dart';
import '../security/endpoint_policy.dart';
import '../models/model_id_normalizer.dart';
import '../models/param_spec.dart';
import 'catalog_entry.dart';
import 'catalog_parsing.dart';
import 'openrouter_reference_service.dart';
import 'parsing/reasoning_levels.dart';

export 'catalog_entry.dart'
    show CatalogConnection, CatalogEntry, CatalogReasoning, CatalogSources;

// ---------- терпимые помощники разбора (значения любых типов) ----------

Map<String, dynamic>? _asMap(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : null;

String? _asString(Object? v) => v is String ? v.trim() : null;

double? _asDouble(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim().replaceAll(',', '.'));
  return null;
}

int? _asInt(Object? v) {
  if (v is int) return v;
  if (v is num) return v.round();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

List<String> _asStringList(Object? v) {
  if (v is! List) return const <String>[];
  return <String>[
    for (final e in v)
      if (e != null) e.toString().trim(),
  ]..removeWhere((s) => s.isEmpty);
}

List<int> _intListSafe(Object? v) {
  if (v is! List) return const <int>[];
  final out = <int>[];
  for (final e in v) {
    final i = _asInt(e);
    if (i != null) out.add(i);
  }
  return out;
}

/// Первое ненулевое значение по списку ключей.
Object? _pick(Map<String, dynamic> m, List<String> keys) {
  for (final k in keys) {
    final v = m[k];
    if (v != null) return v;
  }
  return null;
}

const Set<String> _knownTypes = <String>{
  'chat', 'image', 'video', 'tts', 'stt', 'embedding', 'music',
  'classification',
};

/// Результат обновления каталога. При ошибке [entries] содержит
/// доступный прежний кэш, а [error] описывает причину ошибки.
class CatalogSyncResult {
  final List<CatalogEntry> entries;
  final String? error;

  CatalogSyncResult({
    required List<CatalogEntry> entries,
    this.error,
  }) : entries = List<CatalogEntry>.unmodifiable(entries);
}

typedef _ConnectionIdentity = (String, String);

/// Каталог моделей по подключениям.
///
/// Данные общего подключения доступны под всеми его известными id.
/// Эквивалентность определяется парой адреса и ключа, а не именем
/// провайдера. Ключи используются только в памяти и не пишутся в кэш.
///
/// Кэш и метка времени записываются только после успешного ответа с
/// непустым списком; при ошибке используется прежний кэш.
///
/// Дисковый кэш (R6-audio-robustness-2, п.3):
///  - каждая запись привязана к версии схемы и отпечатку подключения
///    (FNV-1a от адреса и ключа; сам ключ НЕ сохраняется — только его
///    хеш внутри отпечатка). После перезапуска запись с тем же
///    логическим id, но изменившимся адресом/ключом, не считается
///    пригодной для нового подключения;
///  - имя файла включает короткий хеш исходного id: _safeId больше не
///    сводит разные id к одному файлу.
class ProviderCatalogService extends ChangeNotifier {
  ProviderCatalogService();

  static const Duration _ttl = Duration(hours: 24);
  static const Duration _timeout = Duration(seconds: 30);

  /// Версия схемы дискового кэша. Рост версии инвалидирует старые файлы.
  ///
  /// H3-reasoning-catalog: 2 -> 3 — семантика reasoning изменилась
  /// (уровни ТОЛЬКО из перечня каталога; reasoning:true без списка уровней
  /// больше не создаёт пустого набора). Кэш, записанный до этого изменения
  /// (в том числе до фикса R4), инвалидируется: старые записи с усечёнными
  /// либо выдуманными уровнями больше не читаются, уровни перечитываются
  /// из свежего каталога после очередного sync.
  ///
  /// A5-chat-tool-calls-and-vision: 3 -> 4 — парсер каталога Polza теперь
  /// читает architecture.input_modalities (vision) и
  /// top_provider.capabilities.tools, а /models запрашивается с
  /// include_providers/include_capabilities. Кэш, записанный до этого
  /// изменения, содержит пустые `modalities` у всех записей Polza и
  /// инвалидируется: модальности перечитываются из свежего каталога.
  ///
  /// R-CAT-1-catalog: 4 -> 5 — парсер каталога RouterAI теперь читает
  /// architecture.input_modalities/output_modalities (тип, Vision),
  /// max_image_references (CatalogEntry.maxReferenceImages) и сохраняет
  /// сырые блоки цен (pricing_raw/pricing_units/image_pricing_raw/
  /// video_pricing_raw). Кэш, записанный до этого изменения, содержит
  /// у ВСЕХ записей RouterAI пустые type/modalities/maxReferenceImages
  /// и инвалидируется: записи перечитываются из свежего каталога.
  static const int _cacheSchemaVersion = 5;

  // Ключ карты — исходный id модели. Это сохраняет разные исходные id,
  // которые нормализатор мог бы привести к одному значению.
  final Map<String, Map<String, CatalogEntry>> _byConnection =
      <String, Map<String, CatalogEntry>>{};
  final Map<String, DateTime> _syncedAt = <String, DateTime>{};

  /// Отпечаток подключения (адрес + хеш ключа), с которым был сделан
  /// кэш/запрос. Хранится и в памяти, и на диске (без ключа в открытом
  /// виде); после перезапуска запись с другим отпечатком пропускается.
  final Map<String, String> _fingerprintById = <String, String>{};

  final Map<String, CatalogConnection> _lastConnectionById =
      <String, CatalogConnection>{};

  final Map<String, Future<CatalogSyncResult>> _syncingById =
      <String, Future<CatalogSyncResult>>{};
  final Map<String, _ConnectionIdentity> _syncingIdentityById =
      <String, _ConnectionIdentity>{};

  /// A6-oauth-live-refresh: флаг force задачи, занимающей слот cid.
  /// Позволяет sync(force: true), пришедшему на уже запущенный
  /// sync(force: false), НЕ возвращать кэшированный результат старой
  /// задачи, а выполнить собственный сетевой запрос.
  final Map<String, bool> _syncingForceById = <String, bool>{};
  final Map<_ConnectionIdentity, Future<CatalogSyncResult>> _downloads =
      <_ConnectionIdentity, Future<CatalogSyncResult>>{};

  Future<void>? _loadFuture;

  int get connectionCount => _byConnection.length;

  int entryCountOf(String connectionId) =>
      _cachedForId(connectionId.trim())?.length ?? 0;

  /// Метка времени последнего успешного обновления каталога для
  /// подключения (A6-oauth-live-refresh). Учитывает эквивалентные
  /// подключения (та же пара адрес/ключ) и работает после перезапуска
  /// приложения — данные приходят из кэша на диске.
  DateTime? lastSyncedAt(String connectionId) {
    final id = connectionId.trim();
    if (id.isEmpty) return null;
    final connection = _connectionForId(id);
    final at = connection != null ? _latestSyncFor(connection) : null;
    return at ?? _syncedAt[id];
  }

  /// Подключения для экрана каталога моделей: пресеты, общие настройки
  /// и OAuth-сессии, без дублей одной пары адрес/ключ. При дубле
  /// побеждает OAuth-подключение ('polza'/'routerai'), затем 'global',
  /// затем пресет: одна модель одного подключения не показывается
  /// дважды из-за двух имён того же подключения.
  List<CatalogConnection> knownConnections() {
    int rank(String id) => switch (id) {
          'polza' || 'routerai' => 0,
          'global' => 1,
          _ => 2,
        };
    final all = _collectConnections()
      ..sort((a, b) => rank(a.id).compareTo(rank(b.id)));
    final seen = <_ConnectionIdentity>{};
    return <CatalogConnection>[
      for (final c in all)
        if (seen.add(_identityOf(c))) c,
    ];
  }

  /// Записи подключения из кэша (память/диск после [loadCache]) без
  /// сетевого запроса: экран каталога показывает их сразу, в том числе
  /// офлайн, с датой [lastSyncedAt]. Отпечаток подключения проверяется
  /// как в lookup: кэш чужого адреса/ключа не отдаётся.
  List<CatalogEntry> cachedEntries(CatalogConnection connection) =>
      _cachedFor(connection)?.values.toList() ?? const <CatalogEntry>[];

  /// Id подключений, у которых есть дисковый/памятный кэш, — включая
  /// подключения, сейчас не настроенные (сессия истекла, пресет удалён):
  /// их модели видны офлайн с датой кэша, но не выбираются.
  List<String> cachedConnectionIds() => <String>[
        for (final e in _byConnection.entries)
          if (e.value.isNotEmpty) e.key,
      ];

  /// Записи кэша по id подключения без проверки реквизитов (для
  /// подключений только из кэша; выбор такой модели экран запрещает).
  List<CatalogEntry> cachedEntriesForId(String connectionId) =>
      _byConnection[connectionId.trim()]?.values.toList() ??
      const <CatalogEntry>[];

  /// Посев кэша для тестов офлайн-каталога (только тесты).
  @visibleForTesting
  void debugSeedCache(
    String connectionId,
    List<CatalogEntry> entries,
    DateTime syncedAt,
  ) {
    _byConnection[connectionId] = <String, CatalogEntry>{
      for (final e in entries)
        if (e.id.trim().isNotEmpty) e.id.trim(): e,
    };
    _syncedAt[connectionId] = syncedAt;
  }

  static String _baseOf(String raw) =>
      raw.trim().replaceAll(RegExp(r'/+$'), '');

  static String _keyOf(String raw) => raw
      .trim()
      .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');

  static _ConnectionIdentity _identityOf(CatalogConnection connection) =>
      (_baseOf(connection.baseUrl), _keyOf(connection.apiKey));

  /// FNV-1a (64 бита, обрезан до 63 бит знака) — детерминированный
  /// короткий отпечаток строки. Достаточно для имён файлов и сравнения
  /// подключений; обратное восстановление ключа невозможно.
  static String _fnv1a64(String input) {
    var hash = 0xcbf29ce484222325;
    for (final unit in input.codeUnits) {
      hash ^= unit & 0xff;
      hash *= 0x100000001b3;
      hash ^= (unit >> 8) & 0xff;
      hash *= 0x100000001b3;
    }
    return (hash & 0x7fffffffffffffff).toRadixString(16).padLeft(16, '0');
  }

  /// Отпечаток подключения: адрес + хеш ключа (без сохранения ключа).
  static String _fingerprintOf(CatalogConnection connection) =>
      _fnv1a64('${_baseOf(connection.baseUrl)}\u001f${_keyOf(connection.apiKey)}');

  /// Короткий тег исходного id для имени файла: _safeId больше не
  /// сводит разные id ('a/b' и 'a_b') к одному файлу.
  static String _fileTagOf(String id) => _fnv1a64('file:$id');

  // ---------- кэш на диске ----------

  Future<Directory> _cacheDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/GenTech/catalog');
    await dir.create(recursive: true);
    return dir;
  }

  static String _safeId(String raw) =>
      raw.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  /// Все параллельные вызовы ожидают завершения одного чтения кэша.
  Future<void> loadCache() => _loadFuture ??= _readCache();

  /// L10-model-panel-cleanup-fix3: сброс всего межтестового состояния
  /// синглтона (только для тестов; продакшн-поведение не меняется —
  /// метод никто, кроме тестов, не вызывает).
  ///
  /// Ключевой пункт: `_loadFuture = null`. `loadCache()` кеширует future
  /// чтения кэша на процесс; в widget-тестах этот future создаётся в
  /// FakeAsync-зоне первого `testWidgets` и совершает реальный IO через
  /// path_provider. Тест, запущенный позже, ожидает тот же future из
  /// своей FakeAsync-зоны — ожидание не завершается никогда, и
  /// `sync()` не доходит до `_download` (в CI это выглядело как «зависание
  /// до HTTP»: requestCount=0 у панели, очередь ответов не разбирается).
  /// После сброса следующий `loadCache()` запускает чтение заново —
  /// уже в зоне текущего теста.
  @visibleForTesting
  void debugResetForTest() {
    _loadFuture = null;
    _byConnection.clear();
    _syncedAt.clear();
    _fingerprintById.clear();
    _lastConnectionById.clear();
    _syncingById.clear();
    _syncingIdentityById.clear();
    _syncingForceById.clear();
    _downloads.clear();
  }

  Future<void> _readCache() async {
    try {
      final dir = await _cacheDir();
      if (!await dir.exists()) return;
      await for (final f in dir.list()) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        try {
          final decoded = jsonDecode(await f.readAsString());
          if (decoded is! Map) continue;
          if (decoded['schemaVersion'] != _cacheSchemaVersion) {
            // Файл старой схемы (или без отпечатка подключения): кэш
            // не читается и удаляется, чтобы не накапливать мусор.
            try {
              await f.delete();
            } catch (_) {}
            continue;
          }
          final cid = (decoded['connectionId'] ?? '').toString().trim();
          final fingerprint = (decoded['identity'] ?? '').toString().trim();
          final list = decoded['entries'];
          final synced =
              DateTime.tryParse((decoded['syncedAt'] ?? '').toString());
          if (cid.isEmpty ||
              fingerprint.isEmpty ||
              list is! List ||
              synced == null) {
            continue;
          }
          final map = <String, CatalogEntry>{};
          for (final e in list) {
            if (e is! Map) continue;
            try {
              final entry =
                  CatalogEntry.fromJson(Map<String, dynamic>.from(e));
              final id = entry.id.trim();
              if (id.isNotEmpty) map[id] = entry;
            } catch (_) {}
          }
          if (map.isEmpty) continue;
          _byConnection[cid] = map;
          _syncedAt[cid] = synced;
          _fingerprintById[cid] = fingerprint;
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _persist(
    String cid,
    String fingerprint,
    List<CatalogEntry> entries,
    DateTime syncedAt,
  ) async {
    try {
      final dir = await _cacheDir();
      final f = File(
        '${dir.path}/catalog_${_safeId(cid)}_${_fileTagOf(cid)}.json',
      );
      await f.writeAsString(
        jsonEncode(<String, dynamic>{
          'schemaVersion': _cacheSchemaVersion,
          'connectionId': cid,
          'identity': fingerprint,
          'syncedAt': syncedAt.toIso8601String(),
          'entries': <Map<String, dynamic>>[
            for (final e in entries) e.toJson(),
          ],
        }),
        flush: true,
      );
    } catch (_) {}
  }

  // ---------- идентичность подключений ----------

  /// Все известные имена именно этого адреса и ключа.
  Set<String> _relatedIds(CatalogConnection connection) {
    final identity = _identityOf(connection);
    final ids = <String>{connection.id.trim()};
    for (final c in _collectConnections()) {
      if (_identityOf(c) == identity) ids.add(c.id.trim());
    }
    for (final item in _lastConnectionById.entries) {
      if (_identityOf(item.value) == identity) ids.add(item.key);
    }
    ids.remove('');
    return ids;
  }

  CatalogConnection? _connectionForId(String connectionId) {
    final id = connectionId.trim();
    if (id.isEmpty) return null;

    // Для пресета и общих настроек актуальная конфигурация важнее
    // ранее выполненного запроса: адрес или ключ могли измениться.
    if (id == 'global' || id.startsWith('preset:')) {
      for (final c in _collectConnections()) {
        if (c.id.trim() == id) return c;
      }
    }

    final last = _lastConnectionById[id];
    if (last != null) return last;
    for (final c in _collectConnections()) {
      if (c.id.trim() == id) return c;
    }
    return null;
  }

  Map<String, CatalogEntry>? _cachedFor(CatalogConnection connection) {
    final fingerprint = _fingerprintOf(connection);
    Map<String, CatalogEntry>? latest;
    DateTime? latestAt;

    for (final id in _relatedIds(connection)) {
      final knownFingerprint = _fingerprintById[id];
      // Запись с тем же логическим id, но другим подключением (адрес
      // или ключ), не считается пригодной — в том числе после
      // перезапуска приложения (отпечаток сохранён на диске).
      if (knownFingerprint != null && knownFingerprint != fingerprint) {
        continue;
      }
      final entries = _byConnection[id];
      if (entries == null || entries.isEmpty) continue;
      final at = _syncedAt[id];
      if (latest == null ||
          (at != null && (latestAt == null || at.isAfter(latestAt)))) {
        latest = entries;
        latestAt = at;
      }
    }
    return latest;
  }

  Map<String, CatalogEntry>? _cachedForId(String connectionId) {
    final connection = _connectionForId(connectionId);
    if (connection != null) return _cachedFor(connection);
    return _byConnection[connectionId.trim()];
  }

  DateTime? _latestSyncFor(CatalogConnection connection) {
    final fingerprint = _fingerprintOf(connection);
    DateTime? latest;
    for (final id in _relatedIds(connection)) {
      final knownFingerprint = _fingerprintById[id];
      if (knownFingerprint != null && knownFingerprint != fingerprint) {
        continue;
      }
      if (_byConnection[id]?.isNotEmpty != true) continue;
      final at = _syncedAt[id];
      if (at != null && (latest == null || at.isAfter(latest))) {
        latest = at;
      }
    }
    return latest;
  }

  // ---------- синхронизация ----------

  /// Синхронизирует указанное подключение и возвращает тот же набор
  /// записей, который доступен через lookup.
  ///
  /// Параллельные запросы к одной паре адрес/ключ используют общий
  /// сетевой запрос. Если тот же id уже обновляется с другими
  /// реквизитами, новый запрос сначала ожидает предыдущий.
  ///
  /// A6-oauth-live-refresh: дедупликация различает force. Вызов
  /// sync(force: true), пришедший на уже запущенный sync(force: false)
  /// с теми же реквизитами, НЕ получает кэшированный результат старой
  /// задачи — после её завершения запускается новый _syncOne(force:
  /// true), который гарантированно выполняет реальный сетевой запрос
  /// и обновляет метку времени [lastSyncedAt].
  Future<CatalogSyncResult> sync(
    CatalogConnection connection, {
    bool force = false,
  }) async {
    await loadCache();

    final cid = connection.id.trim();
    final identity = _identityOf(connection);
    if (cid.isEmpty) {
      return CatalogSyncResult(
        entries: const <CatalogEntry>[],
        error: 'Не указан идентификатор подключения.',
      );
    }

    while (true) {
      final running = _syncingById[cid];
      if (running == null) break;
      final runningIdentity = _syncingIdentityById[cid];
      final runningForce = _syncingForceById[cid] ?? false;
      final result = await running;
      // Задача завершилась: если слот всё ещё занят именно ею —
      // освобождаем все три регистра дедупликации.
      if (identical(_syncingById[cid], running)) {
        _syncingById.remove(cid);
        _syncingIdentityById.remove(cid);
        _syncingForceById.remove(cid);
      }
      if (runningIdentity != identity) continue;
      // force: true поверх запущенного force: false кэш НЕ возвращает —
      // нужен собственный запрос со свежими данными.
      if (force && !runningForce) break;
      return result;
    }

    final task = _syncOne(connection, force: force);
    _syncingById[cid] = task;
    _syncingIdentityById[cid] = identity;
    _syncingForceById[cid] = force;
    try {
      return await task;
    } finally {
      if (identical(_syncingById[cid], task)) {
        _syncingById.remove(cid);
        _syncingIdentityById.remove(cid);
        _syncingForceById.remove(cid);
      }
    }
  }

  Future<CatalogSyncResult> _syncOne(
    CatalogConnection connection, {
    required bool force,
  }) async {
    final cid = connection.id.trim();
    final identity = _identityOf(connection);
    final fingerprint = _fingerprintOf(connection);
    final cached = _cachedFor(connection);
    final at = _latestSyncFor(connection);

    if (!force &&
        cached != null &&
        at != null &&
        DateTime.now().difference(at) < _ttl) {
      return CatalogSyncResult(entries: cached.values.toList());
    }

    var download = _downloads[identity];
    if (download == null) {
      download = _download(connection);
      _downloads[identity] = download;
    }

    CatalogSyncResult result;
    try {
      result = await download;
    } finally {
      if (identical(_downloads[identity], download)) {
        _downloads.remove(identity);
      }
    }

    if (result.error != null || result.entries.isEmpty) {
      final previous = _cachedFor(connection);
      return CatalogSyncResult(
        entries: previous?.values.toList() ?? const <CatalogEntry>[],
        error: result.error ?? 'Сервер не вернул ни одной модели.',
      );
    }

    final map = <String, CatalogEntry>{
      for (final entry in result.entries)
        if (entry.id.trim().isNotEmpty) entry.id.trim(): entry,
    };
    if (map.isEmpty) {
      final previous = _cachedFor(connection);
      return CatalogSyncResult(
        entries: previous?.values.toList() ?? const <CatalogEntry>[],
        error: 'Сервер не вернул ни одной модели.',
      );
    }

    final syncedAt = DateTime.now();
    final ids = _relatedIds(connection);
    final appliedIds = <String>[];

    for (final id in ids) {
      // Не перезаписываем другой запрос, который уже обновляет тот же
      // логический id с другим адресом или ключом.
      final pendingIdentity = _syncingIdentityById[id];
      if (pendingIdentity != null && pendingIdentity != identity) continue;
      _byConnection[id] = map;
      _syncedAt[id] = syncedAt;
      _fingerprintById[id] = fingerprint;
      appliedIds.add(id);
    }
    _lastConnectionById[cid] = connection;

    final entries = map.values.toList();
    for (final id in appliedIds) {
      await _persist(id, fingerprint, entries, syncedAt);
    }

    final typeCounts = <String, int>{};
    var withPrice = 0;
    var withReasoning = 0;
    for (final e in entries) {
      if (e.type.isNotEmpty) {
        typeCounts[e.type] = (typeCounts[e.type] ?? 0) + 1;
      }
      if (e.priceSource != null) withPrice++;
      if (e.reasoning != null) withReasoning++;
    }
    debugPrint('[caps] $cid: моделей ${entries.length}, по типам '
        '$typeCounts, с ценой $withPrice, с reasoning $withReasoning');
    notifyListeners();

    return CatalogSyncResult(entries: entries);
  }

  Future<CatalogSyncResult> _download(CatalogConnection connection) async {
    final cid = connection.id.trim();
    final client = http.Client();
    try {
      final base = _baseOf(connection.baseUrl);
      final parsed = Uri.tryParse('$base/models');
      if (parsed == null ||
          (parsed.scheme != 'http' && parsed.scheme != 'https') ||
          parsed.host.isEmpty) {
        return CatalogSyncResult(
          entries: const <CatalogEntry>[],
          error: 'Некорректный адрес подключения.',
        );
      }
      // A5-chat-tool-calls-and-vision: блоки providers[] и capabilities
      // приходят в записи /models только с явными query-параметрами
      // (дока Polza, api-reference/models/list.md). Без них
      // top_provider.capabilities у записей отсутствует, и модальности /
      // поддержка инструментов парсеру взять неоткуда. Неизвестные
      // параметры другие провайдеры игнорируют — телу запроса они не
      // мешают; существующие query-параметры сохраняются.
      final uri = parsed.replace(queryParameters: <String, String>{
        ...parsed.queryParameters,
        'include_providers': 'true',
        'include_capabilities': 'true',
      });

      final headers = <String, String>{'Accept': 'application/json'};
      final key = _keyOf(connection.apiKey);
      if (key.isNotEmpty) headers['Authorization'] = 'Bearer $key';

      // L49-A: редирект не уносит Authorization ключа подключения
      // на другой хост.
      final request = http.Request('GET', uri)
        ..followRedirects = false
        ..headers.addAll(headers);
      final resp = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(_timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        debugPrint(
          '[caps] $cid: HTTP ${resp.statusCode}, использую прежний кэш',
        );
        return CatalogSyncResult(
          entries: const <CatalogEntry>[],
          error: 'Ошибка ${resp.statusCode}. Проверьте ключ и адрес.',
        );
      }

      final entries = parseCatalogResponse(resp.body, connection);
      if (entries.isEmpty) {
        debugPrint('[caps] $cid: пустой список моделей, TTL не сдвигаю');
        return CatalogSyncResult(
          entries: const <CatalogEntry>[],
          error: 'Сервер не вернул ни одной модели.',
        );
      }
      return CatalogSyncResult(entries: entries);
    } on TimeoutException {
      debugPrint('[caps] $cid: таймаут, прежний кэш сохранён');
      return CatalogSyncResult(
        entries: const <CatalogEntry>[],
        error: 'Сервер не ответил за 30 секунд.',
      );
    } catch (e) {
      debugPrint('[caps] $cid: ошибка сети ($e), прежний кэш сохранён');
      return CatalogSyncResult(
        entries: const <CatalogEntry>[],
        error: 'Не удалось загрузить модели: проверьте сеть.',
      );
    } finally {
      client.close();
    }
  }

  /// Синхронизация всех известных подключений плюс справочник OpenRouter.
  Future<void> syncAll() async {
    unawaited(openRouterReference.sync());
    for (final c in _collectConnections()) {
      try {
        await sync(c);
      } catch (_) {}
    }
  }

  /// Подключения из пресетов, общих настроек и активных OAuth-сессий.
  /// Имена не отбрасываются: несколько id могут обозначать одну пару
  /// адрес/ключ и должны видеть один каталог.
  List<CatalogConnection> _collectConnections() {
    final out = <CatalogConnection>[];
    void add(String id, String baseUrl, String apiKey) {
      final base = _baseOf(baseUrl);
      final key = _keyOf(apiKey);
      if (base.isEmpty || key.isEmpty) return;
      out.add(CatalogConnection(id: id, baseUrl: base, apiKey: key));
    }

    try {
      for (final p in presets.items) {
        add('preset:${p.id}', p.baseUrl, p.apiKey);
      }
      add('global', settings.baseUrl, settings.apiKey);
      if (polzaAuth.isAuthenticated) {
        add('polza', PolzaAuthService.polzaBaseUrl, polzaAuth.accessToken);
      }
      if (routerAiAuth.isAuthenticated) {
        add(
          'routerai',
          RouterAiAuthService.routeraiBaseUrl,
          routerAiAuth.accessToken,
        );
      }
    } catch (_) {}
    return out;
  }

  // ---------- парсер ----------

  /// Разбор полного ответа каталога в записи. Битая запись не роняет
  /// разбор остальных.
  static List<CatalogEntry> parseCatalogResponse(
    String body,
    CatalogConnection connection,
  ) {
    final out = <CatalogEntry>[];
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      return out;
    }
    if (decoded is! Map) return out;
    final data = decoded['data'] ?? decoded['models'];
    if (data is! List) return out;
    // L49-A: известный провайдер — по точному домену подключения.
    final bool knownProvider = EndpointPolicy.isPolzaUrl(connection.baseUrl) ||
        EndpointPolicy.isRouterAiUrl(connection.baseUrl) ||
        EndpointPolicy.isOpenRouterUrl(connection.baseUrl);
    if (knownProvider) {
      try {
        final Map<String, dynamic> safeMap = decoded is Map<String, dynamic>
            ? decoded
            : Map<String, dynamic>.from(decoded);
        final parsed = parseModelsList(safeMap, connection.baseUrl);
        for (final entry in parsed) {
          if (entry.id.isNotEmpty) out.add(entry);
        }
      } catch (_) {
        for (final e in data) {
          if (e is! Map) continue;
          try {
            final entry = parseEntry(e, connection);
            if (entry.id.isNotEmpty) out.add(entry);
          } catch (_) {}
        }
      }
    } else {
      for (final e in data) {
        if (e is String && e.trim().isNotEmpty) {
          out.add(parseEntry(<String, dynamic>{'id': e.trim()}, connection));
          continue;
        }
        if (e is! Map) continue;
        try {
          final entry = parseEntry(e, connection);
          if (entry.id.isNotEmpty) out.add(entry);
        } catch (_) {}
      }
    }
    return out;
  }

  /// Универсальный терпимый парсер одной записи /models.
  static CatalogEntry parseEntry(Map raw, CatalogConnection connection) {
    final m = Map<String, dynamic>.from(raw);
    final id = (_asString(m['id']) ??
            _asString(m['name']) ??
            _asString(m['model']) ??
            '')
        .trim();
    final name = (_asString(m['name']) ?? '').trim();
    final topProvider = _asMap(m['top_provider']);

    final typeRaw = (_asString(m['type']) ?? '').toLowerCase();
    final type = _knownTypes.contains(typeRaw) ? typeRaw : '';

    final contextLength = _asInt(_pick(m, const <String>[
      'context_length', 'contextLength', 'context_window',
    ]));
    final maxOut = _asInt(_pick(m, const <String>[
      'max_completion_tokens', 'maxCompletionTokens', 'max_output_tokens',
    ]));
    final supportedParams = _asStringList(
      m['supported_parameters'] ?? topProvider?['supported_parameters'],
    );

    // Модальности входа: основной источник — architecture.input_modalities
    // (ModelArchitecturePresenter, api-reference/models/list.md);
    // фоллбэк — корневые modalities/input_modalities/supported_modalities.
    final arch = _asMap(m['architecture']);
    var modalities = _asStringList(
      arch == null ? null : _pick(arch, const <String>['input_modalities']),
    );
    if (modalities.isEmpty) {
      modalities = _asStringList(_pick(m, const <String>[
        'modalities',
        'input_modalities',
        'supported_modalities',
      ]));
    }

    CatalogReasoning? reasoning;
    var reasoningUnknown = false;
    try {
      final r = _parseReasoning(m, topProvider, supportedParams);
      reasoning = r.$1;
      reasoningUnknown = r.$2;
    } catch (_) {
      reasoningUnknown = true;
    }

    var aspectRatios = const <String>[];
    var resolutions = const <String>[];
    var durations = const <int>[];
    var qualities = const <String>[];
    int? maxRefImages;
    try {
      final params = _asMap(m['parameters']);
      if (params != null) {
        aspectRatios =
            _asStringList(_asMap(params['aspect_ratio'])?['values']);
        resolutions = _asStringList(_asMap(params['resolution'])?['values']);
        durations = _intListSafe(_asMap(params['duration'])?['values']);
        qualities = _asStringList(_asMap(params['quality'])?['values']);
        maxRefImages = _asInt(_asMap(params['images'])?['max']);
      }
      if (aspectRatios.isEmpty) {
        aspectRatios = _asStringList(m['supported_aspect_ratios']);
      }
      if (resolutions.isEmpty) {
        resolutions = _asStringList(m['supported_resolutions']);
      }
      if (durations.isEmpty) {
        durations = _intListSafe(m['supported_durations']);
      }
    } catch (_) {}

    double? priceIn;
    double? priceOut;
    String? currency;
    try {
      final p = _parsePrice(m, topProvider);
      priceIn = p.$1;
      priceOut = p.$2;
      currency = p.$3;
    } catch (_) {}

    bool? supportsTools;
    if (supportedParams.isNotEmpty) {
      supportsTools = supportedParams.contains('tools') ||
          supportedParams.contains('function_calling');
    }
    // Явное заявление каталога о поддержке инструментов
    // (top_provider.capabilities.tools.status == 'supported') — источник
    // правды: поддержка подтверждена, даже если имени параметра нет в
    // supported_parameters.
    final toolsStatus = (_asString(
              _asMap(_asMap(topProvider?['capabilities'])?['tools'])?['status'],
            ) ??
            '')
        .toLowerCase();
    if (toolsStatus == 'supported') {
      supportsTools = true;
    }

    return CatalogEntry(
      connectionId: connection.id,
      id: id,
      name: name,
      type: type,
      rawType: typeRaw,
      typeSource: type.isNotEmpty
          ? CatalogTypeSources.catalog
          : CatalogTypeSources.unknown,
      modalities: modalities,
      contextLength: contextLength,
      maxCompletionTokens: maxOut,
      reasoning: reasoning,
      reasoningUnknown: reasoningUnknown,
      // L12-routerai-reasoning-toggle: supported_parameters должны
      // переживать разбор — по ним определяется тумблер мышления
      // RouterAI (раньше общий парсер их терял, RouterAiParser — нет).
      supportedParams: supportedParams,
      supportsTools: supportsTools,
      aspectRatios: aspectRatios,
      resolutions: resolutions,
      durations: durations,
      qualities: qualities,
      maxReferenceImages: maxRefImages,
      priceIn: priceIn,
      priceOut: priceOut,
      currency: currency,
      capabilitiesSource: CatalogSources.connection,
      priceSource: (priceIn != null || priceOut != null)
          ? CatalogSources.connection
          : null,
    );
  }

  /// Разбор заявленных размышлений модели.
  ///
  /// Уровни размышлений перечисляет ТОЛЬКО каталог: список
  /// `supported_efforts` сохраняется как есть, в исходном порядке,
  /// без сортировки и без ремапа none->off.
  ///
  /// H3-reasoning-catalog: если каталог уровней НЕ перечислил — уровни
  /// не создаются, ничего не выдумываем. Возвращается (null, true):
  /// reasoning остаётся null, а запись помечается «неизвестно»
  /// (reasoningUnknown = true). Это относится ко всем случаям:
  ///  - `reasoning: true` без списка уровней;
  ///  - карта reasoning без supported_efforts (в том числе только
  ///    default_effort без перечня);
  ///  - только имя параметра 'reasoning'/'reasoning_effort' в
  ///    supported_parameters.
  /// В UI капсула «Мышление» для таких моделей остаётся видимой, но
  /// неактивной (DISABLED) — уровней у неё нет.
  static (CatalogReasoning?, bool) _parseReasoning(
    Map<String, dynamic> m,
    Map<String, dynamic>? topProvider,
    List<String> supportedParams,
  ) {
    var mapCandidate = _asMap(m['reasoning']);
    var sawMarker = identical(m['reasoning'], true);
    final tpRaw = topProvider?['reasoning'];
    if (mapCandidate == null && !sawMarker) {
      mapCandidate = _asMap(tpRaw);
      sawMarker = identical(tpRaw, true);
    }
    if (mapCandidate != null) {
      final efforts = _asStringList(
        mapCandidate['supported_efforts'] ?? mapCandidate['supportedEfforts'],
      );
      if (efforts.isEmpty) {
        // Размышления заявлены, уровни не перечислены: уровней нет —
        // пустой набор и дефолтные списки не создаются (H3).
        return (null, true);
      }
      final def = _asString(
            mapCandidate['default_effort'] ?? mapCandidate['defaultEffort'],
          ) ??
          '';
      final mandatory = mapCandidate['mandatory'] == true;
      return (
        CatalogReasoning(
          levels: normalizeReasoningLevels(efforts, mandatory: mandatory),
          defaultEffort: normalizeReasoningEffort(def),
          mandatory: mandatory,
        ),
        false,
      );
    }
    if (sawMarker) {
      // reasoning: true без списка уровней: размышления заявлены,
      // уровней нет — не подставляем дефолтный список.
      return (null, true);
    }
    if (supportedParams.contains('reasoning') ||
        supportedParams.contains('reasoning_effort')) {
      // Имя параметра — не перечень уровней: уровни не создаются.
      return (null, true);
    }
    if (supportedParams.isNotEmpty) return (null, false);
    return (null, true);
  }

  static (double?, double?, String?) _parsePrice(
    Map<String, dynamic> m,
    Map<String, dynamic>? topProvider,
  ) {
    final spots = <Map<String, dynamic>>[
      m,
      if (topProvider != null) topProvider,
    ];
    // Стороны независимо из всех мест (вечер 2026-12-31): вход из
    // корня не должен терять выход из top_provider и наоборот.
    double? perMillionIn;
    double? perMillionOut;
    String? perMillionCurrency;
    for (final spot in spots) {
      final pricing = _asMap(spot['pricing']);
      perMillionIn ??= _asDouble(_pick(spot, const <String>[
            'prompt_per_million', 'input_per_million',
            'prompt_per_1m', 'input_per_1m',
          ])) ??
          (pricing == null
              ? null
              : _asDouble(_pick(pricing, const <String>[
                  'prompt_per_million', 'input_per_million',
                  'prompt_per_1m', 'input_per_1m',
                ])));
      perMillionOut ??= _asDouble(_pick(spot, const <String>[
            'completion_per_million', 'output_per_million',
            'completion_per_1m', 'output_per_1m',
          ])) ??
          (pricing == null
              ? null
              : _asDouble(_pick(pricing, const <String>[
                  'completion_per_million', 'output_per_million',
                  'completion_per_1m', 'output_per_1m',
                ])));
      perMillionCurrency ??=
          _asString(_pick(spot, const ['currency'])) ??
              (pricing == null ? null : _asString(pricing['currency']));
    }
    if (perMillionIn != null && perMillionOut != null) {
      return (perMillionIn, perMillionOut, perMillionCurrency);
    }
    for (final spot in spots) {
      final pricing = _asMap(spot['pricing']);
      if (pricing == null) continue;
      final inTok = _asDouble(pricing['prompt'] ?? pricing['input']);
      final outTok = _asDouble(pricing['completion'] ?? pricing['output']);
      if (inTok == null && outTok == null) continue;
      // P0: запись с pricing_units — контракт RouterAI: цена за
      // единицу из pricing_units[key], каждая сторона по своей
      // единице, масштаб по величине не угадывается ('token' —
      // всегда x1 000 000, иная/отсутствующая единица — не цена за
      // миллион токенов). Без pricing_units прежняя эвристика для
      // неизвестных провайдеров (OpenRouter: prompt за токен, USD).
      final units = _asMap(spot['pricing_units']) ??
          _asMap(pricing['units']);
      if (units != null) {
        double? side(double? v, List<String> keys) {
          if (v == null) return null;
          for (final key in keys) {
            if (pricing[key] == null) continue;
            final unit = _asString(units[key])?.toLowerCase();
            return unit == 'token' ? v * 1000000 : null;
          }
          return null;
        }

        final priceIn = side(inTok, const <String>['prompt', 'input']);
        final priceOut =
            side(outTok, const <String>['completion', 'output']);
        final mergedIn = perMillionIn ?? priceIn;
        final mergedOut = perMillionOut ?? priceOut;
        if (mergedIn == null && mergedOut == null) continue;
        return (
          mergedIn,
          mergedOut,
          _asString(pricing['currency']) ??
              _asString(spot['currency']) ??
              'RUB',
        );
      }
      double? s(double? v) =>
          v == null ? null : (v < 0.01 ? v * 1000000 : v);
      return (
        perMillionIn ?? s(inTok),
        perMillionOut ?? s(outTok),
        perMillionCurrency ?? _asString(pricing['currency']) ?? 'USD',
      );
    }
    if (perMillionIn != null || perMillionOut != null) {
      return (perMillionIn, perMillionOut, perMillionCurrency);
    }
    return (null, null, null);
  }

  // ---------- lookup ----------

  /// Итоговая запись по приоритету: connection -> openrouter ->
  /// curated -> fallback. Цены не добираются из справочников.
  Future<CatalogEntry> lookup(String connectionId, String modelId) async {
    await loadCache();
    final rawId = modelId.trim();
    final norm = ModelIdNormalizer.normalize(rawId);
    final entries = _cachedForId(connectionId);
    CatalogEntry? found = entries?[rawId];
    if (found == null && entries != null) {
      for (final candidate in entries.values) {
        if (ModelIdNormalizer.normalize(candidate.id) == norm) {
          found = candidate;
          break;
        }
      }
    }
    CatalogEntry entry = found ??
        CatalogEntry(
          connectionId: connectionId,
          id: rawId,
          reasoningUnknown: true,
          capabilitiesSource: CatalogSources.fallback,
        );
    var source = entry.capabilitiesSource;
    var refUsed = false;

    if (!_isKnownProviderConnection(connectionId, entry) &&
        _needsReference(entry)) {
      try {
        await openRouterReference.loadCache();
        unawaited(openRouterReference.sync());
        final ref = openRouterReference.find(rawId);
        if (ref != null) {
          final (filled, changed) = _fillFromReference(entry, ref);
          if (changed) {
            source = _upgradedSource(source, CatalogSources.openrouter);
            entry = filled;
            refUsed = true;
          }
        }
      } catch (_) {}
    }
    if (_needsCurated(entry)) {
      try {
        if (!CuratedParameterCatalog.isLoaded) {
          await CuratedParameterCatalog.load();
        }
        final spec = CuratedParameterCatalog.byId(rawId) ??
            (norm.isNotEmpty ? CuratedParameterCatalog.byId(norm) : null);
        if (spec != null && spec.hasAny) {
          final (filled, changed) = _fillFromCurated(entry, spec);
          if (changed) {
            source = _upgradedSource(source, CatalogSources.curated);
            entry = filled;
          }
        }
      } catch (_) {}
    }
    final rState = entry.reasoning != null
        ? 'задан'
        : (entry.reasoningUnknown ? 'неизвестен' : 'не заявлен');
    debugPrint('[caps] lookup "$rawId" (norm: $norm, conn: $connectionId): '
        'caps=$source, price=${entry.priceSource ?? 'нет'}, reasoning=$rState, '
        'type=${entry.type.isEmpty ? '?' : entry.type}, '
        'openrouter=${refUsed ? 'добрали' : 'нет'}');
    return entry;
  }

  static String _upgradedSource(String current, String candidate) =>
      current == CatalogSources.fallback ? candidate : current;

  bool _isKnownProviderConnection(String connectionId, CatalogEntry e) {
    final ids = <String>{
      connectionId.trim(),
      if (e.connectionId.trim().isNotEmpty) e.connectionId.trim(),
    };
    for (final id in ids) {
      final c = _connectionForId(id);
      if (c == null) continue;
      if (EndpointPolicy.isPolzaUrl(c.baseUrl) ||
          EndpointPolicy.isRouterAiUrl(c.baseUrl) ||
          EndpointPolicy.isOpenRouterUrl(c.baseUrl)) {
        return true;
      }
    }
    return false;
  }

  static bool _needsReference(CatalogEntry e) =>
      e.reasoningUnknown ||
      e.reasoning == null ||
      e.type.isEmpty ||
      e.supportsTools == null;

  static bool _needsCurated(CatalogEntry e) =>
      (e.aspectRatios.isEmpty &&
          e.resolutions.isEmpty &&
          e.durations.isEmpty) &&
      (e.type.isEmpty || e.type == 'image' || e.type == 'video');

  static (CatalogEntry, bool) _fillFromReference(
    CatalogEntry e,
    Map<String, dynamic> ref,
  ) {
    try {
      final params = _asStringList(ref['supportedParameters']);
      final r = _parseReasoning(
        <String, dynamic>{'reasoning': ref['reasoning']},
        null,
        params,
      );
      final refName = _asString(ref['name']);
      final changed = (e.name.isEmpty && refName != null) ||
          e.contextLength == null ||
          e.reasoning == null ||
          e.reasoningUnknown ||
          e.supportsTools == null;
      if (!changed) return (e, false);
      return (
        e.copyWith(
          name: e.name.isEmpty ? refName : null,
          contextLength: e.contextLength ?? _asInt(ref['contextLength']),
          reasoning: e.reasoning ?? r.$1,
          reasoningUnknown: false,
          clearReasoningUnknown: r.$1 != null,
          supportsTools: e.supportsTools ??
              (params.isNotEmpty
                  ? params.contains('tools') ||
                      params.contains('function_calling')
                  : null),
        ),
        true,
      );
    } catch (_) {
      return (e, false);
    }
  }

  static (CatalogEntry, bool) _fillFromCurated(
    CatalogEntry e,
    ModelParameters spec,
  ) {
    try {
      final durs = spec.durations;
      var durList = const <int>[];
      if (durs != null && !durs.isEmpty) {
        final disc = durs.discrete;
        if (disc != null && disc.isNotEmpty) {
          durList = List<int>.of(disc);
        } else if (durs.min != null && durs.max != null) {
          durList = <int>[durs.min!, durs.max!];
        } else {
          final only = durs.min ?? durs.max;
          if (only != null) durList = <int>[only];
        }
      }
      return (
        e.copyWith(
          aspectRatios: e.aspectRatios.isEmpty ? spec.aspectRatios : null,
          resolutions: e.resolutions.isEmpty ? spec.resolutions : null,
          durations: e.durations.isEmpty ? durList : null,
          qualities: e.qualities.isEmpty ? spec.qualities : null,
        ),
        true,
      );
    } catch (_) {
      return (e, false);
    }
  }
}

/// Глобальный экземпляр каталога по подключениям.
final ProviderCatalogService providerCatalog = ProviderCatalogService();
