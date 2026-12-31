// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/auth/polza_auth_service.dart';
import '../core/auth/routerai_auth_service.dart';
import '../core/catalog/model_catalog_browse.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../core/models/model_identity.dart';
import '../theme.dart';

/// Панель моделей внутри карточки подключения.
class ConnectionModelsPanel extends StatefulWidget {
  /// Идентификатор подключения для providerCatalog.sync
  /// ('polza' / 'routerai').
  final String connectionId;

  /// Base URL подключения без ключа в строке.
  final String baseUrl;

  /// Ключ/токен активной OAuth-сессии.
  final String apiKey;

  const ConnectionModelsPanel({
    super.key,
    required this.connectionId,
    required this.baseUrl,
    required this.apiKey,
  });

  @override
  State<ConnectionModelsPanel> createState() =>
      _ConnectionModelsPanelState();
}

class _ConnectionModelsPanelState extends State<ConnectionModelsPanel> {
  static const Duration _autoRefreshInterval = Duration(hours: 2);

  bool _loading = false;
  String? _error;
  String? _selectionError;
  /// L68: id -> человеческое имя из каталога (humanModelName).
  /// Сырой id вида mistralai/mistral-5-flash в карточке больше
  /// не показывается главным текстом.
  Map<String, String> _models = const <String, String>{};

  /// L70: id -> цена из каталога по её единице (priceLabel);
  /// нет данных — честное «цена: нет данных» в шторке.
  Map<String, String?> _prices = const <String, String?>{};
  Timer? _autoRefreshTimer;

