// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/model_id_normalizer.dart';
import '../models/param_spec.dart';

/// Хранилище пользовательских override параметров моделей.
///
/// Пользователь может вручную задать параметры конкретной модели;
/// они сохраняются в SharedPreferences по ключу
/// 'model_params_override_<modelId>' как JSON [ModelParameters]
/// и переживают обновление приложения. Все операции терпимы к сбоям
/// хранилища: ошибка чтения/записи возвращает null/false, не роняя код.
class UserParamOverrideStore {
  static const String _prefix = 'model_params_override_';

  /// Полный ключ хранения для модели.
  static String keyFor(String modelId) =>
      '$_prefix${modelId.trim()}';

  /// Читает override модели; null — override не задан либо битый.
  Future<ModelParameters?> load(String modelId) async {
    final id = modelId.trim();
    if (id.isEmpty) return null;
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(keyFor(id));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return ModelParameters.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return null;
    }
  }

  /// V7-3 (Б2): единое чтение override по модели независимо от формы
  /// идентификатора, под которым запись была сохранена.
  ///
  /// Порядок кандидатов — как в [ActiveModelController._loadUserOverride]:
  ///  1) точный ключ по [rawModelId] (после трима);
  ///  2) нормализованный ключ [ModelIdNormalizer.normalize];
  ///  3) короткий ключ без префикса провайдера
  ///     [ModelIdNormalizer.withoutProviderPrefix].
  ///
  /// Раньше `load` проверял ТОЛЬКО точный ключ: панель сохраняла override
  /// по нормализованному id, а транслятор читал по сырому modelId —
  /// load возвращал null, и выбранная длительность молча сбрасывалась
  /// на дефолт каталога в toVideoBody.
  Future<ModelParameters?> loadForModel(String rawModelId) async {
    final id = rawModelId.trim();
    if (id.isEmpty) return null;
    final exact = await load(id);
    if (exact != null) return exact;
    final norm = ModelIdNormalizer.normalize(id);
    if (norm.isNotEmpty && norm != id) {
      final byNorm = await load(norm);
      if (byNorm != null) return byNorm;
    }
    final short = ModelIdNormalizer.withoutProviderPrefix(
      norm.isNotEmpty ? norm : id,
    );
    if (short.isNotEmpty && short != norm && short != id) {
      final byShort = await load(short);
      if (byShort != null) return byShort;
    }
    return null;
  }

  /// Сохраняет override модели: запись помечается isUserDefined=true
  /// и confidence='user', чтобы интерфейс отличал её от каталога.
  ///
  /// M1-store-seed: копия собирается ПОЛНОСТЬЮ по полям класса —
  /// ранее seed и type терялись (в JSON не писались, load возвращал
  /// null), т.к. конструктор копии их не передавал. toJson/fromJson
  /// в param_spec.dart учитывают оба поля, поэтому достаточно
  /// передать их в копию.
  Future<void> save(String modelId, ModelParameters params) async {
    final id = modelId.trim();
    if (id.isEmpty) return;
    final copy = ModelParameters(
      aspectRatios: params.aspectRatios,
      durations: params.durations,
      resolutions: params.resolutions,
      sizes: params.sizes,
      qualities: params.qualities,
      constraints: params.constraints,
      seed: params.seed,
      type: params.type,
      confidence: 'user',
      isUserDefined: true,
    );
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(keyFor(id), jsonEncode(copy.toJson()));
    } catch (_) {
      // Хранилище недоступно — override не сохранится, приложение работает.
    }
  }

  /// Удаляет override модели (если он был).
  Future<void> clear(String modelId) async {
    final id = modelId.trim();
    if (id.isEmpty) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(keyFor(id));
    } catch (_) {
      // Хранилище недоступно — сбрасывать нечего.
    }
  }

  /// Идентификаторы всех моделей, у которых задан override.
  Future<List<String>> allModelIdsWithOverride() async {
    try {
      final p = await SharedPreferences.getInstance();
      final keys = p.getKeys();
      final out = <String>[
        for (final k in keys)
          if (k.startsWith(_prefix) && k.length > _prefix.length)
            k.substring(_prefix.length),
      ];
      out.sort();
      return out;
    } catch (_) {
      return const <String>[];
    }
  }
}

/// Глобальный экземпляр хранилища override.
final UserParamOverrideStore userParamOverrideStore =
    UserParamOverrideStore();
