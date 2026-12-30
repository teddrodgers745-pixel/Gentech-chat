// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/auth/polza_auth_service.dart';
import 'core/models/learned_reasoning.dart';
import 'core/models/model_identity.dart';
import 'core/auth/routerai_auth_service.dart';
import 'core/catalog/provider_catalog_service.dart';
import 'core/finance/finance_ledger.dart';
import 'core/history/history_db.dart';
import 'core/search/search_strategy.dart';
import 'core/security/endpoint_policy.dart';
import 'core/security/secure_secret_store.dart';
import 'core/storage.dart';
import 'models.dart';
import 'theme.dart';

final AppSettings settings = AppSettings();
final ChatStore store = ChatStore();
final PresetStore presets = PresetStore();

int _idSeq = 0;

/// Уникальный идентификатор: время плюс счётчик. Только microsecondsSinceEpoch
/// недостаточно: на части устройств точность времени миллисекундная, и
/// инструменты, созданные подряд (например, из MCP-каталога), получали
/// одинаковые id — из-за этого в редакторе пресета тумблеры «слипались».
String newId() {
  _idSeq += 1;
  return '${DateTime.now().microsecondsSinceEpoch}-$_idSeq';
}

/// Итоговая конфигурация запроса: активный пресет либо глобальные настройки.
class EffectiveConfig {
  final String baseUrl;
  final String apiKey;
  final String model;
  final String systemPrompt;
  final bool stream;
  final double? temperature;

  /// A2-2: имя подключения, которому принадлежит [apiKey]
  /// ('Polza AI', 'RouterAI', 'пресета «…»', 'подключения из настроек';
  /// '' — деградировавший незаполненный конфиг). Используется карточкой
  /// ошибки, чтобы честно назвать нужное подключение.
  final String providerLabel;

  const EffectiveConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    required this.systemPrompt,
    required this.stream,
    required this.temperature,
    this.providerLabel = '',
  });
}

/// A2-2: у активного подключения нет ключа — честная ошибка вместо
/// подмены ключом чужого провайдера. [providerLabel] называет нужное
/// подключение (карточка ошибки в чате показывает его пользователю).
class MissingConnectionKeyException implements Exception {
  final String providerLabel;

  const MissingConnectionKeyException(this.providerLabel);

  @override
  String toString() =>
      'Нет ключа для подключения $providerLabel. Войдите через '
      '$providerLabel или укажите его API-ключ в настройках.';
}

/// A2-2: классификация подключения по адресу. 'RouterAI' и 'Polza AI'
/// определяются по домену (тот же источник правды, что в
/// ChatService._isRouterAi/_isPolza); '' — адрес не задан; 'custom' —
/// сторонний провайдер с собственным ключом.
String _connectionProviderOf(String url) {
  // L49-A: точный домен по разобранному URI, не подстрока:
  // evilpolza.ai и polza.ai.evil.example — не Polza.
  final service = EndpointPolicy.serviceOf(url);
  return service;
}

/// L49-A: ключ Gemini Live — только ключ отдельного Google-подключения
/// (пресет или настройки, чей baseUrl указывает ровно на
/// generativelanguage.googleapis.com). Ключ активного подключения
/// Polza/RouterAI в Google никогда не уходит; без Google-подключения
/// Live честно недоступен (пустая строка).
String googleLiveApiKey() {
  final active = presets.active;
  if (active != null &&
      EndpointPolicy.isGoogleLiveUrl(active.baseUrl) &&
      active.apiKey.trim().isNotEmpty) {
    return active.apiKey.trim();
  }
  for (final preset in presets.items) {
    if (EndpointPolicy.isGoogleLiveUrl(preset.baseUrl) &&
        preset.apiKey.trim().isNotEmpty) {
      return preset.apiKey.trim();
    }
  }
  if (EndpointPolicy.isGoogleLiveUrl(settings.baseUrl) &&
      settings.apiKey.trim().isNotEmpty) {
    return settings.apiKey.trim();
  }
  return '';
}

/// Модель Google-подключения для Live (пустая — модель по умолчанию
/// провайдера Live, а не модель активного Polza/RouterAI-подключения).
String googleLiveModel() {
  final active = presets.active;
  if (active != null && EndpointPolicy.isGoogleLiveUrl(active.baseUrl)) {
    return active.model.trim();
  }
  for (final preset in presets.items) {
    if (EndpointPolicy.isGoogleLiveUrl(preset.baseUrl)) {
      return preset.model.trim();
    }
  }
  if (EndpointPolicy.isGoogleLiveUrl(settings.baseUrl)) {
    return settings.model.trim();
  }
  return '';
}

