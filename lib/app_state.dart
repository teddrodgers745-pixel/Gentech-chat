// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/auth/polza_auth_service.dart';
import 'core/models/learned_reasoning.dart';
import 'core/auth/routerai_auth_service.dart';
import 'core/catalog/provider_catalog_service.dart';
import 'core/search/search_strategy.dart';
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
  final u = url.trim().toLowerCase();
  if (u.contains('routerai.ru')) return 'RouterAI';
  if (u.contains('polza.ai')) return 'Polza AI';
  if (u.isEmpty) return '';
  return 'custom';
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
      routerKey.isNotEmpty && settingsUrl.toLowerCase().contains('routerai.ru');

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
    final raw = await storage.getString('presets');
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List;
        _items
          ..clear()
          ..addAll(list
              .map((e) => Preset.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList());
      } catch (_) {}
    }
    _activeId = await storage.getString('activePresetId') ?? '';
    if (active == null) _activeId = '';
  }

  Future<void> _persist() async {
    await storage.setString(
      'presets',
      jsonEncode(_items.map((p) => p.toJson()).toList()),
    );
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

  /// Выбор пользователя ПО КАЖДОЙ модели (id модели -> уровень).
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

  /// Режим для профи (Advanced): полные настройки вместо быстрой настройки.
  bool advancedMode = true;

  /// Главный тумблер экрана «Коннекторы»: использовать ли MCP-серверы.
  /// По умолчанию включён — прежнее поведение не меняется.
  bool mcpEnabled = true;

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

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    _prefs = p;
    apiKey = p.getString('apiKey') ?? apiKey;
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
    customSearchApiKey = p.getString('customSearchApiKey') ?? '';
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
    advancedMode = p.getBool('advancedMode') ?? true;
    mcpEnabled = p.getBool('mcpEnabled') ?? true;
  }

  Future<void> _persist() async {
    final p = _prefs;
    if (p == null) return;
    await p.setString('apiKey', apiKey);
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
    await p.setString('customSearchApiKey', customSearchApiKey);
    await p.setString('searchToolModel', searchToolModel);
    await p.setBool('webSearchSupported', webSearchSupported);
    await p.setBool('isProviderSearchSupported', providerSearchSupported);
    await p.setString('reasoningLevel', reasoningLevel);
    await p.setString('reasoningByModel', jsonEncode(reasoningByModel));
    await p.setString(
        'learnedReasoningLevels', jsonEncode(learnedReasoningLevels));
    await p.setString('providerSort', providerSort);
    await p.setBool('advancedMode', advancedMode);
    await p.setBool('mcpEnabled', mcpEnabled);
  }

  Future<void> saveNow() => _persist();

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
    final model = currentModelId;
    if (model.isNotEmpty) {
      reasoningByModel[model] = trimmed;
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

  /// Сохранённый пользователем уровень для конкретной модели, либо null.
  /// Запомненные уровни провайдера для модели (пусто — не учились).
  List<String> learnedLevelsFor(String baseUrl, String model) =>
      learnedReasoningLevels[learnedReasoningKey(baseUrl, model)] ??
      const <String>[];

  /// Запоминает список уровней из ошибки провайдера навсегда.
  void rememberReasoningLevels(
      String baseUrl, String model, List<String> levels) {
    if (levels.isEmpty) return;
    final key = learnedReasoningKey(baseUrl, model);
    final prev = learnedReasoningLevels[key];
    if (prev != null && prev.join(',') == levels.join(',')) return;
    learnedReasoningLevels[key] = List<String>.of(levels);
    _persist();
    notifyListeners();
  }

  String? reasoningForModel(String modelId) {
    final key = modelId.trim();
    if (key.isEmpty) return null;
    return reasoningByModel[key];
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

class ChatStore extends ChangeNotifier {
  final List<Chat> chats = [];
  Chat? current;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('chats');
    if (raw != null) {
      try {
        final list = jsonDecode(raw) as List;
        chats
          ..clear()
          ..addAll(list
              .map((e) => Chat.fromJson(Map<String, dynamic>.from(e as Map))));
        chats.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      } catch (_) {}
    }
    final cur = p.getString('currentChat');
    current = chats.where((c) => c.id == cur).firstOrNull;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'chats', jsonEncode(chats.map((c) => c.toJson()).toList()));
    await p.setString('currentChat', current?.id ?? '');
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
    save();
  }

  void startNew() {
    current = null;
    notifyListeners();
    save();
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
    await save();
  }
}
