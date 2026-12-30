// Copyright (c) 2026 Minkail. All rights reserved.

// L67-first-launch: первый запуск — быстрая настройка по шагам,
// тёмные экраны с подсказками в стиле приложения (графит/медь из
// палитры; светлая тема берёт свои цвета той же палитры и не ломается).
//
// Шаги: 1) что такое GenTech; 2) выбор агрегатора — Polza
// рекомендуемая первой, RouterAI равноправной второй, честная
// разница без выдуманных цен; 3) подключение существующим OAuth в
// браузере (PKCE, exact redirect/state, ключ в Keystore — #1059,
// механизм не дублируется); 4) готовность с рекомендуемой моделью
// из каталога подключения человеческим именем.
//
// На пути новичка нет API/Base URL/профилей/токенов. Ручной ключ —
// тихий отдельный путь на шаге подключения («У меня уже есть ключ»),
// тем же существующим completeWithCodeOrKey. Пропуск «Позже» честный:
// приложение открывается без подключения, отправка потом ведёт сюда
// же, а не изображает ответ. Обещаний подписки/пробного периода нет.
//
// quick_setup_screen.dart мёртв (импортов нет) и молча не оживляется:
// это новый экран.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/auth/polza_auth_service.dart';
import '../core/auth/routerai_auth_service.dart';
import '../core/catalog/catalog_entry.dart';
import '../core/catalog/model_catalog_browse.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../core/models/model_identity.dart';
import '../features/onboarding/onboarding_state.dart';
import 'model_catalog_screen.dart' show pickCatalogModel;
import '../theme.dart';

/// Запуск существующего OAuth выбранного агрегатора.
typedef OnboardingConnect = Future<void> Function(OnboardingProvider provider);

/// Ручной ключ существующим механизмом агрегатора.
typedef OnboardingManualKey = Future<bool> Function(
  OnboardingProvider provider,
  String key,
);

class OnboardingScreen extends StatefulWidget {
  /// Подключение завершено (шаг готовности подтверждён кнопкой).
  final VoidCallback onFinished;

  /// «Позже»: открыть приложение без подключения.
  final VoidCallback onSkipped;

  /// С какого шага начать: 0 — знакомство, 1 — выбор агрегатора
  /// (отправка без подключения ведёт сразу к выбору).
  final int initialStep;

  /// Подмены для тестов: фейковый OAuth/ключ и состояние подключения
  /// вместо живых синглтонов. В приложении всегда null — работают
  /// существующие polzaAuth/routerAiAuth.
  final OnboardingConnect? connectOverride;
  final OnboardingManualKey? manualKeyOverride;
  final ValueListenable<bool>? connectedOverride;
  final List<CatalogEntry>? catalogEntriesOverride;
  final String? currentModelOverride;

  const OnboardingScreen({
    super.key,
    required this.onFinished,
    required this.onSkipped,
    this.initialStep = 0,
    this.connectOverride,
    this.manualKeyOverride,
    this.connectedOverride,
    this.catalogEntriesOverride,
    this.currentModelOverride,
  });

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  late int _step;
  OnboardingProvider _provider = OnboardingProvider.polza;
  bool _connecting = false;
  String? _localError;

  /// Id рекомендуемой модели, уже выбранной автоматически: каталог
  /// может догрузиться на шаге готовности, выбор делается один раз.
  String _appliedRecommendedId = '';

  @override
  void initState() {
    super.initState();
    _step = widget.initialStep.clamp(0, 1);
    polzaAuth.addListener(_onAuthChanged);
    routerAiAuth.addListener(_onAuthChanged);
    providerCatalog.addListener(_onAuthChanged);
    widget.connectedOverride?.addListener(_onAuthChanged);
  }

  @override
  void dispose() {
    polzaAuth.removeListener(_onAuthChanged);
    routerAiAuth.removeListener(_onAuthChanged);
    providerCatalog.removeListener(_onAuthChanged);
    widget.connectedOverride?.removeListener(_onAuthChanged);
    super.dispose();
  }