/// Активный пресет имеет приоритет; если он не выбран — работают прежние
/// настройки (совместимость со старыми данными). Если адрес или ключ пусты,
/// но пользователь авторизован в Polza AI, автоматически подставляются
/// OAuth-токен и Base URL Polza — переключение пресетов больше не роняет
/// запросы с ошибкой ключа.
///
/// A2-2: адрес и ключ ВСЕГДА из одного источника. Если у активного
/// подключения (RouterAI, Polza) нет ключа ни в сессии, ни в пресете, ни
/// в настройках — бросается [MissingConnectionKeyException]: Polza-токен
/// больше НИКОГДА не уходит в запрос на routerai.ru, и наоборот.
EffectiveConfig effectiveConfig() {
  final polzaKey =
      polzaAuth.isAuthenticated ? polzaAuth.accessToken.trim() : '';
  final polzaUrl = PolzaAuthService.polzaBaseUrl;

  final routerKey =
      routerAiAuth.isAuthenticated ? routerAiAuth.accessToken.trim() : '';
  final routerUrl = RouterAiAuthService.routeraiBaseUrl;

  final settingsUrl = settings.baseUrl.trim();
  final settingsKey = settings.apiKey.trim();
  final settingsProvider = _connectionProviderOf(settingsUrl);

  final pr = presets.active;
  final presetUrl = pr?.baseUrl.trim() ?? '';
  final presetKey = pr?.apiKey.trim() ?? '';
  final presetName = pr?.name ?? '';
  final presetModel = pr?.model.trim() ?? '';
  final presetSystem = pr?.systemPrompt ?? '';
  final presetStream = pr?.stream ?? true;
  final presetTemperature = pr?.temperature;
  final isUserPreset = pr != null && pr.id != PresetStore.defaultPresetId;
  final presetProvider = _connectionProviderOf(presetUrl);
  final presetFilled = presetUrl.isNotEmpty && presetKey.isNotEmpty;

  // R-AUTH-1-switch: точка правды активного подключения — settings.baseUrl
  // (её записывают кнопка «Использовать в чате» и ручной ввод). Если обе
  // OAuth-сессии живы, а адрес указывает на routerai.ru — работает RouterAI;
  // иначе — Polza. Раньше Polza-ветка стояла первой и всегда перебивала
  // RouterAI: кнопка «Использовать в чате» не переключала фактический
  // маршрут запросов.
  final routerRequested =
      routerKey.isNotEmpty && EndpointPolicy.isRouterAiUrl(settingsUrl);

  // A2-2: ключ выбирается ТОЛЬКО среди источников, принадлежащих тому же
  // провайдеру, что и адрес запроса. Порядок: OAuth-сессия (самый свежий
  // ключ — приоритет живого токена из «Фикса 401») -> ключ пресета того же
  // провайдера -> ключ настроек того же провайдера. Чужой ключ (например,
  // Polza-токен для адреса routerai.ru) не подставляется никогда; при
  // отсутствии ключа у подключения — честная ошибка.
  String keyForProvider(String provider) {
    switch (provider) {
      case 'RouterAI':
        if (routerKey.isNotEmpty) return routerKey;
        if (presetKey.isNotEmpty && presetProvider == 'RouterAI') {
          return presetKey;
        }
        if (settingsKey.isNotEmpty && settingsProvider == 'RouterAI') {
          return settingsKey;
        }
        throw const MissingConnectionKeyException('RouterAI');
      case 'Polza AI':
        if (polzaKey.isNotEmpty) return polzaKey;
        if (presetKey.isNotEmpty && presetProvider == 'Polza AI') {
          return presetKey;
        }
        if (settingsKey.isNotEmpty && settingsProvider == 'Polza AI') {
          return settingsKey;
        }
        throw const MissingConnectionKeyException('Polza AI');
    }
    return '';
  }

  // Фикс 401 (часть 2): при активной сессии Polza AI живой OAuth-токен
  // (polzaAuth.accessToken) имеет приоритет над settings.apiKey и ключом
  // пресета — иначе запросы уходили с устаревшим ключом из настроек либо
  // пресета и падали с «Неверный API-ключ (401)», хотя
  // polzaAuth.isAuthenticated был true. Исключение — явный пресет
  // ДРУГОГО провайдера: baseUrl содержит 'routerai.ru' и не содержит
  // 'polza.ai' — такой пресёт используется целиком (pr.baseUrl + ключ
  // строго RouterAI-источников).
  if (polzaAuth.isAuthenticated) {
    final otherProvider = isUserPreset && presetProvider == 'RouterAI';
    if (otherProvider) {
      // Пресет явно указывает на RouterAI: адрес — из пресета, ключ —
      // ТОЛЬКО RouterAI-источники (сессия RouterAI / ключ RouterAI-пресета /
      // ключ настроек RouterAI). Polza-токен сюда не подставляется: при
      // отсутствии RouterAI-ключа — честная ошибка «нет ключа RouterAI».
      return EffectiveConfig(
        baseUrl: presetUrl,
        apiKey: keyForProvider('RouterAI'),
        model: pr.model.trim(),
        systemPrompt: isUserPreset ? presetSystem : settings.systemPrompt,
        stream: pr.stream,
        temperature: isUserPreset ? presetTemperature : null,
        providerLabel: 'RouterAI',
      );
    }
    // R-AUTH-1-switch: обе сессии авторизованы, пользователь явно активировал
    // RouterAI — подключение целиком из RouterAI-сессии (ключ sk-... +
    // Base URL routerai.ru/api/v1), модель и поведение — из активного
    // пресета либо настроек.
    if (routerRequested) {
      assert(() {
        debugPrint(
          '[auth] effectiveConfig: Polza и RouterAI авторизованы, '
          'активен RouterAI (settings.baseUrl -> routerai.ru)',
        );
        return true;
      }());
      return EffectiveConfig(
        baseUrl: routerUrl,
        apiKey: keyForProvider('RouterAI'),
        model: (pr?.model ?? settings.model).trim(),
        systemPrompt: isUserPreset ? presetSystem : settings.systemPrompt,
        stream: pr?.stream ?? true,
        temperature: isUserPreset ? presetTemperature : null,
        providerLabel: 'RouterAI',
      );
    }
    // Пользователь залогинен в Polza AI и пресет не указывает явно на
    // RouterAI: подключение целиком из Polza-сессии (токен + Base URL),
    // модель и поведение — из активного пресета, как раньше.
    // Фикс 401 (финал): polzaAuth.accessToken здесь имеет НАИВЫСШИЙ
    // приоритет — никакие старые settings.apiKey или pr.apiKey не могут
    // его перебить (исключение — только явный RouterAI-пресет выше).
    assert(() {
      debugPrint(
        '[auth] effectiveConfig: Polza OAuth активна, '
        'ключ: ${polzaKey.length >= 8 ? polzaKey.substring(0, 8) : polzaKey}',
      );
      return true;
    }());
    return EffectiveConfig(
      baseUrl: polzaUrl,
      apiKey: keyForProvider('Polza AI'),
      model: (pr?.model ?? settings.model).trim(),
      systemPrompt: isUserPreset ? presetSystem : settings.systemPrompt,
      stream: pr?.stream ?? true,
      temperature: isUserPreset ? presetTemperature : null,
      providerLabel: 'Polza AI',
    );
  }
  if (routerAiAuth.isAuthenticated) {
    // Приоритет 2: активна OAuth-сессия RouterAI (Polza не авторизован) —
    // подключение целиком из RouterAI-сессии (ключ sk-... + Base URL
    // routerai.ru/api/v1), модель и поведение — из активного пресета
    // либо настроек, как в Polza-ветке.
    assert(() {
      debugPrint(
        '[auth] effectiveConfig: RouterAI OAuth активна, '
        'ключ: ${routerKey.length >= 8 ? routerKey.substring(0, 8) : routerKey}',
      );
      return true;
    }());
    return EffectiveConfig(
      baseUrl: routerUrl,
      apiKey: keyForProvider('RouterAI'),
      model: (pr?.model ?? settings.model).trim(),
      systemPrompt: isUserPreset ? presetSystem : settings.systemPrompt,
      stream: pr?.stream ?? true,
      temperature: isUserPreset ? presetTemperature : null,
      providerLabel: 'RouterAI',
    );
  }
  // Сессий нет. Заполненный пользовательский пресет используется ЦЕЛИКОМ:
  // адрес и ключ из одного источника (одна сущность — нулевой риск смешения).
  if (isUserPreset && presetFilled) {
    return EffectiveConfig(
      baseUrl: presetUrl,
      apiKey: presetKey,
      model: presetModel,
      systemPrompt: presetSystem,
      stream: presetStream,
      temperature: presetTemperature,
      providerLabel: presetProvider == 'custom'
          ? 'пресета «$presetName»'
          : presetProvider,
    );
  }
  // Подключение из глобальных настроек: адрес настроек определяет
  // провайдера, ключ берётся только из того же источника (настройки).
  // Прежнее по-полевое смешивание (адрес настроек/пресета + ключ Polza) —
  // невозможно: при RouterAI/Polza-адресе без ключа бросается честная
  // ошибка, а не подмена чужим токеном.
  if (settingsUrl.isNotEmpty) {
    if (settingsProvider == 'RouterAI') {
      // Сессий нет: единственный источник ключа RouterAI — настройки.
      if (settingsKey.isEmpty) {
        throw const MissingConnectionKeyException('RouterAI');
      }
      return EffectiveConfig(
        baseUrl: settingsUrl,
        apiKey: settingsKey,
        model: (pr?.model ?? settings.model).trim(),
        systemPrompt: isUserPreset ? presetSystem : settings.systemPrompt,
        stream: pr?.stream ?? true,
        temperature: isUserPreset ? presetTemperature : null,
        providerLabel: 'RouterAI',
      );
    }
    if (settingsProvider == 'Polza AI') {
      if (settingsKey.isEmpty) {
        throw const MissingConnectionKeyException('Polza AI');
      }
      return EffectiveConfig(
        baseUrl: settingsUrl,
        apiKey: settingsKey,
        model: (pr?.model ?? settings.model).trim(),
        systemPrompt: isUserPreset ? presetSystem : settings.systemPrompt,
        stream: pr?.stream ?? true,
        temperature: isUserPreset ? presetTemperature : null,
        providerLabel: 'Polza AI',
      );
    }
    // Сторонний провайдер: адрес и ключ — из настроек (один источник).
    // Пустой ключ здесь не подменяем чужим (сохраняем прежнее поведение).
    return EffectiveConfig(
      baseUrl: settingsUrl,
      apiKey: settingsKey,
      model: (pr?.model ?? settings.model).trim(),
      systemPrompt: isUserPreset ? presetSystem : settings.systemPrompt,
      stream: pr?.stream ?? true,
      temperature: isUserPreset ? presetTemperature : null,
      providerLabel: 'подключения из настроек',
    );
  }
  // Адрес не настроен и сессий нет: прежнее деградировавшее поведение —
  // пустые адрес и ключ (запрос всё равно невозможен); чужие ключи
  // не подставляются.
  return EffectiveConfig(
    baseUrl: '',
    apiKey: settingsKey,
    model: (pr?.model ?? settings.model).trim(),
    systemPrompt: settings.systemPrompt,
    // Тумблер «Поток (Stream)» активного (в т.ч. дефолтного) пресета
    // управляет стримингом; без пресета — прежнее поведение (stream: true).
    stream: pr?.stream ?? true,
    temperature: null,
  );
}

