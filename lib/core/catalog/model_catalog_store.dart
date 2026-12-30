// Copyright (c) 2026 Minkail. All rights reserved.

// Избранное и недавние модели каталога. Хранятся по полной идентичности
// connectionId+providerId+modelId (#1059): одна строка модели у Polza и
// RouterAI — два разных избранных/недавних, не перетекают друг в друга.
// Переживают перезапуск (SharedPreferences); модель, пропавшая из
// каталога провайдера, из хранилища не удаляется и другой не заменяется.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/model_identity.dart';

class ModelCatalogUserStore extends ChangeNotifier {
  static const String _favoritesKey = 'model_catalog_favorites_v1';
  static const String _recentKey = 'model_catalog_recent_v1';
  static const int recentLimit = 12;

  final Set<String> _favoriteKeys = <String>{};
  final List<String> _recentKeys = <String>[];
  Future<void>? _loadFuture;
  bool _loaded = false;

  bool get isLoaded => _loaded;
  Set<String> get favoriteKeys => Set<String>.unmodifiable(_favoriteKeys);

  /// Недавние в порядке выбора: самая свежая первая.
  List<String> get recentKeys => List<String>.unmodifiable(_recentKeys);

  bool isFavorite(ModelIdentity identity) =>
      _favoriteKeys.contains(identity.key);

  Future<void> load() => _loadFuture ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _favoriteKeys
        ..clear()
        ..addAll(_decodeKeys(prefs.getString(_favoritesKey)));
      _recentKeys
        ..clear()
        ..addAll(_decodeKeys(prefs.getString(_recentKey)))
        ..removeWhere((key) => parseIdentityKey(key) == null);
      if (_recentKeys.length > recentLimit) {
        _recentKeys.removeRange(recentLimit, _recentKeys.length);
      }
    } catch (_) {
      // Битое хранилище не роняет каталог: избранное/недавние пусты.
    }
    _loaded = true;
    notifyListeners();
  }

  static List<String> _decodeKeys(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <String>[];
      final out = <String>[];
      for (final e in decoded) {
        final key = e?.toString().trim() ?? '';
        if (key.isNotEmpty && parseIdentityKey(key) != null) out.add(key);
      }
      return out;
    } catch (_) {
      return const <String>[];
    }
  }

  /// Разбор ключа идентичности обратно в тройку; null — битый ключ.
  static ModelIdentity? parseIdentityKey(String key) {
    final parts = key.split('|');
    if (parts.length != 3) return null;
    try {
      final identity = ModelIdentity(
        connectionId: Uri.decodeComponent(parts[0]),
        providerId: Uri.decodeComponent(parts[1]),
        modelId: Uri.decodeComponent(parts[2]),
      );
      return identity.isComplete ? identity : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _favoritesKey,
        jsonEncode(<String>[..._favoriteKeys]),
      );
      await prefs.setString(_recentKey, jsonEncode(<String>[..._recentKeys]));
    } catch (_) {}
  }

  /// Переключить избранное; возвращает новое состояние.
  Future<bool> toggleFavorite(ModelIdentity identity) async {
    await load();
    final key = identity.key;
    final bool nowFavorite;
    if (_favoriteKeys.contains(key)) {
      _favoriteKeys.remove(key);
      nowFavorite = false;
    } else {
      _favoriteKeys.add(key);
      nowFavorite = true;
    }
    notifyListeners();
    await _persist();
    return nowFavorite;
  }

  /// Записать явный выбор модели пользователем (каталог/быстрый доступ).
  Future<void> recordRecent(ModelIdentity identity) async {
    if (!identity.isComplete) return;
    await load();
    final key = identity.key;
    _recentKeys
      ..remove(key)
      ..insert(0, key);
    if (_recentKeys.length > recentLimit) {
      _recentKeys.removeRange(recentLimit, _recentKeys.length);
    }
    notifyListeners();
    await _persist();
  }

  /// Сброс межтестового состояния (только тесты).
  @visibleForTesting
  void debugResetForTest() {
    _loadFuture = null;
    _loaded = false;
    _favoriteKeys.clear();
    _recentKeys.clear();
  }
}

/// Глобальный экземпляр избранного/недавних каталога.
final ModelCatalogUserStore modelCatalogUserStore = ModelCatalogUserStore();