  bool get _selectedConnected {
    final override = widget.connectedOverride;
    if (override != null) return override.value;
    return switch (_provider) {
      OnboardingProvider.polza => polzaAuth.isAuthenticated,
      OnboardingProvider.routerAi => routerAiAuth.isAuthenticated,
    };
  }

  bool get _selectedAuthenticating {
    if (_connecting) return true;
    if (widget.connectedOverride != null) return false;
    return switch (_provider) {
      OnboardingProvider.polza => polzaAuth.isAuthenticating,
      OnboardingProvider.routerAi => routerAiAuth.isAuthenticating,
    };
  }

  String? get _selectedError {
    if (_localError != null) return _localError;
    if (widget.connectedOverride != null) return null;
    return switch (_provider) {
      OnboardingProvider.polza => polzaAuth.errorMessage,
      OnboardingProvider.routerAi => routerAiAuth.errorMessage,
    };
  }

  void _onAuthChanged() {
    if (!mounted) return;
    // Подключение завершилось в браузере — шаг готовности. Каталог
    // мог догрузиться позже входа: экран просто перестроится и имя
    // рекомендуемой модели обновится из кэша.
    if (_step == 2 && _selectedConnected) {
      setState(() {
        _step = 3;
        _connecting = false;
        _localError = null;
      });
      _maybeApplyRecommended();
      return;
    }
    setState(() {});
    if (_step == 3) _maybeApplyRecommended();
  }

  /// Рекомендуемая модель из каталога выбирается по-настоящему тем
  /// же pickCatalogModel, что экран каталога, — но только когда
  /// текущая модель пуста либо это дефолт подключения: уже выбранную
  /// пользователем модель онбординг не перетирает.
  void _maybeApplyRecommended() {
    if (widget.connectedOverride != null) return;
    if (!_selectedConnected) return;
    final entry = recommendedCatalogEntry(
      providerCatalog.cachedEntriesForId(_provider.connectionId),
    );
    if (entry == null || entry.id == _appliedRecommendedId) return;
    final current = settings.currentModelId.trim();
    final defaultModel = _provider == OnboardingProvider.polza
        ? PolzaAuthService.defaultModel
        : RouterAiAuthService.defaultModel;
    if (current.isNotEmpty && current != defaultModel) return;
    _appliedRecommendedId = entry.id;
    final isPolza = _provider == OnboardingProvider.polza;
    pickCatalogModel(
      CatalogBrowseItem(
        entry: entry,
        identity: ModelIdentity(
          connectionId: _provider.connectionId,
          providerId: _provider.connectionId,
          modelId: entry.id,
        ),
        providerLabel: _provider.label,
        baseUrl: isPolza
            ? PolzaAuthService.polzaBaseUrl
            : RouterAiAuthService.routeraiBaseUrl,
        apiKey: isPolza ? polzaAuth.accessToken : routerAiAuth.accessToken,
      ),
    );
  }