  /// Ответ запроса с предыдущими параметрами подключения не должен
  /// заменять список, загруженный для нового подключения.
  int _requestVersion = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadModels());
    });
    _autoRefreshTimer = Timer.periodic(
      _autoRefreshInterval,
      (_) => unawaited(_loadModels()),
    );
  }

  @override
  void didUpdateWidget(covariant ConnectionModelsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.connectionId == widget.connectionId &&
        oldWidget.baseUrl == widget.baseUrl &&
        oldWidget.apiKey == widget.apiKey) {
      return;
    }

    _requestVersion++;
    _loading = false;
    _error = null;
    _selectionError = null;
    _models = const <String, String>{};
    _prices = const <String, String?>{};

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loadModels());
    });
  }

  @override
  void dispose() {
    _requestVersion++;
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
    super.dispose();
  }

  static String _normalizeBase(String value) =>
      value.trim().replaceAll(RegExp(r'/+$'), '');

  static String _normalizeKey(String value) => value
      .trim()
      .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');

  /// Base URL подключения без хвостовых слэшей.
  String get _base => _normalizeBase(widget.baseUrl);

  /// Ключ подключения без префикса 'Bearer '.
  String get _key => _normalizeKey(widget.apiKey);

  /// Панель может менять модель только для фактической пары адрес/ключ.
  /// Имя подключения само по себе не доказывает совпадение реквизитов.
  bool _matchesEffectiveConnection(EffectiveConfig config) {
    final base = _base;
    final key = _key;
    return base.isNotEmpty &&
        key.isNotEmpty &&
        _normalizeBase(config.baseUrl) == base &&
        _normalizeKey(config.apiKey) == key;
  }

  /// A6-oauth-live-refresh: при ручном обновлении моделей параллельно
  /// запускается обновление данных аккаунта соответствующего провайдера
  /// (баланс /v2/balance и ключ /v1/key для Polza; подтверждение сессии
  /// для RouterAI). Запросы независимы: ошибка одного не роняет другой.
  void _refreshAccountSide() {
    final cid = widget.connectionId.trim();
    if (cid == 'polza' && polzaAuth.isAuthenticated) {
      unawaited(polzaAuth.refreshAccountStatus());
    } else if (cid == 'routerai' && routerAiAuth.isAuthenticated) {
      unawaited(routerAiAuth.refreshAccountStatus());
    }
  }

  Future<void> _loadModels({bool withAccountRefresh = false}) async {
    if (_loading) return;
    final base = _base;
    final key = _key;
    final connectionId = widget.connectionId;
    if (base.isEmpty || key.isEmpty) return;

    if (withAccountRefresh) _refreshAccountSide();

    final version = ++_requestVersion;
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final result = await providerCatalog.sync(
        CatalogConnection(id: connectionId, baseUrl: base, apiKey: key),
        force: true,
      );
      if (!mounted || version != _requestVersion) return;

      final byId = <String, String>{
        for (final entry in result.entries)
          if (entry.id.trim().isNotEmpty)
            entry.id.trim(): humanModelName(entry),
      };
      final prices = <String, String?>{
        for (final entry in result.entries)
          if (entry.id.trim().isNotEmpty)
            entry.id.trim(): priceLabel(entry),
      };

      setState(() {
        _loading = false;
        if (byId.isNotEmpty) {
          _models = byId;
          _prices = prices;
        }
        _error = result.error;
        if (byId.isEmpty && _error == null) {
          _error = 'Сервер не вернул ни одной модели.';
        }
      });
    } catch (e) {
      if (!mounted || version != _requestVersion) return;
      // L10-model-panel-cleanup-fix: при HTTP-ошибке (например 403)
      // ProviderCatalogService бросает исключение, текст которого несёт
      // статус ('Ошибка 403...'). Прежний `catch (_)` затирал его общей
      // фразой «проверьте сеть» — пользователь не видел причину сбоя
      // (упавший L10-PANEL-T-REFRESH). Показываем осмысленную часть
      // сообщения диагностики, отбросив технический префикс
      // ('Exception: ', 'FormatException: ' и т.п.).
      final detail =
          e.toString().replaceFirst(RegExp(r'^[A-Za-z][A-Za-z ]*:\s*'), '');
      setState(() {
        _loading = false;
        _error = detail.trim().isEmpty
            ? 'Не удалось загрузить модели: проверьте сеть.'
            : 'Не удалось загрузить модели: $detail';
      });
    }
  }

  /// R-AUTH-1-switch: если карточка принадлежит авторизованному
  /// OAuth-подключению, которое сейчас НЕ активно, — активируем его
  /// (applyToSettings() записывает адрес и ключ в настройки; при двух
  /// сессиях effectiveConfig() выбирает провайдера по settings.baseUrl).
  /// Возвращает true, если после активации effectiveConfig() совпал
  /// с этой карточкой.
  bool _activateOwningConnection() {
    final cid = widget.connectionId.trim();
    if (cid == 'polza' && polzaAuth.isAuthenticated) {
      polzaAuth.applyToSettings();
    } else if (cid == 'routerai' && routerAiAuth.isAuthenticated) {
      routerAiAuth.applyToSettings();
    } else {
      return false;
    }
    return _matchesEffectiveConnection(effectiveConfig());
  }

  Future<void> _pickModel(String v) async {
    if (!_matchesEffectiveConnection(effectiveConfig())) {
      // R-AUTH-1-switch: вместо ошибки «выберите профиль» — если модель
      // выбирается под авторизованным OAuth-подключением, оно активируется
      // автоматически, и выбранная модель сохраняется. Ошибка остаётся
      // только для ручных подключений с неполным/чужим профилем.
      if (_activateOwningConnection()) {
        if (mounted) setState(() => _selectionError = null);
      } else {
        setState(() {
          _selectionError =
              'Выберите в настройках профиль с этим адресом и ключом. '
              'Модель не изменена.';
        });
        return;
      }
    }

    setState(() => _selectionError = null);
    try {
      // L49-B8: модель этого подключения не записывается в чужой
      // активный пресет. Пресет того же адреса — его модель и
      // обновляем; пресет другого провайдера снимаем, модель
      // ляжет в системный дефолтный/настройки этого подключения.
      final active = presets.active;
      if (active != null &&
          active.id != PresetStore.defaultPresetId &&
          providerIdForBaseUrl(active.baseUrl,
                  explicit: active.providerId) !=
              providerIdForBaseUrl(_base)) {
        await presets.clearActive();
      }
      await presets.updateActivePresetModel(v);
      // L10-model-panel-cleanup-fix: выбор модели должен сохраняться
      // в ПОДКЛЮЧЕНИЕ (настройки), а не только в активный пресет.
      // effectiveConfig().model читает модель подключения, поэтому без
      // записи через settings.setConnection выбор не становился
      // «активным для запросов» и терялся при переоткрытии панели
      // (упавший L10-PANEL-T-SELECT). Тот же путь, что и в
      // GlobalConnectionSection: сохранение в настройки с синхронизацией
      // в пресет. Реквизиты (ключ/адрес) к этому моменту гарантированно
      // совпадают с effectiveConfig() — запись идемпотентна.
      settings.setConnection(key: _key, url: _base, mdl: v);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _selectionError = 'Не удалось сохранить выбранную модель.';
      });
      return;
    }
    if (mounted) setState(() {});
  }

  /// L68: выбор модели шторкой: человеческое имя главным,
  /// точный id мелкой подписью (дубли имён различимы, выбор
  /// сохраняется по id как раньше).
  Future<void> _pickModelSheet(
      BuildContext context, Palette p, String? current) async {
    final ids = _models.keys.toList()
      ..sort((a, b) => _models[a]!
          .toLowerCase()
          .compareTo(_models[b]!.toLowerCase()));
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                'Модель подключения',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: ids.length,
                itemBuilder: (_, i) {
                  final id = ids[i];
                  return ListTile(
                    dense: true,
                    title: Text(
                      _models[id]!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.text),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _prices[id] ?? 'цена: нет данных',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: p.muted,
                          ),
                        ),
                        Text(
                          id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: p.muted),
                        ),
                      ],
                    ),
                    trailing: id == current
                        ? Icon(Icons.check_rounded, color: p.accent)
                        : null,
                    onTap: () => Navigator.pop(ctx, id),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) await _pickModel(picked);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[settings, presets]),
      builder: (context, _) {
        final p = settings.palette;
        final config = effectiveConfig();
        final matchesConnection = _matchesEffectiveConnection(config);
        final current = config.model.trim();
        final dropdownValue =
            matchesConnection && _models.containsKey(current) ? current : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OutlinedButton.icon(
              onPressed:
                  _loading ? null : () => _loadModels(withAccountRefresh: true),
              style: OutlinedButton.styleFrom(
                side: BorderSide(
                  color: p.accent.withValues(alpha: 0.6),
                  width: 1,
                ),
              ),
              icon: _loading
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: p.accent,
                      ),
                    )
                  : const Icon(Icons.keyboard_double_arrow_down, size: 24),
              label: const Text('Загрузить модели и цены'),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _error!,
                  softWrap: true,
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
              ),
            if (_selectionError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _selectionError!,
                  softWrap: true,
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
              ),
            if (_models.isNotEmpty) ...[
              const SizedBox(height: 8),
              // L68 (Tedd): пустой выпадающий список убран.
              // Компактная строка: «Модель» + человеческое имя
              // текущей (или честное «не выбрана»), выбор —
              // шторкой со списком человеческих имён.
              Semantics(
                label: dropdownValue == null
                    ? 'Выберите модель'
                    : 'Модель: ${_models[dropdownValue]}',
                child: InkWell(
                  key: const ValueKey<String>('connection_model_pick'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _pickModelSheet(context, p, dropdownValue),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: p.bg.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.border),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.smart_toy_outlined,
                            size: 18, color: p.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Модель',
                                  style: TextStyle(
                                      fontSize: 11.5, color: p.muted)),
                              Text(
                                dropdownValue == null
                                    ? 'Не выбрана'
                                    : _models[dropdownValue]!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: p.text,
                                ),
                              ),
                              if (dropdownValue != null)
                                Text(
                                  _prices[dropdownValue] ??
                                      'цена: нет данных',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: p.muted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Icon(Icons.expand_more_rounded,
                            size: 20, color: p.muted),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
