// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../app_state.dart';
// ignore: unused_import
import '../core/auth/polza_auth_service.dart';
// ignore: unused_import
import '../core/auth/routerai_auth_service.dart';
import '../core/catalog/model_catalog_browse.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../core/security/endpoint_policy.dart';

/// Секция «НОВОЕ ПОДКЛЮЧЕНИЕ» в настройках: ручной ввод Base URL и
/// API-ключа для сторонних OpenAI-совместимых API.
///
/// Идёт отдельной секцией НИЖЕ карточек OAuth-подключений (Polza AI,
/// RouterAI): у каждого OAuth-подключения своя кнопка «Загрузить модели»
/// ВНУТРИ его карточки, поэтому здесь нет ни глобального статуса
/// «Активное подключение», ни дублирующей кнопки для OAuth-сессий.
/// Загрузка моделей использует исключительно введённые здесь адрес и
/// ключ; после успешной загрузки список моделей остаётся под секцией
/// и не исчезает. Выбор модели сохраняется в настройки
/// (и синхронизируется в пресет).
class GlobalConnectionSection extends StatefulWidget {
  const GlobalConnectionSection({super.key});

  @override
  State<GlobalConnectionSection> createState() =>
      _GlobalConnectionSectionState();
}

class _GlobalConnectionSectionState extends State<GlobalConnectionSection> {
  late final TextEditingController _url;
  late final TextEditingController _key;
  late final TextEditingController _model;
  bool _showKey = false;
  bool _loadingModels = false;
  String? _modelsError;
  List<String> _models = const <String>[];
  Map<String, String?> _prices = const <String, String?>{};
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    // Если в настройках лежит адрес/ключ OAuth-провайдера, в ручные поля
    // их не подставляем: секция предназначена для сторонних API.
    final storedBase = settings.baseUrl.trim();
    final isOAuthUrl = EndpointPolicy.isPolzaUrl(storedBase) ||
        EndpointPolicy.isRouterAiUrl(storedBase);
    _url = TextEditingController(text: isOAuthUrl ? '' : storedBase);
    _key = TextEditingController(text: isOAuthUrl ? '' : settings.apiKey);
    _model = TextEditingController(text: settings.model);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _url.dispose();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  /// Сохраняем с небольшой задержкой, чтобы не писать в хранилище
  /// на каждом нажатии клавиши.
  void _changed() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 500), () {
      settings.setConnection(
        key: _key.text,
        url: _url.text,
        mdl: _model.text,
      );
    });
  }

  void _snack(String text) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  /// GET {Base URL}/models по ВВЕДЁННЫМ здесь адресу и ключу.
  Future<void> _loadModels() async {
    if (_loadingModels) return;
    final base = _url.text.trim().replaceAll(RegExp(r'/+$'), '');
    final key = _key.text.trim();
    if (base.isEmpty ||
        !(base.startsWith('http://') || base.startsWith('https://'))) {
      _snack('Base URL должен начинаться с http:// или https://');
      return;
    }
    if (key.isEmpty) {
      _snack('Введите API-ключ');
      return;
    }
    setState(() => _loadingModels = true);
    // Параллельно обновляем каталог моделей этого подключения
    // (возможности и цены), не задерживая загрузку списка.
    final catalogSync = providerCatalog.sync(
      CatalogConnection(id: 'global', baseUrl: base, apiKey: key),
      force: true,
    );
    try {
      // L49-A: редирект не уносит Authorization на другой хост.
      final client = http.Client();
      final http.Response resp;
      try {
        final request = http.Request('GET', Uri.parse('$base/models'))
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $key';
        resp = await client
            .send(request)
            .then(http.Response.fromStream)
            .timeout(const Duration(seconds: 30));
      } finally {
        client.close();
      }
      if (!mounted) return;
      if (resp.statusCode != 200) {
        setState(() {
          _loadingModels = false;
          _modelsError =
              'Ошибка ${resp.statusCode}. Проверьте ключ и адрес.';
        });
        return;
      }
      final ids = <String>{};
      try {
        final j = jsonDecode(resp.body);
        if (j is Map && j['data'] is List) {
          for (final e in (j['data'] as List)) {
            String? id;
            if (e is Map) {
              final v = e['id'] ?? e['name'];
              if (v is String && v.trim().isNotEmpty) id = v.trim();
            } else if (e is String && e.trim().isNotEmpty) {
              id = e.trim();
            }
            if (id != null) ids.add(id);
          }
        }
      } catch (_) {}
      // Цены — из каталога этого же подключения по единице модели.
      try {
        await catalogSync;
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _loadingModels = false;
        if (ids.isNotEmpty) {
          _models = ids.toList()..sort();
          _prices = <String, String?>{
            for (final e in providerCatalog.cachedEntriesForId('global'))
              e.id.trim(): priceLabel(e),
          };
          _modelsError = null;
        } else {
          _modelsError = 'Сервер не вернул ни одной модели.';
        }
      });
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _loadingModels = false;
        _modelsError = 'Сервер не ответил за 30 секунд.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingModels = false;
        _modelsError =
            'Не удалось загрузить модели: проверьте адрес и сеть.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        final dropdownValue =
            _models.contains(_model.text.trim()) ? _model.text.trim() : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'НОВОЕ ПОДКЛЮЧЕНИЕ',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
                color: p.accent,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Сторонний OpenAI-совместимый API: введите Base URL и '
              'API-ключ, затем загрузите список моделей.',
              style: TextStyle(color: p.muted, fontSize: 13),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _url,
              autocorrect: false,
              keyboardType: TextInputType.url,
              cursorColor: p.accent,
              onChanged: (_) => _changed(),
              decoration: const InputDecoration(
                labelText: 'Base URL',
                hintText: 'https://api.example.com/v1',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _key,
              obscureText: !_showKey,
              autocorrect: false,
              enableSuggestions: false,
              cursorColor: p.accent,
              onChanged: (_) => _changed(),
              decoration: InputDecoration(
                labelText: 'API-ключ',
                suffixIcon: IconButton(
                  tooltip: _showKey ? 'Скрыть ключ' : 'Показать ключ',
                  icon: Icon(
                    _showKey ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () => setState(() => _showKey = !_showKey),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _model,
              autocorrect: false,
              cursorColor: p.accent,
              onChanged: (_) => _changed(),
              decoration: const InputDecoration(
                labelText: 'Модель',
                hintText: 'ID модели',
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _loadingModels ? null : _loadModels,
              style: OutlinedButton.styleFrom(
                side: BorderSide(
                  color: p.accent.withValues(alpha: 0.6),
                  width: 1,
                ),
              ),
              icon: _loadingModels
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.keyboard_double_arrow_down, size: 24),
              label: const Text('Загрузить модели и цены'),
            ),
            if (_modelsError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _modelsError!,
                  style: TextStyle(color: p.muted, fontSize: 13),
                ),
              ),
            if (_models.isNotEmpty) ...[
              const SizedBox(height: 4),
              // L10-model-panel-cleanup: видимая подпись «Выберите модель»
              // убрана — семантическое имя dropdown сохранено: пока модель
              // не выбрана, screen reader объявляет «Выберите модель»;
              // после выбора — идентификатор выбранной модели.
              // L10-heal1 (анализатор dead_null_aware_expression): в ветке
              // «модель выбрана» dropdownValue гарантированно не null —
              // резервный `?? ''` удалён.
              Semantics(
                label: dropdownValue == null
                    ? 'Выберите модель'
                    : 'Модель: $dropdownValue',
                child: DropdownButtonFormField<String>(
                  key: ValueKey<String?>(dropdownValue),
                  initialValue: dropdownValue,
                  isExpanded: true,
                  decoration: const InputDecoration(),
                  items: [
                    for (final m in _models)
                      DropdownMenuItem<String>(
                        value: m,
                        child: Text(
                          '$m · ${_prices[m] ?? 'цена: нет данных'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    _model.text = v;
                    _model.selection =
                        TextSelection.collapsed(offset: v.length);
                    _changed();
                    setState(() {});
                  },
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