/// L49-B8: идентичность активной модели — connectionId +
/// providerId + modelId фактического маршрута effectiveConfig().
/// Пользовательский пресет, чьи адрес и ключ совпали с маршрутом,
/// даёт подключение 'preset:<id>'; OAuth-сессии и настройки —
/// 'polza'/'routerai'/'global' по адресу. Одна строка модели у
/// двух провайдеров — две разные идентичности.
ModelIdentity activeModelIdentity() {
  EffectiveConfig? cfg;
  try {
    cfg = effectiveConfig();
  } catch (_) {
    cfg = null;
  }
  final pr = presets.active;
  final isUserPreset =
      pr != null && pr.id != PresetStore.defaultPresetId;
  if (cfg == null) {
    return ModelIdentity(
      connectionId: isUserPreset ? 'preset:${pr.id}' : 'global',
      providerId: providerIdForBaseUrl(
        isUserPreset ? pr.baseUrl : settings.baseUrl,
        explicit: isUserPreset ? pr.providerId : '',
      ),
      modelId: (isUserPreset && pr.model.trim().isNotEmpty
              ? pr.model
              : settings.model)
          .trim(),
    );
  }
  final presetMatchesRoute = isUserPreset &&
      pr.baseUrl.trim().isNotEmpty &&
      pr.apiKey.trim().isNotEmpty &&
      cfg.baseUrl.trim() == pr.baseUrl.trim() &&
      cfg.apiKey.trim() == pr.apiKey.trim();
  return ModelIdentity(
    connectionId: presetMatchesRoute
        ? 'preset:${pr.id}'
        : connectionIdForBaseUrl(cfg.baseUrl),
    providerId: providerIdForBaseUrl(
      cfg.baseUrl,
      explicit: presetMatchesRoute ? pr.providerId : '',
    ),
    modelId: cfg.model.trim(),
  );
}

class PresetStore extends ChangeNotifier {
  /// Идентификатор системного дефолтного пресета: создаётся автоматически
  /// при смене модели без активного пресета; удалить его нельзя.
  static const String defaultPresetId = 'system-default';

  final List<Preset> _items = [];
  String _activeId = '';

  List<Preset> get items => List.unmodifiable(_items);

  Preset? get active {
    for (final p in _items) {
      if (p.id == _activeId) return p;
    }
    return null;
  }

  /// Алиас для единообразного доступа к активному пресету.
  Preset? get activePreset => active;

  Preset? byId(String id) {
    for (final p in _items) {
      if (p.id == id) return p;
    }
    return null;
  }

  Future<void> load() async {
    // L49-A: ключи пресетов читаются из Keystore, legacy plain-ключи
    // мигрируют внутри Storage.getPresets с проверкой записи.
    final loaded = await storage.getPresets();
    _items
      ..clear()
      ..addAll(loaded);
    _activeId = await storage.getString('activePresetId') ?? '';
    if (active == null) _activeId = '';
  }

  Future<void> _persist() async {
    // L49-A: plain JSON без ключей; ключи — в Keystore (Storage).
    await storage.setPresets(_items);
  }

  Future<void> setActive(String id) async {
    if (byId(id) == null) return;
    _activeId = id;
    await storage.setString('activePresetId', id);
    notifyListeners();
  }

  Future<void> clearActive() async {
    _activeId = '';
    await storage.setString('activePresetId', '');
    notifyListeners();
  }

  Future<void> upsert(Preset preset) async {
    final i = _items.indexWhere((x) => x.id == preset.id);
    if (i >= 0) {
      _items[i] = preset;
    } else {
      _items.add(preset);
    }
    await _persist();
    notifyListeners();
  }

  /// Обновляет модель активного пресета и сохраняет его в
  /// SharedPreferences. Пресет — единственный источник истины для модели;
  /// вызывается из ActiveModelController.setModel и из быстрых смен
  /// модели в интерфейсе.
  ///
  /// Если активного пресета нет, создаётся «Системный дефолтный пресет»
  /// ([defaultPresetId]) — его нельзя удалить, он отражает глобальные
  /// настройки подключения, а модель хранит в себе.
  Future<void> updateActivePresetModel(String newModelId) async {
    final pr = active ?? _ensureDefaultPreset();
    pr.model = newModelId;
    await _persist();
    notifyListeners();
  }

  /// Обновляет тумблер «Поток (Stream)» активного пресета и сохраняет
  /// его в SharedPreferences. Если активного пресета нет, создаётся
  /// системный дефолтный — как у updateActivePresetModel.
  Future<void> updateActivePresetStream(bool value) async {
    final pr = active ?? _ensureDefaultPreset();
    pr.stream = value;
    await _persist();
    notifyListeners();
  }

  /// Создаёт (при отсутствии) системный дефолтный пресет и делает его
  /// активным. Адрес, ключ и промпт берутся из текущих настроек.
  Preset _ensureDefaultPreset() {
    var pr = byId(defaultPresetId);
    if (pr == null) {
      pr = Preset(
        id: defaultPresetId,
        name: 'Системный дефолтный пресет',
        baseUrl: settings.baseUrl,
        apiKey: settings.apiKey,
        model: settings.model,
        systemPrompt: settings.systemPrompt,
        stream: true,
      );
      _items.add(pr);
    }
    if (_activeId != defaultPresetId) {
      _activeId = defaultPresetId;
      storage.setString('activePresetId', defaultPresetId);
    }
    return pr;
  }

  /// Системный дефолтный пресет удалить нельзя.
  Future<void> remove(String id) async {
    if (id == defaultPresetId) return;
    _items.removeWhere((x) => x.id == id);
    if (_activeId == id) {
      _activeId = '';
      await storage.setString('activePresetId', '');
    }
    await _persist();
    notifyListeners();
  }
}

class AppSettings extends ChangeNotifier {
  /// Кэш SharedPreferences для load/_persist: значение заполняет load(),
  /// а _persist использует его без повторного getInstance.
  SharedPreferences? _prefs;

  String apiKey = '';

  /// Адрес провайдера и модель вводятся пользователем:
  /// по умолчанию поля пустые (подсказки — в hintText).
  String baseUrl = '';
  String model = '';
  String systemPrompt = '';
  String paletteId = 'light';
  String bodyFont = 'Literata';
  String codeFont = 'JetBrains Mono';
  double lineHeight = 1.5;

  /// Экономика: показывать ли стоимость ответов (по умолчанию включено).
  bool showCost = true;