  Future<void> _connect() async {
    setState(() {
      _connecting = true;
      _localError = null;
    });
    try {
      final override = widget.connectOverride;
      if (override != null) {
        await override(_provider);
      } else if (_provider == OnboardingProvider.polza) {
        await polzaAuth.startOAuthPkceFlow();
      } else {
        await routerAiAuth.startOAuthPkceFlow();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _localError = 'Не удалось открыть браузер для входа. '
            'Проверьте его наличие и попробуйте снова.');
      }
    } finally {
      // Реальный OAuth после запуска браузера ждёт callback: ожидание
      // показывает isAuthenticating сервиса, а не этот флаг.
      if (mounted) setState(() => _connecting = false);
      _onAuthChanged();
    }
  }

  void _cancelConnect() {
    if (widget.connectedOverride == null) {
      if (_provider == OnboardingProvider.polza) {
        polzaAuth.cancelAuthFlow();
      } else {
        routerAiAuth.cancelAuthFlow();
      }
    }
    setState(() {
      _connecting = false;
      _localError = null;
    });
  }

  Future<void> _manualKeyDialog(Palette p) async {
    final key = await showDialog<String>(
      context: context,
      builder: (_) => _ManualKeyDialog(provider: _provider),
    );
    if (key == null || key.isEmpty || !mounted) return;
    setState(() {
      _connecting = true;
      _localError = null;
    });
    var ok = false;
    try {
      final override = widget.manualKeyOverride;
      if (override != null) {
        ok = await override(_provider, key);
      } else if (_provider == OnboardingProvider.polza) {
        ok = await polzaAuth.completeWithCodeOrKey(key);
      } else {
        ok = await routerAiAuth.completeWithCodeOrKey(key);
      }
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _connecting = false);
    if (ok || _selectedConnected) {
      setState(() => _step = 3);
      _maybeApplyRecommended();
    } else if (_selectedError == null) {
      setState(() => _localError = 'Ключ не подошёл. Проверьте его '
          'в кабинете ${_provider.label} и попробуйте снова.');
    }
  }

  String get _recommendedModelName {
    final entries = widget.catalogEntriesOverride ??
        providerCatalog.cachedEntriesForId(_provider.connectionId);
    final current =
        (widget.currentModelOverride ?? settings.currentModelId).trim();
    final defaultModel = _provider == OnboardingProvider.polza
        ? PolzaAuthService.defaultModel
        : RouterAiAuthService.defaultModel;
    // Уже выбранную пользователем модель не называем рекомендуемой
    // и не перетираем: показываем её саму человеческим именем.
    if (current.isNotEmpty && current != defaultModel) {
      final entry = recommendedCatalogEntry(entries);
      if (entry == null || entry.id.trim() != current) {
        return formatModelId(current);
      }
    }
    return recommendedModelHumanName(
      entries: entries,
      currentModelId: current,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Тёмный графит/медь по решению Tedd (тёмные экраны-подсказки
    // быстрой настройки) независимо от выбранной темы приложения:
    // светлая тема чата при этом не меняется и не ломается.
    final p = palettes.firstWhere((palette) => palette.id == 'dark');
    return Scaffold(
      backgroundColor: p.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: Row(
                children: [
                  for (var i = 0; i < 4; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    Expanded(
                      child: Container(
                        height: 4,
                        decoration: BoxDecoration(
                          color: i <= _step ? p.accent : p.border,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
                child: switch (_step) {
                  0 => _welcomeStep(p),
                  1 => _chooseStep(p),
                  2 => _connectStep(p),
                  _ => _readyStep(p),
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
              child: _footer(p),
            ),
          ],
        ),
      ),
    );
  }

  Widget _footer(Palette p) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            key: const ValueKey<String>('onboarding_primary'),
            onPressed: _primaryAction,
            style: FilledButton.styleFrom(
              backgroundColor: p.accent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            child: Text(
              switch (_step) {
                0 => 'Продолжить',
                1 => 'Выбрать ${_provider.label}',
                2 => _selectedAuthenticating
                    ? 'Ждём подтверждение в браузере…'
                    : 'Подключить ${_provider.label}',
                _ => 'Начать',
              },
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            if (_step > 0 && _step < 3)
              TextButton(
                key: const ValueKey<String>('onboarding_back'),
                onPressed: () => setState(() {
                  if (_step == 2 && _selectedAuthenticating) {
                    _cancelConnect();
                  }
                  _step -= 1;
                  _localError = null;
                }),
                child: const Text('Назад'),
              )
            else
              const SizedBox(width: 64),
            if (_step < 3)
              TextButton(
                key: const ValueKey<String>('onboarding_skip'),
                onPressed: widget.onSkipped,
                child: const Text('Позже'),
              )
            else
              const SizedBox(width: 64),
          ],
        ),
      ],
    );
  }

  VoidCallback? get _primaryAction {
    if (_step == 2 && _selectedAuthenticating) return null;
    return () {
      switch (_step) {
        case 0:
        case 1:
          setState(() => _step += 1);
        case 2:
          _connect();
        default:
          widget.onFinished();
      }
    };
  }

  Widget _title(Palette p, String text) {
    return Text(
      text,
      style: fontStyle(
        settings.bodyFont,
        size: 28,
        weight: FontWeight.w700,
        color: p.text,
        height: 1.2,
      ),
    );
  }

  Widget _body(Palette p, String text) {
    return Text(
      text,
      style: TextStyle(fontSize: 15.5, color: p.muted, height: 1.45),
    );
  }

  Widget _welcomeStep(Palette p) {
    Widget point(IconData icon, String title, String subtitle) {
      return Padding(
        padding: const EdgeInsets.only(top: 18),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: p.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, color: p.accent, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: p.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  _body(p, subtitle),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: p.border),
          ),
          child: Icon(Icons.auto_awesome_rounded, color: p.accent, size: 32),
        ),
        const SizedBox(height: 22),
        _title(p, 'GenTech Chat'),
        const SizedBox(height: 10),
        _body(
          p,
          'Один чат для настоящих моделей разных компаний: '
          'исследование с источниками, разбор файлов и документы, '
          'которые можно править.',
        ),
        point(
          Icons.psychology_outlined,
          'Настоящие модели, с именами',
          'Видно, какая именно модель отвечает, а не безымянный «ИИ».',
        ),
        point(
          Icons.receipt_long_outlined,
          'Видимая цена',
          'Стоимость каждого ответа — прямо под ним, без сюрпризов.',
        ),
        point(
          Icons.description_outlined,
          'Документы, которые можно править',
          'Готовый текст открывается документом: правки, версии, '
              'сохранение в PDF.',
        ),
        const SizedBox(height: 26),
        Text(
          'Цена видна под ответом, а ключ хранится только на телефоне.',
          style: TextStyle(
            fontSize: 13.5,
            color: p.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _chooseStep(Palette p) {
    Widget providerCard(
      OnboardingProvider provider, {
      required String description,
      bool recommended = false,
    }) {
      final selected = _provider == provider;
      return Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          key: ValueKey<String>('onboarding_provider_${provider.name}'),
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => _provider = provider),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: selected ? p.accent : p.border,
                width: selected ? 2 : 1,
              ),
            ),
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        provider.label,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: p.text,
                        ),
                      ),
                    ),
                    if (recommended)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: p.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          'Рекомендуем',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: p.accent,
                          ),
                        ),
                      ),
                    const SizedBox(width: 8),
                    Icon(
                      selected
                          ? Icons.radio_button_checked_rounded
                          : Icons.radio_button_unchecked_rounded,
                      color: selected ? p.accent : p.muted,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _body(p, description),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(p, 'Где живут модели'),
        const SizedBox(height: 10),
        _body(
          p,
          'GenTech не продаёт доступ сам: модели оплачиваются с баланса '
          'одного из двух сервисов. Выберите любой — второй можно '
          'подключить позже в настройках.',
        ),
        const SizedBox(height: 22),
        providerCard(
          OnboardingProvider.polza,
          recommended: true,
          description: 'Вход в браузере, цены в рублях. Каталог сразу '
              'показывает возможности моделей — например, уровни '
              'размышлений и голоса озвучки.',
        ),
        const SizedBox(height: 12),
        providerCard(
          OnboardingProvider.routerAi,
          description: 'Тоже вход в браузере и цены в рублях, большой '
              'каталог моделей. Некоторые возможности моделей '
              'приложение уточняет уже при первом запросе.',
        ),
        const SizedBox(height: 18),
        _body(
          p,
          'Деньги списываются с баланса выбранного сервиса за каждый '
          'ответ; цена видна под ответом.',
        ),
      ],
    );
  }

  Widget _connectStep(Palette p) {
    final error = _selectedError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _title(p, 'Подключение ${_provider.label}'),
        const SizedBox(height: 10),
        _body(
          p,
          'Откроется браузер: зарегистрируйтесь или войдите в '
          '${_provider.label} и подтвердите доступ. Приложение '
          'вернётся сюда само, копировать ничего не нужно.',
        ),
        const SizedBox(height: 22),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: p.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _stepLine(p, '1', 'Нажмите «Подключить ${_provider.label}»'),
              _stepLine(p, '2', 'Войдите в открывшемся браузере'),
              _stepLine(p, '3', 'Вернитесь в GenTech — всё готово'),
            ],
          ),
        ),
        if (_selectedAuthenticating) ...[
          const SizedBox(height: 20),
          Row(
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: p.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _body(
                  p,
                  'Ждём подтверждение в браузере. Если вкладка уже '
                  'сказала «Вход выполнен» — вернитесь в приложение.',
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const ValueKey<String>('onboarding_cancel_connect'),
            onPressed: _cancelConnect,
            child: const Text('Отменить ожидание'),
          ),
        ],
        if (error != null && error.isNotEmpty) ...[
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: p.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.border),
            ),
            child: Text(
              error,
              style: TextStyle(fontSize: 14.5, color: p.text, height: 1.4),
            ),
          ),
        ],
        const SizedBox(height: 24),
        Text(
          'Цена видна под ответом, а ключ хранится только на телефоне.',
          style: TextStyle(
            fontSize: 13.5,
            color: p.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        TextButton(
          key: const ValueKey<String>('onboarding_manual_key'),
          onPressed: _selectedAuthenticating
              ? null
              : () => _manualKeyDialog(p),
          child: const Text('У меня уже есть ключ'),
        ),
      ],
    );
  }

  Widget _stepLine(Palette p, String number, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: p.accent.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Text(
              number,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: p.accent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 15, color: p.text),
            ),
          ),
        ],
      ),
    );
  }

  Widget _readyStep(Palette p) {
    final modelName = _recommendedModelName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: p.accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Icon(Icons.check_rounded, color: p.accent, size: 34),
        ),
        const SizedBox(height: 22),
        _title(p, 'Готово'),
        const SizedBox(height: 10),
        _body(p, '${_provider.label} подключён. Можно задавать вопросы, '
            'исследовать темы и создавать документы.'),
        const SizedBox(height: 22),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: p.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: p.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Рекомендуемая модель',
                style: TextStyle(fontSize: 13, color: p.muted),
              ),
              const SizedBox(height: 6),
              Text(
                modelName.isEmpty ? 'Выберется в чате' : modelName,
                key: const ValueKey<String>('onboarding_ready_model'),
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
              const SizedBox(height: 6),
              _body(
                p,
                'Сменить модель можно в шапке чата; цена ответа будет '
                'видна под каждым ответом.',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Диалог ручного ключа: контроллер принадлежит состоянию диалога
/// и диспоузится вместе с ним после анимации закрытия (heal1 #1105:
/// dispose сразу после pop ронял дерево «used after being disposed»).
class _ManualKeyDialog extends StatefulWidget {
  final OnboardingProvider provider;

  const _ManualKeyDialog({required this.provider});

  @override
  State<_ManualKeyDialog> createState() => _ManualKeyDialogState();
}

class _ManualKeyDialogState extends State<_ManualKeyDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Ключ ${widget.provider.label}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Вставьте ключ из личного кабинета сервиса. '
            'Он сохранится только на этом телефоне.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey<String>('onboarding_manual_key_field'),
            controller: _controller,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(hintText: 'Ключ'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey<String>('onboarding_manual_key_submit'),
          onPressed: () =>
              Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('Подключить'),
        ),
      ],
    );
  }
}
