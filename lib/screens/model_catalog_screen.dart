// Copyright (c) 2026 Minkail. All rights reserved.

// Экран каталога моделей: человеческие имена, поиск по имени и id,
// фильтры только по подтверждённым фактам каталога, цены и провайдер
// на виду, избранное/недавние/рекомендуемые сверху, служебные модели
// (embeddings и т.п.) — в сворачиваемом разделе «Остальные модели».
//
// Выбор модели идёт по идентичности connectionId+providerId+modelId:
// одна модель у Polza и RouterAI не смешивается, чужой пресет не
// включается молча, в запрос уходит точный id из каталога.
// Офлайн экран показывает дисковый кэш каталога с датой и текущую
// модель сам не заменяет.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../core/auth/polza_auth_service.dart';
import '../core/auth/routerai_auth_service.dart';
import '../core/catalog/model_catalog_browse.dart';
import '../core/catalog/model_catalog_store.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../core/models/model_identity.dart';
import '../theme.dart';

/// Человеческая подпись провайдера маршрута.
String catalogProviderLabel(String providerId) => switch (providerId) {
      'polza' => 'Polza AI',
      'routerai' => 'RouterAI',
      'openrouter' => 'OpenRouter',
      _ => providerId,
    };

/// Модели всех известных подключений из кэша каталога (без сети) плюс
/// подключения только из дискового кэша (сессия истекла/пресет удалён):
/// их модели видны с датой кэша, но не выбираются.
List<CatalogBrowseItem> catalogItemsFromCache() {
  final items = <CatalogBrowseItem>[];
  final known = providerCatalog.knownConnections();
  final knownIds = <String>{for (final c in known) c.id};

  for (final connection in known) {
    final presetId = connection.id.startsWith('preset:')
        ? connection.id.substring('preset:'.length)
        : null;
    final preset = presetId == null ? null : presets.byId(presetId);
    final providerId = providerIdForBaseUrl(
      connection.baseUrl,
      explicit: preset?.providerId ?? '',
    );
    final syncedAt = providerCatalog.lastSyncedAt(connection.id);
    for (final entry in providerCatalog.cachedEntries(connection)) {
      if (entry.id.trim().isEmpty) continue;
      items.add(CatalogBrowseItem(
        entry: entry,
        identity: ModelIdentity(
          connectionId: connection.id,
          providerId: providerId,
          modelId: entry.id,
        ),
        providerLabel: catalogProviderLabel(providerId),
        connectionLabel: preset != null
            ? (preset.name.trim().isNotEmpty
                ? 'пресет «${preset.name.trim()}»'
                : 'пресет')
            : '',
        baseUrl: connection.baseUrl,
        apiKey: connection.apiKey,
        syncedAt: syncedAt,
      ));
    }
  }

  for (final cid in providerCatalog.cachedConnectionIds()) {
    if (knownIds.contains(cid)) continue;
    // Пресет, который существует и настроен, уже представлен своим
    // подключением (или дублем того же адреса/ключа) — второй раз его
    // кэш не показываем.
    if (cid.startsWith('preset:')) {
      final preset = presets.byId(cid.substring('preset:'.length));
      if (preset != null &&
          preset.baseUrl.trim().isNotEmpty &&
          preset.apiKey.trim().isNotEmpty) {
        continue;
      }
    }
    final providerId = switch (cid) {
      'polza' => 'polza',
      'routerai' => 'routerai',
      _ => 'custom',
    };
    final syncedAt = providerCatalog.lastSyncedAt(cid);
    for (final entry in providerCatalog.cachedEntriesForId(cid)) {
      if (entry.id.trim().isEmpty) continue;
      items.add(CatalogBrowseItem(
        entry: entry,
        identity: ModelIdentity(
          connectionId: cid,
          providerId: providerId,
          modelId: entry.id,
        ),
        // Вечер 2026-12-31 (Tedd): «Своё подключение · сейчас
        // недоступна» непонятно. Называем провайдера, где он
        // известен, и честно говорим, что сделать.
        providerLabel: cid == 'global'
            ? 'Подключение из настроек'
            : catalogProviderLabel(providerId),
        connectionLabel: 'подключите, чтобы выбрать',
        syncedAt: syncedAt,
      ));
    }
  }
  return dedupeCatalogItems(items);
}