  /// Валюта стоимости ('RUB', 'USD', 'EUR', 'CNY').
  String currency = 'RUB';

  /// Автоозвучка новых ответов модели (TTS), по умолчанию выключена.
  bool autoTts = false;

  /// Встроенный «Базовый поиск в интернете» для пресетов с поддержкой поиска.
  bool webSearchEnabled = true;

  /// Режим поиска в интернете: 'off', 'polza', 'sonar', 'deepseek'.
  String webSearchMode = 'off';

  /// Режим поиска (SearchMode): off, native, provider, modelAsTool,
  /// customApi. Хранится строкой (имя enum) в SharedPreferences.
  String searchMode = 'off';

  /// Ключ пользовательского поискового API (режим customApi).
  String customSearchApiKey = '';

  /// Модель-инструмент поиска (режим modelAsTool): идентификатор модели.
  String searchToolModel = '';

  /// Поддерживает ли активный провайдер серверный инструмент веб-поиска
  /// ('type': 'web_search'). Определяется лёгким probe-запросом при выборе
  /// режима «Провайдер» в настройках; true — инструмент добавляется
  /// в тело каждого запроса /chat/completions.
  bool webSearchSupported = false;

  /// Поддерживает ли активный провайдер поиск в режиме «Провайдер»
  /// (SearchMode.provider). Сохраняется в SharedPreferences под ключом
  /// 'isProviderSearchSupported'; определяется кнопкой «Проверить
  /// поддержку» в настройках поиска.
  bool providerSearchSupported = false;

  /// Уровень размышлений, который уйдёт в следующий POST (Reasoning
  /// Effort). Хранится строкой: значения и список допустимых приходят
  /// из каталога активной модели — здесь не хардкодятся.
  ///
  /// H3-reasoning-catalog: пустая строка — у модели нет reasoning
  /// (уровней из каталога нет): в тело запроса ключ "reasoning" не
  /// добавляется. Значение 'off' больше не выбирается в UI и никогда
  /// не подставляется контроллером.
  /// Для моделей с reasoning контроллер выставляет default_effort.
  String reasoningLevel = '';

  /// Выбор пользователя ПО КАЖДОЙ модели (ключ ModelIdentity ->
  /// уровень; L49-B8: одна модель у двух провайдеров не делит
  /// выбор).
  /// Используется, когда модель снова становится активной. Если записи
  /// нет, контроллер берёт default_effort каталога либо первый
  /// допустимый уровень.
  final Map<String, String> reasoningByModel = <String, String>{};

  /// L43: уровни мышления, названные самим провайдером в ошибке
  /// reasoning_effort (RouterAI каталогом значений не отдаёт).
  /// Ключ — learnedReasoningKey(baseUrl, model), значение — список
  /// в исходном порядке провайдера. Переживает перезапуск.
  final Map<String, List<String>> learnedReasoningLevels =
      <String, List<String>>{};

  /// Сортировка провайдеров Polza в теле запроса (provider.sort):
  /// 'price' (по умолчанию — самый дешёвый), 'latency', 'throughput'.
  /// Конкретный провайдер не закрепляется; автоматический автороутинг
  /// не считается доказательством минимальной цены. Полный UI выбора
  /// провайдера пока не строится — настройка хранится и уходит в тела
  /// запросов (чат + медиа).
  String providerSort = 'price';

  /// L60: запомненные тип содержимого и длина «Создания документа»
  /// (чипы под плюсиком, как медиа-пресеты). Тип отделён от формата
  /// сохранения, длина — словами/тезисами, а не страницами.
  String documentContentType = 'document';
  String documentLength = 'normal';

  /// Режим для профи (Advanced): полные настройки вместо быстрой настройки.
  bool advancedMode = true;

  /// Главный тумблер экрана «Коннекторы»: использовать ли MCP-серверы.
  /// По умолчанию включён — прежнее поведение не меняется.
  bool mcpEnabled = true;

  /// L67-first-launch: первый запуск пройден либо пропущен кнопкой
  /// «Позже». Онбординг показывается только без подключённого
  /// провайдера и пока этот флаг не выставлен; существующий
  /// пользователь с подключением его не видит, а флаг выставляется
  /// молча при старте с подключением. Никакие другие настройки
  /// при этом не сбрасываются.
  bool onboardingDone = false;

  /// Размер шрифта вынесен отдельно, чтобы щипок не перестраивал всё приложение.
  final ValueNotifier<double> fontSizeN = ValueNotifier<double>(16);

  Palette get palette =>
      palettes.firstWhere((x) => x.id == paletteId, orElse: () => palettes.first);

  /// Текущий идентификатор модели (активный пресет, иначе — настройки).
  String get currentModelId {
    final active = presets.active?.model.trim() ?? '';
    if (active.isNotEmpty) return active;
    return model.trim();
  }

