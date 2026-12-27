// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:shared_preferences/shared_preferences.dart';

import '../../app_state.dart';
import '../auth/polza_auth_service.dart';
import '../catalog/catalog_entry.dart';
import '../catalog/provider_catalog_service.dart';
import '../models/model_identity.dart';
import '../providers/heuristic_rules.dart';
import '../security/endpoint_policy.dart';

/// Допустимые значения типа модели для ручного override.
///
/// R-AUDIO-1: добавлены аудио-типы 'tts' (POST /audio/speech) и
/// 'stt' (POST /audio/transcriptions) — каталог RouterAI сообщает их
/// как есть, теперь они и маршрутизируются исполнителями.
abstract final class ModelTypes {
  static const String auto = 'auto';
  static const String text = 'text';
  static const String image = 'image';
  static const String video = 'video';
  static const String tts = 'tts';
  static const String stt = 'stt';
  static const String unknown = 'unknown';
}

/// Хранилище ручного override типа модели. L49-B8: живые пути
/// ключу по тройке connectionId+providerId+modelId. Heal L49:
/// legacy-запись по строке модели при scoped-чтении мигрирует
/// в ключ тройки и удаляется (claim-on-first-use, как в
/// UserParamOverrideStore) — тип не теряется при обновлении и
/// не достаётся второму провайдеру. Вызов без идентичности
/// читает legacy, а при его отсутствии — единственную
/// scoped-запись модели.
class ModelTypeOverrideStore {
  static const String _prefix = 'model_type_override_';
  static const String _scopedPrefix = 'model_type_override_v2_';

  ModelTypeOverrideStore._();

  static final ModelTypeOverrideStore instance = ModelTypeOverrideStore._();

  static String keyFor(String modelId, {ModelIdentity? identity}) {
    if (identity != null && identity.isComplete) {
      return '$_scopedPrefix${identity.withModel(modelId).key}';
    }
    return '$_prefix${modelId.trim()}';
  }

  static String? _valid(String? raw) => switch (raw) {
        ModelTypes.text ||
        ModelTypes.image ||
        ModelTypes.video ||
        ModelTypes.tts ||
        ModelTypes.stt =>
          raw,
        _ => null,
      };

  static List<String> _scopedKeysFor(SharedPreferences p, String id) {
    final out = <String>[];
    for (final k in p.getKeys()) {
      if (!k.startsWith(_scopedPrefix)) continue;
      final parts = k.substring(_scopedPrefix.length).split('|');
      if (parts.length != 3) continue;
      if (Uri.decodeComponent(parts.last) == id) out.add(k);
    }
    return out;
  }

  Future<String?> loadOverride(String modelId,
      {ModelIdentity? identity}) async {
    final id = modelId.trim();
    if (id.isEmpty) return null;
    try {
      final p = await SharedPreferences.getInstance();
      final hit = _valid(p.getString(keyFor(id, identity: identity)));
      if (hit != null) return hit;
      if (identity != null && identity.isComplete) {
        final legacyKey = keyFor(id);
        final legacy = _valid(p.getString(legacyKey));
        if (legacy == null) return null;
        await p.setString(keyFor(id, identity: identity), legacy);
        await p.remove(legacyKey);
        return legacy;
      }
      final keys = _scopedKeysFor(p, id);
      if (keys.length != 1) return null;
      return _valid(p.getString(keys.single));
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String modelId, String type,
      {ModelIdentity? identity}) async {
    final id = modelId.trim();
    if (id.isEmpty) return;
    if (type != ModelTypes.text &&
        type != ModelTypes.image &&
        type != ModelTypes.video &&
        type != ModelTypes.tts &&
        type != ModelTypes.stt) {
      return;
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(keyFor(id, identity: identity), type);
      if (identity != null && identity.isComplete) {
        await p.remove(keyFor(id));
      }
    } catch (_) {}
  }

  Future<void> clear(String modelId, {ModelIdentity? identity}) async {
    final id = modelId.trim();
    if (id.isEmpty) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(keyFor(id, identity: identity));
      await p.remove(keyFor(id));
      if (identity == null || !identity.isComplete) {
        for (final k in _scopedKeysFor(p, id)) {
          await p.remove(k);
        }
      }
    } catch (_) {}
  }