/// Дубли одной модели (вечер 2026-12-31, скриншот Tedd: Qwen3.7
/// Flash дважды — недоступная запись из кэша «global» с
/// providerId=custom и рабочая RouterAI с теми же ценами).
/// Недоступный дубль рабочей модели убираем по modelId, даже если
/// провайдер записи неизвестен; ручной дубль (global) рабочей
/// OAuth-модели — тоже. Одна модель у двух РАБОЧИХ провайдеров
/// (Polza и RouterAI) остаётся обеими записями: провайдер и цена
/// на виду, выбор по полной идентичности. Пресеты не трогаем —
/// это осознанно разные подключения.
List<CatalogBrowseItem> dedupeCatalogItems(
    List<CatalogBrowseItem> items) {
  final selectableModelIds = <String>{
    for (final i in items)
      if (i.selectable && !i.identity.connectionId.startsWith('preset:'))
        i.modelId,
  };
  return items.where((i) {
    if (i.identity.connectionId.startsWith('preset:')) return true;
    if (!selectableModelIds.contains(i.modelId)) return true;
    if (!i.selectable) return false;
    // Рабочий global-дубль: та же модель есть у OAuth-подключения.
    if (i.identity.connectionId == 'global' &&
        items.any((o) =>
            o.selectable &&
            o.modelId == i.modelId &&
            o.identity.connectionId != 'global' &&
            !o.identity.connectionId.startsWith('preset:'))) {
      return false;
    }
    return true;
  }).toList();
  return items;
}

/// Выбор модели каталога. Возвращает null при успехе либо честный текст
/// ошибки (модель при этом не переключается на чужого провайдера).
/// Точный id из каталога записывается без изменений.
Future<String?> pickCatalogModel(CatalogBrowseItem item) async {
  if (!item.selectable) {
    return 'Эта модель сейчас недоступна: подключение не настроено. '
        'Подключите провайдера в настройках — текущая модель '
        'не изменена.';
  }
  final cid = item.identity.connectionId;
  final providerId = item.providerId;
  final modelId = item.modelId;

  Future<void> clearForeignPreset() async {
    final active = presets.active;
    if (active != null &&
        active.id != PresetStore.defaultPresetId &&
        providerIdForBaseUrl(active.baseUrl, explicit: active.providerId) !=
            providerId) {
      await presets.clearActive();
    }
  }

  try {
    if (cid == 'polza' && polzaAuth.isAuthenticated) {
      await clearForeignPreset();
      polzaAuth.applyToSettings();
      await presets.updateActivePresetModel(modelId);
      settings.setConnection(
        key: polzaAuth.accessToken,
        url: PolzaAuthService.polzaBaseUrl,
        mdl: modelId,
      );
    } else if (cid == 'routerai' && routerAiAuth.isAuthenticated) {
      await clearForeignPreset();
      routerAiAuth.applyToSettings();
      await presets.updateActivePresetModel(modelId);
      settings.setConnection(
        key: routerAiAuth.accessToken,
        url: RouterAiAuthService.routeraiBaseUrl,
        mdl: modelId,
      );
    } else if (cid.startsWith('preset:')) {
      final preset = presets.byId(cid.substring('preset:'.length));
      if (preset == null ||
          preset.baseUrl.trim().isEmpty ||
          preset.apiKey.trim().isEmpty) {
        return 'Пресет этого подключения не найден или не заполнен. '
            'Текущая модель не изменена.';
      }
      // Активная OAuth-сессия другого провайдера перекрыла бы маршрут
      // пресета: честно отказываемся вместо молчаливого чужого выбора.
      if (polzaAuth.isAuthenticated &&
          providerId != 'polza' &&
          providerId != 'routerai') {
        return 'Сейчас активна сессия Polza AI, маршрут этого пресета '
            'не включится. Текущая модель не изменена.';
      }
      if (!polzaAuth.isAuthenticated &&
          routerAiAuth.isAuthenticated &&
          providerId != 'routerai') {
        return 'Сейчас активна сессия RouterAI, маршрут этого пресета '
            'не включится. Текущая модель не изменена.';
      }
      await presets.setActive(preset.id);
      await presets.updateActivePresetModel(modelId);
    } else {
      // Подключение из настроек (global) и прочие ручные подключения.
      if (polzaAuth.isAuthenticated && providerId != 'polza') {
        return 'Сейчас активна сессия Polza AI. Чтобы выбрать модель '
            'этого подключения, войдите через его провайдера или '
            'выберите пресет. Текущая модель не изменена.';
      }
      if (!polzaAuth.isAuthenticated &&
          routerAiAuth.isAuthenticated &&
          providerId != 'routerai') {
        return 'Сейчас активна сессия RouterAI. Чтобы выбрать модель '
            'этого подключения, войдите через его провайдера или '
            'выберите пресет. Текущая модель не изменена.';
      }
      await clearForeignPreset();
      await presets.updateActivePresetModel(modelId);
      settings.setConnection(key: item.apiKey, url: item.baseUrl, mdl: modelId);
    }
  } catch (_) {
    return 'Не удалось сохранить выбранную модель.';
  }

  final current = activeModelIdentity();
  if (current.providerId != providerId || current.modelId != modelId) {
    return 'Не удалось переключить маршрут на ${item.providerLabel}: '
        'проверьте подключение в настройках.';
  }
  return null;
}