  /// L49-A/L50: чтение секрета настроек. Legacy plain-значение
  /// мигрирует в Keystore и удаляется всегда (файл настроек входит
  /// в Android Backup); явный
  /// пустой legacy-ключ (старая версия писала '') означает «ключа
  /// нет» и очищает Keystore; отсутствие legacy-ключа — читаем
  /// Keystore.
  Future<String> _loadSecret(
    SharedPreferences p,
    String legacyKey,
    String secretName,
  ) async {
    if (p.containsKey(legacyKey)) {
      final legacy = p.getString(legacyKey) ?? '';
      if (legacy.trim().isEmpty) {
        await secureSecrets.delete(secretName);
        await p.remove(legacyKey);
        return '';
      }
      final migrated = await secureSecrets.migrateLegacy(
        name: secretName,
        legacyValue: legacy,
        deleteLegacy: () => p.remove(legacyKey),
      );
      return migrated ?? legacy;
    }
    return await secureSecrets.read(secretName) ?? '';
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _prefs = p;
    apiKey = await _loadSecret(p, 'apiKey', SecretNames.settingsApiKey);
    baseUrl = p.getString('baseUrl') ?? baseUrl;
    model = p.getString('model') ?? model;
    systemPrompt = p.getString('systemPrompt') ?? systemPrompt;
    paletteId = p.getString('paletteId') ?? paletteId;
    bodyFont = p.getString('bodyFont') ?? bodyFont;
    codeFont = p.getString('codeFont') ?? codeFont;
    lineHeight = p.getDouble('lineHeight') ?? lineHeight;
    fontSizeN.value = p.getDouble('fontSize') ?? 16;
    autoTts = p.getBool('autoTts') ?? false;
    showCost = p.getBool('showCost') ?? true;
    currency = p.getString('currency') ?? 'RUB';
    webSearchEnabled = p.getBool('webSearchEnabled') ?? true;
    webSearchMode = p.getString('webSearchMode') ?? 'off';
    final rawSearchMode = p.getString('searchMode') ?? 'off';
    searchMode = SearchModes.isKnownId(rawSearchMode) ? rawSearchMode : 'off';
    customSearchApiKey = await _loadSecret(
      p,
      'customSearchApiKey',
      SecretNames.customSearchApiKey,
    );
    searchToolModel = p.getString('searchToolModel') ?? '';
    webSearchSupported = p.getBool('webSearchSupported') ?? false;
    providerSearchSupported =
        p.getBool('isProviderSearchSupported') ?? false;
    // Список допустимых усилий — только из каталога; здесь не валидируем,
    // сохраняем строку как есть (незнакомое значение уходит в запрос).
    reasoningLevel = p.getString('reasoningLevel') ?? '';
    final rawByModel = p.getString('reasoningByModel');
    if (rawByModel != null && rawByModel.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawByModel);
        if (decoded is Map) {
          reasoningByModel.clear();
          decoded.forEach((k, v) {
            if (v is String) {
              reasoningByModel[k.toString()] = v;
            }
          });
        }
      } catch (_) {
        // Битый JSON — оставляем пустую карту.
      }
    }
    final rawLearned = p.getString('learnedReasoningLevels');
    if (rawLearned != null && rawLearned.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawLearned);
        if (decoded is Map) {
          learnedReasoningLevels.clear();
          decoded.forEach((k, v) {
            if (v is List) {
              final levels = <String>[
                for (final e in v)
                  if (e is String && e.trim().isNotEmpty) e.trim(),
              ];
              if (levels.isNotEmpty) {
                learnedReasoningLevels[k.toString()] = levels;
              }
            }
          });
        }
      } catch (_) {}
    }
    // Сортировка провайдеров: только документированные значения.
    final rawSort = (p.getString('providerSort') ?? 'price').trim().toLowerCase();
    providerSort =
        const <String>{'price', 'latency', 'throughput'}.contains(rawSort)
            ? rawSort
            : 'price';
    final rawDocType =
        (p.getString('documentContentType') ?? 'document').trim();
    documentContentType = const <String>{
      'document', 'html', 'presentation', 'table', 'code',
    }.contains(rawDocType)
        ? rawDocType
        : 'document';
    final rawDocLength =
        (p.getString('documentLength') ?? 'normal').trim();
    documentLength = const <String>{'brief', 'normal', 'detailed'}
            .contains(rawDocLength)
        ? rawDocLength
        : 'normal';
    advancedMode = p.getBool('advancedMode') ?? true;
    mcpEnabled = p.getBool('mcpEnabled') ?? true;
    onboardingDone = p.getBool('onboardingDone') ?? false;
  }

  /// Очередь сериализации _persist: быстрые смены настроек не должны
  /// перезаписывать Keystore/plain в обратном порядке.
  Future<void> _persistQueue = Future<void>.value();

  Future<void> _persist() {
    final run = _persistQueue.then((_) => _persistNow());
    _persistQueue = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// L49-A/L50: секрет настроек — только Keystore. Legacy plain-ключ
  /// удаляется всегда: файл настроек входит в Android Backup, и
  /// plain-секрет не должен уехать в облачную копию. При недоступном
  /// Keystore секрет живёт в памяти процесса до следующего запуска,
  /// дальше подключение делается заново.
  Future<void> _persistSecret(
    SharedPreferences p,
    String legacyKey,
    String secretName,
    String value,
  ) async {
    if (value.trim().isEmpty) {
      await secureSecrets.delete(secretName);
      await p.remove(legacyKey);
      return;
    }
    await secureSecrets.writeVerified(secretName, value);
    await p.remove(legacyKey);
  }

  Future<void> _persistNow() async {
    final p = _prefs;
    if (p == null) return;
    await _persistSecret(p, 'apiKey', SecretNames.settingsApiKey, apiKey);
    await p.setString('baseUrl', baseUrl);
    await p.setString('model', model);
    await p.setString('systemPrompt', systemPrompt);
    await p.setString('paletteId', paletteId);
    await p.setString('bodyFont', bodyFont);
    await p.setString('codeFont', codeFont);
    await p.setDouble('lineHeight', lineHeight);
    await p.setDouble('fontSize', fontSizeN.value);
    await p.setBool('autoTts', autoTts);
    await p.setBool('showCost', showCost);
    await p.setString('currency', currency);
    await p.setBool('webSearchEnabled', webSearchEnabled);
    await p.setString('webSearchMode', webSearchMode);
    await p.setString('searchMode', searchMode);
    await _persistSecret(
      p,
      'customSearchApiKey',
      SecretNames.customSearchApiKey,
      customSearchApiKey,
    );
    await p.setString('searchToolModel', searchToolModel);
    await p.setBool('webSearchSupported', webSearchSupported);
    await p.setBool('isProviderSearchSupported', providerSearchSupported);
    await p.setString('reasoningLevel', reasoningLevel);
    await p.setString('reasoningByModel', jsonEncode(reasoningByModel));
    await p.setString(
        'learnedReasoningLevels', jsonEncode(learnedReasoningLevels));
    await p.setString('providerSort', providerSort);
    await p.setString('documentContentType', documentContentType);
    await p.setString('documentLength', documentLength);
    await p.setBool('advancedMode', advancedMode);
    await p.setBool('mcpEnabled', mcpEnabled);
    await p.setBool('onboardingDone', onboardingDone);
  }

  Future<void> saveNow() => _persist();

  /// L67-first-launch: отметить первый запуск пройденным/пропущенным.
  /// Пишется только флаг онбординга в общем _persist; остальные
  /// значения сохраняются как есть, без сброса.
  Future<void> markOnboardingDone() async {
    if (onboardingDone) return;
    onboardingDone = true;
    await _persist();
    notifyListeners();
  }

  void setConnection({String? key, String? url, String? mdl, String? sys}) {
    final keyChanged = key != null && key.trim() != apiKey.trim();
    final urlChanged = url != null && url.trim() != baseUrl.trim();
    if (key != null) apiKey = key;
    if (url != null) baseUrl = url;
    if (mdl != null) model = mdl;
    if (sys != null) systemPrompt = sys;
    // PresetStore — единственный владелец модели: если активного пресета нет
    // или активен системный дефолтный пресет, модель синхронизируется в него.
    if (mdl != null &&
        (presets.active == null ||
            presets.active?.id == PresetStore.defaultPresetId)) {
      presets.updateActivePresetModel(mdl);
    }
    _persist();
    notifyListeners();
    // Каталог моделей по подключению: сразу после ввода или смены ключа
    // (либо адреса) синхронизируем возможности и цены (force: true).
    // Смена одной только модели синхронизацию не запускает.
    if (keyChanged || urlChanged) {
      try {
        unawaited(providerCatalog.sync(
          CatalogConnection(
            id: 'global',
            baseUrl: baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
            apiKey: apiKey.trim(),
          ),
          force: true,
        ));
      } catch (_) {}
    }
  }

  void setPalette(String id) {
    paletteId = id;
    _persist();
    notifyListeners();
  }

  void setBodyFont(String f) {
    bodyFont = f;
    _persist();
    notifyListeners();
  }

  void setCodeFont(String f) {
    codeFont = f;
    _persist();
    notifyListeners();
  }

  void setLineHeight(double v) {
    lineHeight = v;
    notifyListeners();
  }

  void setFontSize(double v) {
    // U1-fix: кламп .clamp(12.0, 30.0) гарантируется самим сеттером, а не
    // только в _move чата: диапазон жёстко совпадает с жестом щипка для
    // ЛЮБОГО вызывающего. Неизменное значение не уведомляет слушателей:
    // ValueNotifier и так молчит при равном значении — ранний выход
    // фиксирует «без лишних перестроек» явно.
    final double clamped = v.clamp(12.0, 30.0).toDouble();
    if (fontSizeN.value == clamped) return;
    fontSizeN.value = clamped;
  }

  void setAutoTts(bool v) {
    autoTts = v;
    _persist();
    notifyListeners();
  }

  /// L60: выбор чипов «Создания документа» запоминается для
  /// следующего раза; незнакомые значения не сохраняются.
  void setDocumentContentType(String v) {
    final id = v.trim().toLowerCase();
    if (!const <String>{
      'document', 'html', 'presentation', 'table', 'code',
    }.contains(id)) {
      return;
    }
    if (documentContentType == id) return;
    documentContentType = id;
    _persist();
    notifyListeners();
  }

  void setDocumentLength(String v) {
    final id = v.trim().toLowerCase();
    if (!const <String>{'brief', 'normal', 'detailed'}.contains(id)) {
      return;
    }
    if (documentLength == id) return;
    documentLength = id;
    _persist();
    notifyListeners();
  }

  void setShowCost(bool v) {
    showCost = v;
    _persist();
    notifyListeners();
  }

  void setCurrency(String v) {
    currency = v;
    _persist();
    notifyListeners();
  }

  void setWebSearch(bool v) {
    webSearchEnabled = v;
    _persist();
    notifyListeners();
  }

  void setWebSearchMode(String v) {
    webSearchMode = v;
    _persist();
    notifyListeners();
  }

  void setSearchMode(String v) {
    if (!SearchModes.isKnownId(v)) return;
    searchMode = v;
    _persist();
    notifyListeners();
  }

  void setCustomSearchApiKey(String v) {
    customSearchApiKey = v;
    _persist();
  }

  void setSearchToolModel(String v) {
    searchToolModel = v;
    _persist();
  }

  void setWebSearchSupported(bool v) {
    webSearchSupported = v;
    _persist();
    notifyListeners();
  }

  void setProviderSearchSupported(bool v) {
    providerSearchSupported = v;
    _persist();
    notifyListeners();
  }

  /// Сортировка провайдеров Polza: только документированные значения
  /// ('price' | 'latency' | 'throughput'), по умолчанию 'price'.
  void setProviderSort(String v) {
    final s = v.trim().toLowerCase();
    if (s != 'price' && s != 'latency' && s != 'throughput') return;
    if (providerSort == s) return;
    providerSort = s;
    _persist();
    notifyListeners();
  }

  /// Явный выбор пользователя: сохраняется по текущей модели, чтобы при
  /// возврате к ней применился снова. Значение не валидируется по
  /// захардкоженному списку — список усилий даёт каталог.
  void setReasoningLevel(String v) {
    final trimmed = v.trim();
    if (trimmed.isEmpty) return;
    final identity = activeModelIdentity();
    if (identity.modelId.isNotEmpty) {
      reasoningByModel[identity.key] = trimmed;
    }
    reasoningLevel = trimmed;
    _persist();
    notifyListeners();
  }

  /// Вычисленный контроллером уровень для текущей модели — уходит в
  /// следующий POST. Per-model выбор не трогает: это «эффективное»
  /// значение, а не явный выбор пользователя.
  ///
  /// H3-reasoning-catalog: пустая строка — легальное значение. При
  /// переключении на модель без reasoning активный уровень сбрасывается
  /// в '' и ключ "reasoning" в тело POST не добавляется.
  void applyReasoningLevel(String v) {
    final trimmed = v.trim();
    if (reasoningLevel == trimmed) return;
    reasoningLevel = trimmed;
    _persist();
    notifyListeners();
  }

  /// L49-B8: идентичность для выученных уровней: явная от
  /// вызывающего (контроллер знает подключение каталога) либо
  /// выведенная из адреса маршрута.
  ModelIdentity _learnedIdentity(
    String baseUrl,
    String model, {
    ModelIdentity? identity,
  }) {
    if (identity != null && identity.modelId.trim().isNotEmpty) {
      return identity.withModel(model);
    }
    return modelIdentityForRoute(baseUrl: baseUrl, modelId: model);
  }

  /// Запомненные уровни провайдера для модели в этом подключении
  /// (пусто — не учились). Старая запись по хосту+модели читается
  /// только как запасная для того же провайдера: она уже была
  /// провайдер-скоупом, чужим провайдерам не отдаётся.
  List<String> learnedLevelsFor(
    String baseUrl,
    String model, {
    ModelIdentity? identity,
  }) {
    final id = _learnedIdentity(baseUrl, model, identity: identity);
    final scoped = learnedReasoningLevels[id.key];
    if (scoped != null) return scoped;
    if (providerIdForBaseUrl(baseUrl) == id.providerId) {
      return learnedReasoningLevels[learnedReasoningKey(baseUrl, model)] ??
          const <String>[];
    }
    return const <String>[];
  }

  /// Запоминает список уровней из ошибки провайдера навсегда —
  /// по тройке connectionId+providerId+modelId.
  void rememberReasoningLevels(
    String baseUrl,
    String model,
    List<String> levels, {
    ModelIdentity? identity,
  }) {
    if (levels.isEmpty) return;
    final key = _learnedIdentity(baseUrl, model, identity: identity).key;
    final prev = learnedReasoningLevels[key];
    if (prev != null && prev.join(',') == levels.join(',')) return;
    learnedReasoningLevels[key] = List<String>.of(levels);
    _persist();
    notifyListeners();
  }

  /// Сохранённый пользователем уровень для модели в конкретном
  /// подключении, либо null. Без явной идентичности — активная.
  /// Heal L49: старая запись по одной строке модели (до L49)
  /// при первом чтении мигрирует в ключ этой тройки и удаляется
  /// (claim-on-first-use): выбор пользователя не теряется при
  /// обновлении, а второму провайдеру та же запись не достаётся.
  String? reasoningForModel(String modelId, {ModelIdentity? identity}) {
    final id = (identity ?? activeModelIdentity()).withModel(modelId);
    if (id.modelId.isEmpty) return null;
    final scoped = reasoningByModel[id.key];
    if (scoped != null) return scoped;
    final legacy = reasoningByModel[id.modelId];
    if (legacy == null) return null;
    reasoningByModel[id.key] = legacy;
    reasoningByModel.remove(id.modelId);
    _persist();
    return legacy;
  }

  void setAdvancedMode(bool v) {
    advancedMode = v;
    _persist();
    notifyListeners();
  }

  void setMcpEnabled(bool v) {
    mcpEnabled = v;
    _persist();
    notifyListeners();
  }
}