  /// Единый идентификатор подключения для каталога, настроек и
  /// генерации. L49-B8: пресет считается подключением маршрута
  /// только когда его адрес И ключ совпали с маршрутом; раньше
  /// любой заполненный активный пресет перехватывал чужой маршрут
  /// (запрос RouterAI резолвился по каталогу пресета Polza).
  static String? resolveConnectionId({String? baseUrl, String? apiKey}) {
    final url = (baseUrl ?? '').trim();
    final key = (apiKey ?? '')
        .trim()
        .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');
    String normUrl(String v) =>
        v.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '');

    final pr = presets.active;
    if (pr != null &&
        pr.id != PresetStore.defaultPresetId &&
        pr.baseUrl.trim().isNotEmpty &&
        pr.apiKey.trim().isNotEmpty &&
        normUrl(url) == normUrl(pr.baseUrl) &&
        key == pr.apiKey.trim()) {
      return 'preset:${pr.id}';
    }
    // Heal L49: известный провайдер — по точному домену хоста,
    // не подстрокой (evilrouterai.example — не RouterAI).
    if (EndpointPolicy.isPolzaUrl(url)) return 'polza';
    if (EndpointPolicy.isRouterAiUrl(url)) return 'routerai';
    if (url.isEmpty || key.isEmpty) {
      if (polzaAuth.isAuthenticated &&
          polzaAuth.accessToken.trim().isNotEmpty) {
        return 'polza';
      }
      return null;
    }
    return 'global';
  }

  /// Единый резолвер типа: ручной override, затем каталог с
  /// [CatalogTypeSources.catalog], иначе [ModelTypes.unknown].
  /// Эвристики и curated не используются.
  ///
  /// R-CAT-1-catalog: служебные/аудио типы каталога возвращаются КАК ЕСТЬ.
  /// R-AUDIO-1: 'tts' и 'stt' — полноценные маршруты приложения
  /// (AudioSpeechExecutor / AudioTranscriptionExecutor);
  /// 'embedding'/'music'/'classification' по-прежнему честно пробрасываются
  /// как есть: исполнители увидят несовместимый тип, а не уведут модель
  /// в текстовый маршрут.
  Future<String> resolveType(
    String modelId, {
    String? connectionId,
    ModelIdentity? identity,
  }) async {
    final id = modelId.trim();
    if (id.isEmpty) return ModelTypes.unknown;
    final norm = HeuristicRules.normalize(id);
    // L49-B8: override типа — только своей тройки; без явной
    // идентичности берётся активная, а не старая запись по строке.
    final scoped = identity ?? activeModelIdentity();
    final ov = await loadOverride(id, identity: scoped) ??
        (norm.isNotEmpty && norm != id
            ? await loadOverride(norm, identity: scoped)
            : null);
    if (ov != null) return ov;

    final cid = connectionId ?? scoped.connectionId;
    if (cid.trim().isEmpty) return ModelTypes.unknown;
    try {
      final entry = await providerCatalog.lookup(cid, id);
      if (entry.typeSource != CatalogTypeSources.catalog) {
        return ModelTypes.unknown;
      }
      final type = entry.type.trim().toLowerCase();
      switch (type) {
        case 'chat':
        case 'text':
          return ModelTypes.text;
        case 'image':
          return ModelTypes.image;
        case 'video':
          return ModelTypes.video;
        case 'tts':
        case 'stt':
        case 'embedding':
        case 'music':
        case 'classification':
          return type;
        default:
          return ModelTypes.unknown;
      }
    } catch (_) {
      return ModelTypes.unknown;
    }
  }

  /// Совместимый алиас.
  Future<String> effectiveType(String modelId) => resolveType(modelId);
}