class ModelCatalogScreen extends StatefulWidget {
  /// Загрузчик моделей для тестов; в приложении — кэш + синхронизация
  /// подключений ProviderCatalogService.
  final Future<List<CatalogBrowseItem>> Function()? itemsLoader;

  /// Обработчик выбора для тестов; в приложении — [pickCatalogModel].
  final Future<String?> Function(CatalogBrowseItem item)? pickHandler;

  final ModelCatalogUserStore? userStore;

  const ModelCatalogScreen({
    super.key,
    this.itemsLoader,
    this.pickHandler,
    this.userStore,
  });

  @override
  State<ModelCatalogScreen> createState() => _ModelCatalogScreenState();
}

class _ModelCatalogScreenState extends State<ModelCatalogScreen> {
  final TextEditingController _search = TextEditingController();
  List<CatalogBrowseItem> _items = const <CatalogBrowseItem>[];
  List<String> _notices = const <String>[];
  bool _loading = true;
  bool _otherExpanded = false;

  String? _category;
  String? _providerId;
  bool _imageInputOnly = false;
  bool _toolsOnly = false;
  bool _searchOnly = false;
  bool _reasoningOnly = false;

  ModelCatalogUserStore get _store =>
      widget.userStore ?? modelCatalogUserStore;

  CatalogBrowseFilter get _filter => CatalogBrowseFilter(
        query: _search.text,
        category: _category,
        providerId: _providerId,
        imageInputOnly: _imageInputOnly,
        toolsOnly: _toolsOnly,
        searchOnly: _searchOnly,
        reasoningOnly: _reasoningOnly,
      );