/// Режим хранения истории чатов.
enum HistoryMode {
  /// load() ещё не вызывался: save() — no-op (прежнее поведение
  /// «записать что есть» могло затереть историю до загрузки).
  notLoaded,

  /// SQLite: квитанция миграции есть, записи идут в базу диффом.
  sqlite,

  /// Исходный JSON в SharedPreferences: миграция ещё не удалась
  /// (нет места, база недоступна и т.п.), исходник цел, приложение
  /// работает как раньше и повторит миграцию при следующем старте.
  legacyJson,

  /// Повреждённый исходный JSON: режим восстановления P0, запись
  /// заблокирована до решения пользователя, миграция не стартует
  /// поверх битого исходника.
  corrupt,

  /// Миграция уже была (маркер в настройках), но база недоступна:
  /// откатываться к устаревшему JSON нельзя, запись заблокирована
  /// и ошибка показана честно.
  sqliteUnavailable,
}

class ChatStore extends ChangeNotifier {
  ChatStore({HistoryDb? historyDb})
      : _historyDb = historyDb ?? HistoryDb.shared;

  HistoryDb _historyDb;

  /// Финансовый журнал в той же базе, что история.
  FinanceLedger get financeLedger =>
      FinanceLedger(historyDb: _historyDb);

  /// Подгрузить итоги журнала в чаты (исторический снимок + сумма
  /// операций). Ошибка журнала историю не ломает: итоги остаются
  /// прежними, экран расходов покажет ошибку сам.
  Future<void> refreshFinanceTotals() async {
    if (!usingSqlite) return;
    try {
      final totals = await financeLedger.chatTotals();
      for (final chat in chats) {
        chat.financeBaselineNano = totals.baselineByChat[chat.id] ?? 0;
        chat.financeLedgerNano = totals.ledgerByChat[chat.id] ?? 0;
        chat.financeHasUnknown = totals.chatsWithUnknown.contains(chat.id);
      }
      notifyListeners();
    } catch (_) {}
  }

  final List<Chat> chats = [];
  Chat? current;

  HistoryMode _mode = HistoryMode.notLoaded;
  HistoryMode get historyMode => _mode;
  bool get usingSqlite => _mode == HistoryMode.sqlite;

  /// Честная ошибка миграции/сохранения для баннера (null — нет).
  /// В legacy-режиме история продолжает жить в исходном JSON.
  String? historyError;

  /// P0: история повреждена, ждём решения пользователя. Пока true,
  /// [save] ничего не пишет: исходные данные в SharedPreferences и
  /// их резервная копия (ChatHistoryGuard.backupKey) не затираются
  /// пустым/частичным списком, а новые чаты живут только в памяти.
  bool get historyRecoveryNeeded => ChatHistoryGuard.recoveryNeeded;

  /// Читаемые чаты из повреждённой истории (частичный JSON).
  List<Chat> get salvagedChats => ChatHistoryGuard.salvaged;

  /// Тестовый крючок: переключить store на временную базу и
  /// сбросить состояние загрузки (глобальный store в тестах
  /// восстановления генераций).
  @visibleForTesting
  void debugResetWithHistoryDb(HistoryDb db) {
    _historyDb = db;
    _mode = HistoryMode.notLoaded;
    chats.clear();
    current = null;
    historyError = null;
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _pendingCompleter = null;
    _lastFlushAt = null;
    _rememberPersistedShape();
  }

  void dismissHistoryError() {
    if (historyError == null) return;
    historyError = null;
    notifyListeners();
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final migratedMarker =
        p.getString(HistoryDb.migratedPrefsKey) == '1';

    // 1) Квитанция в базе — источник правды: если миграция уже
    // завершена, исходный JSON устарел и не читается вовсе
    // (даже если он потом повредился).
    MigrationReceipt? receipt;
    Object? dbError;
    try {
      receipt = await _historyDb.receipt();
    } catch (e) {
      dbError = e;
    }
    if (receipt != null) {
      try {
        await _loadFromSqlite(p);
        _mode = HistoryMode.sqlite;
        unawaited(refreshFinanceTotals());
        historyError = null;
        ChatHistoryGuard.markOk();
        notifyListeners();
        return;
      } catch (e) {
        _mode = HistoryMode.sqliteUnavailable;
        historyError =
            'История в базе данных не открылась: $e. '
            'Запись истории заблокирована, чтобы не затереть данные.';
        notifyListeners();
        return;
      }
    }
    if (migratedMarker) {
      // Миграция была, а базы/квитанции нет или она не читается:
      // JSON уже устарел, молча возвращаться к нему нельзя.
      _mode = HistoryMode.sqliteUnavailable;
      historyError =
          'База истории недоступна${dbError == null ? '' : ': $dbError'}. '
          'Запись истории заблокирована, чтобы не затереть данные.';
      notifyListeners();
      return;
    }

    // 2) Миграции ещё не было: читаем исходный JSON как раньше,
    // с guard P0. Битый исходник — режим восстановления,
    // миграция поверх него не стартует.
    String? raw;
    try {
      raw = p.getString(ChatHistoryGuard.key);
    } catch (_) {
      await ChatHistoryGuard.markCorrupt(
        p,
        '${p.get(ChatHistoryGuard.key)}',
        const <Chat>[],
      );
      _mode = HistoryMode.corrupt;
      notifyListeners();
      return;
    }
    final List<dynamic> rawChats;
    if (raw == null) {
      ChatHistoryGuard.markOk();
      rawChats = const <dynamic>[];
    } else {
      final result = ChatHistoryGuard.parse(raw);
      if (!result.ok) {
        await ChatHistoryGuard.markCorrupt(p, raw, result.salvaged);
        _mode = HistoryMode.corrupt;
        notifyListeners();
        return;
      }
      ChatHistoryGuard.markOk();
      rawChats = jsonDecode(raw) as List<dynamic>;
    }

    // 3) Миграция одной транзакцией (см. HistoryDb.migrate).
    // На время переноса записи истории нет: load() идёт до
    // первого экрана, save() в режиме notLoaded — no-op.
    try {
      await _historyDb.migrate(
        rawChats: rawChats,
        sourceRaw: raw ?? '[]',
        sourceKind:
            raw == null ? 'fresh' : 'shared_preferences_json',
        currentChatId: p.getString('currentChat'),
      );
      await p.setString(HistoryDb.migratedPrefsKey, '1');
      await _loadFromSqlite(p);
      _mode = HistoryMode.sqlite;
      unawaited(refreshFinanceTotals());
      historyError = null;
    } catch (e) {
      // Откат: исходный JSON цел и остаётся рабочим хранилищем,
      // миграция повторится при следующем запуске.
      _mode = HistoryMode.legacyJson;
      historyError =
          'Не удалось перенести историю в базу данных: $e. '
          'История продолжает храниться как раньше, '
          'перенос повторится при следующем запуске.';
      chats
        ..clear()
        ..addAll(<Chat>[
          for (final rawChat in rawChats)
            Chat.fromJson(Map<String, dynamic>.from(rawChat as Map)),
        ]);
      chats.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final cur = p.getString('currentChat');
      current = chats.where((c) => c.id == cur).firstOrNull;
    }
    _rememberPersistedShape();
    notifyListeners();
  }

  /// Метаданные всех чатов + сообщения только открытого:
  /// вся история при старте в память не загружается.
  Future<void> _loadFromSqlite(SharedPreferences p) async {
    final metas = await _historyDb.loadChatMetas();
    chats
      ..clear()
      ..addAll(metas);
    final curId =
        await _historyDb.currentChatId() ?? p.getString('currentChat');
    current = chats.where((c) => c.id == curId).firstOrNull;
    final open = current;
    if (open != null) {
      await _loadMessagesInto(open);
    }
    _rememberPersistedShape();
  }

  Future<void> _loadMessagesInto(Chat chat) async {
    if (chat.messagesLoaded) return;
    final messages = await _historyDb.loadMessages(chat.id);
    chat.messages
      ..clear()
      ..addAll(messages);
    chat.messagesLoaded = true;
    chat.storedMessageCount = messages.length;
  }

  /// Догрузить сообщения чата (открытие чата, генерация в нём:
  /// контекст модели строится по полному чату, экранная
  /// подгрузка контекст не урезает).
  Future<void> ensureChatLoaded(Chat chat) async {
    if (!usingSqlite || chat.messagesLoaded) return;
    await _loadMessagesInto(chat);
    notifyListeners();
  }