  /// Фильтр «Рассуждения» честен только когда каталог выбранного
  /// провайдера хоть у одной модели подтвердил рассуждения
  /// (RouterAI их не подтверждает — пустой список выглядел поломкой).
  bool get _reasoningFilterAvailable => _items.any(
        (i) =>
            (_providerId == null || i.providerId == _providerId) &&
            i.facts.reasoning == true,
      );

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStoreChanged);
    unawaited(_load(force: false));
  }

  @override
  void dispose() {
    _store.removeListener(_onStoreChanged);
    _search.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load({required bool force}) async {
    setState(() => _loading = true);
    await _store.load();
    final loader = widget.itemsLoader;
    if (loader != null) {
      final items = await loader();
      if (!mounted) return;
      setState(() {
        _items = items;
        _notices = const <String>[];
        _loading = false;
      });
      return;
    }

    await providerCatalog.loadCache();
    if (!mounted) return;
    // Сначала кэш (офлайн виден сразу, с датой), затем обновление.
    setState(() {
      _items = catalogItemsFromCache();
      _loading = _items.isEmpty;
    });

    final notices = <String>[];
    for (final connection in providerCatalog.knownConnections()) {
      try {
        final result = await providerCatalog.sync(connection, force: force);
        if (result.error != null) {
          final label = catalogProviderLabel(
            providerIdForBaseUrl(connection.baseUrl),
          );
          final at = providerCatalog.lastSyncedAt(connection.id);
          notices.add(
            result.entries.isNotEmpty && at != null
                ? '$label: не удалось обновить список моделей, '
                    'показаны сохранённые от '
                    '${catalogSyncDateLabel(at)}. '
                    'Текущая модель не изменена.'
                : '$label: ${result.error}',
          );
        }
      } catch (_) {
        notices.add('Не удалось обновить список моделей.');
      }
    }
    if (!mounted) return;
    setState(() {
      _items = catalogItemsFromCache();
      _notices = notices;
      _loading = false;
    });
  }

  Future<void> _pick(CatalogBrowseItem item) async {
    final handler = widget.pickHandler ?? pickCatalogModel;
    final error = await handler(item);
    if (!mounted) return;
    if (error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error)),
      );
      return;
    }
    await _store.recordRecent(item.identity);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Модель: ${item.humanName} · ${item.providerLabel}'),
      ),
    );
    Navigator.pop(context);
  }

  Future<void> _toggleFavorite(CatalogBrowseItem item) async {
    await _store.toggleFavorite(item.identity);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = settings.palette;
    final sections = buildCatalogSections(
      _items,
      filter: _filter,
      favoriteKeys: _store.favoriteKeys,
      recentKeys: _store.recentKeys,
    );
    final providers = <String, String>{
      for (final item in _items) item.providerId: item.providerLabel,
    };
    final rows = _buildRows(sections);

    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        title: const Text('Каталог моделей'),
        actions: [
          IconButton(
            tooltip: 'Обновить список моделей',
            icon: const Icon(Icons.refresh),
            onPressed: _loading ? null : () => unawaited(_load(force: true)),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Поиск по названию модели',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Очистить поиск',
                        icon: const Icon(Icons.clear),
                        onPressed: () => setState(_search.clear),
                      ),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                _chip(p, 'Все', _category == null,
                    () => setState(() => _category = null)),
                _chip(p, 'Текст', _category == 'text',
                    () => setState(() => _category = 'text')),
                _chip(p, 'Картинки', _category == 'image',
                    () => setState(() => _category = 'image')),
                _chip(p, 'Видео', _category == 'video',
                    () => setState(() => _category = 'video')),
                _chip(p, 'Аудио', _category == 'audio',
                    () => setState(() => _category = 'audio')),
                if (providers.length > 1) ...[
                  const SizedBox(width: 12),
                  _chip(p, 'Все провайдеры', _providerId == null,
                      () => setState(() => _providerId = null)),
                  for (final e in providers.entries)
                    _chip(p, e.value, _providerId == e.key, () {
                      setState(() {
                        _providerId = e.key;
                        if (!_items.any((i) =>
                            i.providerId == e.key &&
                            i.facts.reasoning == true)) {
                          _reasoningOnly = false;
                        }
                      });
                    }),
                ],
              ],
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                _chip(p, 'Вход картинок', _imageInputOnly,
                    () => setState(() => _imageInputOnly = !_imageInputOnly)),
                _chip(p, 'Инструменты', _toolsOnly,
                    () => setState(() => _toolsOnly = !_toolsOnly)),
                _chip(p, 'Поиск', _searchOnly,
                    () => setState(() => _searchOnly = !_searchOnly)),
                _chip(
                  p,
                  'Рассуждения',
                  _reasoningOnly,
                  _reasoningFilterAvailable
                      ? () =>
                          setState(() => _reasoningOnly = !_reasoningOnly)
                      : null,
                ),
              ],
            ),
          ),
          if (!_reasoningFilterAvailable && _items.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
              child: Text(
                (_providerId == 'routerai' ||
                        (_providerId == null &&
                            _items.isNotEmpty &&
                            _items.every(
                                (i) => i.providerId == 'routerai')))
                    ? 'RouterAI не сообщает, какие модели умеют '
                        'рассуждать, поэтому фильтр «Рассуждения» '
                        'для него недоступен — список не пуст, '
                        'просто провайдер молчит.'
                    : 'Провайдер не сообщает, какие модели умеют '
                        'рассуждать, поэтому фильтр «Рассуждения» '
                        'сейчас недоступен.',
                style: TextStyle(color: p.muted, fontSize: 12),
              ),
            ),
          if (_cacheLine() != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                _cacheLine()!,
                style: TextStyle(color: p.muted, fontSize: 12),
              ),
            ),
          for (final notice in _notices)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                notice,
                style: TextStyle(color: p.muted, fontSize: 12.5),
              ),
            ),
          if (sections.missingFavorites > 0 || sections.missingRecent > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                'Часть избранных и недавних моделей провайдер больше '
                'не показывает. Другой моделью они не заменены.',
                style: TextStyle(color: p.muted, fontSize: 12.5),
              ),
            ),
          const SizedBox(height: 8),
          Expanded(
            child: _loading && _items.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : sections.isEmpty
                    ? _emptyState(p)
                    : ListView.builder(
                        itemCount: rows.length,
                        itemBuilder: (context, index) =>
                            _rowWidget(p, rows[index]),
                      ),
          ),
        ],
      ),
    );
  }

  String? _cacheLine() {
    if (_items.isEmpty) return null;
    final dates = <DateTime>{
      for (final item in _items)
        if (item.syncedAt != null) item.syncedAt!,
    };
    if (dates.isEmpty) return null;
    final earliest = dates.reduce((a, b) => a.isBefore(b) ? a : b);
    if (_notices.isNotEmpty || isStaleCatalog(earliest)) {
      return 'Показаны сохранённые модели от '
          '${catalogSyncDateLabel(earliest)} — обновить список '
          'сейчас не удалось.';
    }
    return 'Список моделей обновлён ${catalogSyncDateLabel(earliest)}.';
  }

  Widget _emptyState(Palette p) {
    final text = _items.isEmpty
        ? 'Моделей пока нет. Подключите Polza AI или RouterAI '
            'в настройках, затем обновите список.'
        : 'Ничего не нашлось. Фильтры оставляют только модели, '
            'у которых провайдер подтвердил эту возможность.';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: p.muted, fontSize: 14, height: 1.4),
        ),
      ),
    );
  }

  Widget _chip(Palette p, String label, bool selected, VoidCallback? onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: onTap == null ? null : (_) => onTap(),
        selectedColor: p.accent.withValues(alpha: 0.2),
        side: BorderSide(color: selected ? p.accent : p.border),
        labelStyle: TextStyle(
          color: selected ? p.accent : p.muted,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  List<_CatalogRow> _buildRows(CatalogSections sections) {
    final rows = <_CatalogRow>[];
    void addSection(
      String title,
      List<CatalogBrowseItem> items, {
      bool withReasons = false,
    }) {
      if (items.isEmpty) return;
      rows.add(_CatalogRow.header('$title · ${items.length}'));
      for (final item in items) {
        rows.add(_CatalogRow.item(item, withReasons: withReasons));
      }
    }

    addSection('Избранное', sections.favorites);
    addSection('Недавние', sections.recent);
    addSection('Рекомендуемые', sections.recommended, withReasons: true);
    addSection('Все модели', sections.main);
    if (sections.other.isNotEmpty) {
      final expanded = _otherExpanded || _filter.isActive;
      rows.add(_CatalogRow.otherHeader(
        'Остальные модели · ${sections.other.length}',
        expanded,
      ));
      if (expanded) {
        rows.add(const _CatalogRow.note(
          'Служебные модели и те, о которых провайдер почти ничего '
          'не сообщил. Они находятся поиском и здесь.',
        ));
        for (final item in sections.other) {
          rows.add(_CatalogRow.item(item));
        }
      }
    }
    return rows;
  }

  Widget _rowWidget(Palette p, _CatalogRow row) {
    switch (row.kind) {
      case _RowKind.header:
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
          child: Text(
            row.title,
            style: TextStyle(
              color: p.accent,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
        );
      case _RowKind.otherHeader:
        return ListTile(
          dense: true,
          title: Text(
            row.title,
            style: TextStyle(
              color: p.accent,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
          trailing: Icon(
            row.expanded ? Icons.expand_less : Icons.expand_more,
            color: p.muted,
          ),
          onTap: () => setState(() => _otherExpanded = !_otherExpanded),
        );
      case _RowKind.note:
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            row.title,
            style: TextStyle(color: p.muted, fontSize: 12.5, height: 1.35),
          ),
        );
      case _RowKind.item:
        return _itemTile(p, row.item!, withReasons: row.withReasons);
    }
  }

  Widget _itemTile(
    Palette p,
    CatalogBrowseItem item, {
    bool withReasons = false,
  }) {
    final current = activeModelIdentity();
    // Текущая — по полной идентичности; пресет с той же моделью не
    // помечается текущей из-за совпадения провайдера и id.
    final isCurrent = current.key == item.key ||
        (current.providerId == item.providerId &&
            current.modelId == item.modelId &&
            !current.connectionId.startsWith('preset:') &&
            !item.identity.connectionId.startsWith('preset:'));
    final price = priceLabel(item.entry);
    final facts = item.facts;
    final factChips = <String>[
      if (facts.category != null && facts.category != 'text')
        categoryLabel(facts.category),
      if (facts.imageInput == true) 'понимает картинки',
      if (facts.tools == true) 'инструменты',
      if (facts.search == true) 'поиск в интернете',
      if (facts.reasoning == true) 'рассуждает',
    ];
    final reasons =
        withReasons ? recommendationOf(item).reasons : const <String>[];
    final favorite = _store.isFavorite(item.identity);

    return ListTile(
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      leading: isCurrent
          ? Icon(Icons.check_circle, color: p.accent, size: 22)
          : null,
      title: Text(
        item.humanName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: p.text,
          fontSize: 15,
          fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            <String>[
              item.providerLabel,
              if (item.connectionLabel.isNotEmpty) item.connectionLabel,
            ].join(' · '),
            style: TextStyle(color: p.muted, fontSize: 12.5),
          ),
          Text(
            price ?? 'цена: нет данных',
            style: TextStyle(
              color: p.muted,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (factChips.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final chip in factChips)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: p.accent.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: p.accent.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        chip,
                        style: TextStyle(color: p.accent, fontSize: 11),
                      ),
                    ),
                ],
              ),
            ),
          if (reasons.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                // Вечер 2026-12-31: причина целиком, с переносом,
                // а не «хорошо работает с р…».
                'Рекомендуем: ${reasons.first}',
                maxLines: 2,
                style: TextStyle(color: p.muted, fontSize: 12.5, height: 1.3),
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
            padding: EdgeInsets.zero,
            tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
            icon: Icon(
              favorite ? Icons.star : Icons.star_border,
              color: favorite ? p.accent : p.muted,
              size: 22,
            ),
            onPressed: () => unawaited(_toggleFavorite(item)),
          ),
          IconButton(
            constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
            padding: EdgeInsets.zero,
            tooltip: 'Подробнее о модели',
            icon: Icon(Icons.info_outline, color: p.muted, size: 22),
            onPressed: () => _showDetails(item),
          ),
        ],
      ),
      onTap: () => unawaited(_pick(item)),
    );
  }

  void _showDetails(CatalogBrowseItem item) {
    final p = settings.palette;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final entry = item.entry;
        final facts = item.facts;
        String triState(bool? value) => switch (value) {
              true => 'да',
              false => 'нет',
              null => 'провайдер не сообщил',
            };
        final parameters = entry.mediaParams['parameters'];
        final parameterNames = parameters is Map
            ? <String>[for (final k in parameters.keys) k.toString()]
            : const <String>[];
        final reasons = recommendationOf(item).reasons;
        final favorite = _store.isFavorite(item.identity);

        Widget row(String label, String value) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 150,
                    child: Text(
                      label,
                      style: TextStyle(color: p.muted, fontSize: 13),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      value,
                      style: TextStyle(color: p.text, fontSize: 13.5),
                    ),
                  ),
                ],
              ),
            );

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.humanName,
                  style: TextStyle(
                    color: p.text,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  <String>[
                    item.providerLabel,
                    if (item.connectionLabel.isNotEmpty)
                      item.connectionLabel,
                  ].join(' · '),
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 150,
                      child: Text(
                        'Точный id',
                        style: TextStyle(color: p.muted, fontSize: 13),
                      ),
                    ),
                    Expanded(
                      child: SelectableText(
                        item.modelId,
                        style: TextStyle(
                          color: p.text,
                          fontSize: 13.5,
                          fontFamily: 'JetBrains Mono',
                          fontFamilyFallback: const ['monospace'],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Скопировать id',
                      icon: const Icon(Icons.copy, size: 20),
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: item.modelId),
                        );
                        if (!sheetContext.mounted) return;
                        ScaffoldMessenger.of(sheetContext).showSnackBar(
                          const SnackBar(content: Text('ID скопирован')),
                        );
                      },
                    ),
                  ],
                ),
                row('Провайдер', item.providerLabel),
                row('Цена', priceLabel(entry) ?? 'нет данных'),
                row(
                  'Тип',
                  entry.type.trim().isEmpty
                      ? 'нет данных'
                      : '${categoryLabel(facts.category)} '
                          '(${entry.rawType.trim().isEmpty ? entry.type : entry.rawType})',
                ),
                row('Понимает картинки', triState(facts.imageInput)),
                row('Инструменты', triState(facts.tools)),
                row('Поиск в интернете', triState(facts.search)),
                row('Рассуждает', triState(facts.reasoning)),
                if ((entry.reasoning?.levels.isNotEmpty ?? false))
                  row(
                    'Глубина рассуждений',
                    entry.reasoning!.levels.join(', '),
                  ),
                row(
                  'Что принимает на вход',
                  entry.modalities.isEmpty
                      ? 'нет данных'
                      : entry.modalities.join(', '),
                ),
                row(
                  'Память разговора',
                  entry.contextLength?.toString() ?? 'нет данных',
                ),
                row(
                  'Самый длинный ответ',
                  entry.maxCompletionTokens?.toString() ?? 'нет данных',
                ),
                row(
                  'Настройки от провайдера',
                  entry.supportedParams.isEmpty
                      ? 'нет данных'
                      : entry.supportedParams.join(', '),
                ),
                if (parameterNames.isNotEmpty)
                  row('Настройки медиа', parameterNames.join(', ')),
                if (entry.aspectRatios.isNotEmpty)
                  row('Соотношения сторон', entry.aspectRatios.join(', ')),
                if (entry.resolutions.isNotEmpty)
                  row('Разрешения', entry.resolutions.join(', ')),
                if (entry.durations.isNotEmpty)
                  row(
                    'Длительности, с',
                    entry.durations.join(', '),
                  ),
                if (entry.qualities.isNotEmpty)
                  row('Качество', entry.qualities.join(', ')),
                if (entry.maxReferenceImages != null)
                  row(
                    'Референсов, макс.',
                    entry.maxReferenceImages.toString(),
                  ),
                row(
                  'Откуда сведения',
                  catalogSourceLabel(entry.capabilitiesSource),
                ),
                row(
                  'Откуда цена',
                  entry.priceSource == null
                      ? 'нет данных'
                      : catalogSourceLabel(entry.priceSource!),
                ),
                row(
                  'Список обновлён',
                  item.syncedAt == null
                      ? 'нет данных'
                      : catalogSyncDateLabel(item.syncedAt!),
                ),
                if (reasons.isNotEmpty)
                  row('Почему рекомендуем', reasons.join(', ')),
                if (!item.selectable)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Эта модель сейчас недоступна: подключение '
                      'не настроено, выбрать её нельзя.',
                      style: TextStyle(color: p.muted, fontSize: 13),
                    ),
                  ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: item.selectable
                            ? () {
                                Navigator.pop(sheetContext);
                                unawaited(_pick(item));
                              }
                            : null,
                        child: const Text('Выбрать модель'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await _toggleFavorite(item);
                        if (sheetContext.mounted) {
                          Navigator.pop(sheetContext);
                        }
                      },
                      icon: Icon(
                        favorite ? Icons.star : Icons.star_border,
                        size: 20,
                      ),
                      label: Text(favorite ? 'В избранном' : 'В избранное'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

enum _RowKind { header, otherHeader, note, item }

class _CatalogRow {
  final _RowKind kind;
  final String title;
  final CatalogBrowseItem? item;
  final bool expanded;
  final bool withReasons;

  const _CatalogRow._(
    this.kind, {
    this.title = '',
    this.item,
    this.expanded = false,
    this.withReasons = false,
  });

  const _CatalogRow.header(String title) : this._(_RowKind.header, title: title);

  const _CatalogRow.otherHeader(String title, bool expanded)
      : this._(_RowKind.otherHeader, title: title, expanded: expanded);

  const _CatalogRow.note(String title) : this._(_RowKind.note, title: title);

  const _CatalogRow.item(CatalogBrowseItem item, {bool withReasons = false})
      : this._(_RowKind.item, item: item, withReasons: withReasons);
}