  /// Догрузить сообщения всех чатов (галерея, операции по всей
  /// истории).
  Future<void> ensureAllChatsLoaded() async {
    if (!usingSqlite) return;
    var changed = false;
    for (final chat in chats) {
      if (!chat.messagesLoaded) {
        await _loadMessagesInto(chat);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// Догрузить только чаты, где в payload встречается маркер
  /// (jobId зависшей задачи, '"streaming"'): восстановление при
  /// старте не тянет всю историю в память.
  Future<void> ensureChatsWithMarkers(List<String> markers) async {
    if (!usingSqlite) return;
    final ids = await _historyDb.chatIdsWithPayloadMarkers(markers);
    var changed = false;
    for (final chat in chats) {
      if (ids.contains(chat.id) && !chat.messagesLoaded) {
        await _loadMessagesInto(chat);
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  // --- Сохранение с коалесценцией ---
  //
  // Частые сохранения при стриминге сливаются в одно за ~500 мс;
  // структурные изменения (новый/удалённый чат, новое сообщение,
  // смена текущего) и явный flushSave() пишутся сразу, поэтому
  // завершённый ответ не ждёт окно коалесценции дольше остатка
  // уже идущего окна. В SQLite пишется только дифф по суммам:
  // одно изменённое сообщение, а не вся история.
  static const Duration _coalesceWindow = Duration(milliseconds: 500);
  DateTime? _lastFlushAt;
  Timer? _pendingTimer;
  Completer<void>? _pendingCompleter;
  Future<void> _saveChain = Future<void>.value();

  Set<String> _persistedChatIds = <String>{};
  Map<String, int> _persistedCounts = <String, int>{};
  String? _persistedCurrentId;

  void _rememberPersistedShape() {
    _persistedChatIds = <String>{for (final c in chats) c.id};
    _persistedCounts = <String, int>{
      for (final c in chats) c.id: c.messageCount,
    };
    _persistedCurrentId = current?.id;
  }

  bool get _shapeChanged {
    if (current?.id != _persistedCurrentId) return true;
    if (chats.length != _persistedChatIds.length) return true;
    for (final c in chats) {
      if (!_persistedChatIds.contains(c.id)) return true;
      if (_persistedCounts[c.id] != c.messageCount) return true;
    }
    return false;
  }

  Future<void> save() {
    switch (_mode) {
      case HistoryMode.notLoaded:
      case HistoryMode.corrupt:
      case HistoryMode.sqliteUnavailable:
        // До решения пользователя / до загрузки / при недоступной
        // базе исходные данные не перезаписываются.
        return Future<void>.value();
      case HistoryMode.legacyJson:
        return _enqueueFlush(_flushLegacyJson);
      case HistoryMode.sqlite:
        if (_shapeChanged) return flushSave();
        final last = _lastFlushAt;
        final now = DateTime.now();
        if (last == null || now.difference(last) >= _coalesceWindow) {
          return flushSave();
        }
        final pending = _pendingCompleter;
        if (pending != null) return pending.future;
        final completer = Completer<void>();
        _pendingCompleter = completer;
        _pendingTimer = Timer(_coalesceWindow - now.difference(last),
            () {
          _pendingTimer = null;
          _pendingCompleter = null;
          unawaited(flushSave().then((_) {
            if (!completer.isCompleted) completer.complete();
          }));
        });
        return completer.future;
    }
  }

  /// Немедленное сохранение (завершённый ответ, сворачивание
  /// приложения, удаление).
  Future<void> flushSave() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
    final pending = _pendingCompleter;
    _pendingCompleter = null;
    final future = switch (_mode) {
      HistoryMode.sqlite => _enqueueFlush(_flushSqlite),
      HistoryMode.legacyJson => _enqueueFlush(_flushLegacyJson),
      _ => Future<void>.value(),
    };
    if (pending != null) {
      unawaited(future.then((_) {
        if (!pending.isCompleted) pending.complete();
      }));
    }
    return future;
  }

  Future<void> _enqueueFlush(Future<void> Function() flush) {
    final run = _saveChain.then((_) async {
      _lastFlushAt = DateTime.now();
      try {
        await flush();
        if (historyError != null && usingSqlite) {
          historyError = null;
          notifyListeners();
        }
      } catch (e) {
        // Ошибка записи не роняет генерацию, но и не молчит.
        historyError = 'Не удалось сохранить историю: $e';
        notifyListeners();
      }
    });
    _saveChain = run;
    return run;
  }

  Future<void> _flushSqlite() async {
    await _historyDb.syncChats(chats, currentChatId: current?.id);
    _rememberPersistedShape();
    // Указатель текущего чата в настройках — только как запасной
    // для отката к JSON до первых записей в SQLite; сам JSON
    // истории в этом срезе не удаляется и не переписывается.
    final p = await SharedPreferences.getInstance();
    await p.setString('currentChat', current?.id ?? '');
  }

  Future<void> _flushLegacyJson() async {
    if (ChatHistoryGuard.writeBlocked) return;
    final p = await SharedPreferences.getInstance();
    await p.setString(ChatHistoryGuard.key,
        jsonEncode(chats.map((c) => c.toJson()).toList()));
    await p.setString('currentChat', current?.id ?? '');
    _rememberPersistedShape();
  }

  /// Решение пользователя: вернуть читаемые чаты из повреждённой
  /// истории (новые чаты, созданные в режиме восстановления,
  /// сохраняются), снять блокировку и записать историю.
  /// Резервная копия исходной строки остаётся на месте.
  /// После решения история мигрирует в SQLite из восстановленного
  /// списка; если база недоступна — прежний JSON-путь.
  Future<void> restoreSalvagedHistory() async {
    if (!historyRecoveryNeeded) return;
    final knownIds = <String>{for (final c in chats) c.id};
    for (final c in ChatHistoryGuard.salvaged) {
      if (knownIds.add(c.id)) chats.add(c);
    }
    chats.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    ChatHistoryGuard.markOk();
    notifyListeners();
    await _migrateAfterRecovery('salvaged');
  }

  /// Решение пользователя: начать с текущей (новой) истории,
  /// повреждённую не восстанавливать. Резервная копия исходной
  /// строки остаётся на месте — данные не уничтожаются молча.
  Future<void> discardCorruptHistory() async {
    if (!historyRecoveryNeeded) return;
    ChatHistoryGuard.markOk();
    notifyListeners();
    await _migrateAfterRecovery('discarded');
  }

  Future<void> _migrateAfterRecovery(String sourceKind) async {
    final p = await SharedPreferences.getInstance();
    final rawChats = <dynamic>[
      for (final c in chats) c.toJson(),
    ];
    try {
      await _historyDb.migrate(
        rawChats: rawChats,
        sourceRaw: jsonEncode(rawChats),
        sourceKind: sourceKind,
        currentChatId: current?.id,
      );
      await p.setString(HistoryDb.migratedPrefsKey, '1');
      _mode = HistoryMode.sqlite;
      unawaited(refreshFinanceTotals());
      historyError = null;
      _rememberPersistedShape();
    } catch (e) {
      _mode = HistoryMode.legacyJson;
      historyError =
          'Не удалось перенести историю в базу данных: $e. '
          'История продолжает храниться как раньше.';
      await flushSave();
    }
    notifyListeners();
  }

  Chat createChat() {
    final c = Chat(id: newId());
    chats.insert(0, c);
    current = c;
    notifyListeners();
    return c;
  }

  void open(Chat c) {
    current = c;
    notifyListeners();
    // Сообщения догружаются до того, как чат понадобится
    // генерации; _send дополнительно ждёт ensureChatLoaded.
    unawaited(ensureChatLoaded(c));
    unawaited(save());
  }

  void startNew() {
    current = null;
    notifyListeners();
    unawaited(save());
  }

  void touch(Chat c) {
    c.updatedAt = DateTime.now();
    chats.remove(c);
    chats.insert(0, c);
    notifyListeners();
  }

  Future<void> delete(Chat c) async {
    chats.remove(c);
    if (current == c) current = null;
    notifyListeners();
    await flushSave();
  }
}
