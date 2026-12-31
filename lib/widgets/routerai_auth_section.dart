// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/auth/routerai_auth_service.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../core/security/endpoint_policy.dart';
import '../theme.dart';
import 'connection_models_panel.dart';

/// Карточка аккаунта RouterAI (OAuth 2.0 PKCE) — вторая секция настроек,
/// размещается ниже карточки Polza AI.
///
/// L10-oauth-account-metrics: отдельный заголовок «ROUTERAI» над карточкой,
/// бейдж «OAuth 2.0 PKCE» и плитки «Статус»/«Ключ» удалены. Имя провайдера
/// живёт внутри карточки.
///
/// L11-routerai-balance: после входа «Баланс» и «Лимит» показывают реальные
/// значения, полученные по ключу подключения: `GET /credits` (рубли) и
/// `GET /key` (лимит ключа, `limit=0` — «без лимита»). При ошибке сети или
/// 401 — честное «Недоступно» (не ноль).
///
/// До входа: кнопка «Войти через RouterAI» (системный браузер и локальный
/// loopback-перехват редиректа), состояние ожидания и ручной ввод кода
/// или ключа. После входа: значок обновления данных/каталога и выход.
/// Панель «Загрузить модели» рендерится снаружи, сразу под карточкой.
class RouterAiAuthSection extends StatefulWidget {
  const RouterAiAuthSection({super.key});

  @override
  State<RouterAiAuthSection> createState() => _RouterAiAuthSectionState();

  static const Color _ok = Color(0xFF2E7D32);
  static const Color _bad = Color(0xFFB3261E);
}

class _RouterAiAuthSectionState extends State<RouterAiAuthSection> {
  /// A6-oauth-live-refresh: каталог моделей обновляется значком обновления
  /// вместе с данными аккаунта — локальный флаг держит спиннер, пока
  /// идёт ЛЮБАЯ из двух параллельных операций.
  bool _refreshing = false;

  static const String _signInValue = 'Войдите';
  static const String _unavailableValue = 'Недоступно';
  static const String _noLimitValue = 'без лимита';

  @override
  void initState() {
    super.initState();
    // A6-oauth-live-refresh + L11-routerai-balance: при открытии экрана
    // настроек карточка аутентифицированного аккаунта сразу обновляет
    // данные сессии (баланс, лимит и метку аккаунта).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (routerAiAuth.isLoadingBalance) return;
      if (routerAiAuth.isAuthenticated) {
        unawaited(routerAiAuth.refreshAccountStatus());
      } else if (_manualRouterKey().isNotEmpty) {
        // L13: генерации идут ручным ключом — баланс запрашиваем им же.
        unawaited(routerAiAuth.refreshAccountStatus(
          apiKeyOverride: _manualRouterKey(),
        ));
      }
    });
  }

  /// L13: ручной ключ RouterAI из настроек/активного пресета — тот же
  /// источник, что у генераций (effectiveConfig/keyForProvider).
  /// Карточка раньше знала только OAuth-сессию и показывала
  /// «Не подключено»/«Войдите» при рабочем ключе.
  static String _manualRouterKey() {
    bool isRouter(String url) => EndpointPolicy.isRouterAiUrl(url);
    final pr = presets.active;
    if (pr != null && isRouter(pr.baseUrl) && pr.apiKey.trim().isNotEmpty) {
      return pr.apiKey.trim();
    }
    if (isRouter(settings.baseUrl) && settings.apiKey.trim().isNotEmpty) {
      return settings.apiKey.trim();
    }
    return '';
  }

  Future<void> _manualCodeDialog(BuildContext context) async {
    final controller = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Завершение входа RouterAI'),
        content: TextField(
          controller: controller,
          autofocus: true,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Код авторизации или ключ',
            hintText: 'sk-...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Подключить'),
          ),
        ],
      ),
    );
    if (submitted != null && submitted.isNotEmpty) {
      await routerAiAuth.completeWithCodeOrKey(submitted);
    }
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Выйти из RouterAI?'),
        content: const Text(
          'Ключ доступа будет удалён с устройства. Войти снова можно '
          'в любой момент одной кнопкой.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Выйти'),
          ),
        ],
      ),
    );
    if (ok == true) await routerAiAuth.logout();
  }

  /// A6-oauth-live-refresh: значок обновления дергает И данные аккаунта
  /// (refreshAccountStatus — /credits, /key и проверка сессии), И каталог
  /// моделей (providerCatalog.sync(force: true) — с фиксом дедупликации
  /// это гарантированный сетевой запрос).
  Future<void> _refreshAll() async {
    if (routerAiAuth.isLoadingBalance || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      await Future.wait<void>(<Future<void>>[
        routerAiAuth.refreshAccountStatus(
          apiKeyOverride:
              routerAiAuth.isAuthenticated ? null : _manualRouterKey(),
        ),
        providerCatalog.sync(
          CatalogConnection(
            id: 'routerai',
            baseUrl: RouterAiAuthService.routeraiBaseUrl,
            apiKey: routerAiAuth.accessToken,
          ),
          force: true,
        ),
      ]);
    } catch (_) {
      // Ошибки уже отражаются в карточке аккаунта и панели моделей.
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  /// Денежный формат приложения: два знака после точки и знак рубля.
  static String _formatRub(double value) {
    final safe = value == 0 ? 0.0 : value;
    return '${safe.toStringAsFixed(2)} ₽';
  }

  static String _balanceText(RouterAiAccountInfo? acc) {
    final balance = acc?.balance;
    if (balance == null || !balance.isFinite) return _unavailableValue;
    return _formatRub(balance);
  }

  static String _limitText(RouterAiAccountInfo? acc) {
    final limit = acc?.creditLimit;
    if (limit == null || !limit.isFinite) return _unavailableValue;

    // limit=0 по документации RouterAI — лимит не установлен.
    if (limit <= 0) return _noLimitValue;

    final limitText = _formatRub(limit);
    final remaining = acc?.remainingLimit;
    if (remaining == null || !remaining.isFinite) return limitText;
    final safeRemaining = remaining < 0 ? 0.0 : remaining;
    return 'Осталось ${_formatRub(safeRemaining)} из $limitText';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[routerAiAuth, settings]),
        builder: (context, _) {
          final p = settings.palette;
          final authed = routerAiAuth.isAuthenticated;
          final manualKey = authed ? '' : _manualRouterKey();
          final connected = authed || manualKey.isNotEmpty;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                key: const ValueKey<String>('routerai_auth_card'),
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [p.card, p.surface],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: p.accent.withValues(alpha: connected ? 0.65 : 0.35),
                    width: authed ? 1.4 : 1.0,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    connected
                        ? _buildAuthed(context, p, manualKey: manualKey)
                        : _buildUnsigned(context, p),
                  ],
                ),
              ),
              // Панель «Загрузить модели» рендерится СНАРУЖИ карточки,
              // сразу под ней, и только после успешного OAuth-входа.
              if (connected) ...[
                const SizedBox(height: 8),
                ConnectionModelsPanel(
                  key: const ValueKey<String>('routerai_models_panel'),
                  connectionId: 'routerai',
                  baseUrl: RouterAiAuthService.routeraiBaseUrl,
                  apiKey: routerAiAuth.accessToken,
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _iconBox(Palette p, IconData icon, Color color) {
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        shape: BoxShape.circle,
        border: Border.all(color: p.accent.withValues(alpha: 0.45)),
      ),
      child: Icon(icon, color: color, size: 20),
    );
  }

  Widget _badge(String text, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          text,
          softWrap: true,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ],
    );
  }

  /// Баланс/лимит крупно на виду, без серых плиток (L70).
  Widget _infoBox(Palette p, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          softWrap: true,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
            color: p.accent,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          softWrap: true,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: p.text,
            height: 1.2,
          ),
        ),
      ],
    );
  }

  Widget _buildUnsigned(BuildContext context, Palette p) {
    final busy = routerAiAuth.isAuthenticating;
    final err = routerAiAuth.errorMessage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _iconBox(p, Icons.hub_outlined, p.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'RouterAI',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: p.text,
                        ),
                      ),
                      _badge('Не подключено', p.muted),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Вход в один клик без ручного копирования ключей',
                    softWrap: true,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: p.muted,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        // L10-oauth-account-metrics: до входа — только «Баланс» и «Лимит»
        // со значением «Войдите» (без плиток статуса и ключа).
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _infoBox(p, 'Баланс', _signInValue)),
            const SizedBox(width: 10),
            Expanded(child: _infoBox(p, 'Лимит', _signInValue)),
          ],
        ),
        if (err != null && err.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: RouterAiAuthSection._bad.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: RouterAiAuthSection._bad.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 18,
                  color: RouterAiAuthSection._bad,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        err,
                        softWrap: true,
                        style: TextStyle(fontSize: 12.5, color: p.text),
                      ),
                      if (routerAiAuth.canRetryError) ...[
                        const SizedBox(height: 6),
                        OutlinedButton.icon(
                          key: const ValueKey<String>(
                            'routerai_auth_retry_button',
                          ),
                          onPressed: routerAiAuth.retryAuthFlow,
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Повторить'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        if (!busy)
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey<String>('routerai_login_button'),
              onPressed: routerAiAuth.startOAuthPkceFlow,
              icon: const Icon(Icons.login_rounded, size: 19),
              label: const Text(
                'Войти через RouterAI',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: p.accent,
                foregroundColor: const Color(0xFF25180F),
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          )
        else ...[
          Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: p.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Ожидание подтверждения входа в браузере…',
                  softWrap: true,
                  style: TextStyle(fontSize: 13, color: p.text),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _manualCodeDialog(context),
                icon: const Icon(Icons.key_rounded, size: 17),
                label: const Text('Ввести код / ключ'),
              ),
              TextButton(
                onPressed: routerAiAuth.cancelAuthFlow,
                child: const Text('Отмена'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildAuthed(BuildContext context, Palette p,
      {String manualKey = ''}) {
    // R-AUTH-1-switch: признак «активно в чате» берётся из effectiveConfig()
    // — фактического маршрута запросов. При двух живых сессиях выбор
    // провайдера определяется settings.baseUrl (см. effectiveConfig),
    // поэтому бейдж и кнопка «Использовать в чате» обязаны отражать именно
    // его, а не сырые настройки.
    final isActive = effectiveConfig().baseUrl.trim() ==
        RouterAiAuthService.routeraiBaseUrl;
    final busy = routerAiAuth.isLoadingBalance || _refreshing;
    final acc = routerAiAuth.account;
    final balanceText = _balanceText(acc);
    final limitText = _limitText(acc);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _iconBox(
              p,
              Icons.verified_user_rounded,
              RouterAiAuthSection._ok,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'RouterAI',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: p.text,
                        ),
                      ),
                      _badge(
                        manualKey.isNotEmpty
                            ? 'Подключено · ключ вручную'
                            : 'Подключено',
                        RouterAiAuthSection._ok,
                      ),
                      // R-AUTH-1-switch: бейдж показывает, что запросы
                      // фактически уходят через RouterAI.
                      if (isActive)
                        _badge('Активно в чате', RouterAiAuthSection._ok),
                    ],
                  ),
                ],
              ),
            ),
            // A6-oauth-live-refresh: во время запроса вместо Icons.refresh
            // — спиннер; по нажатию обновляются сессия И каталог моделей.
            IconButton(
              tooltip: 'Обновить данные аккаунта и модели',
              onPressed: busy ? null : () => unawaited(_refreshAll()),
              icon: busy
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: p.accent,
                      ),
                    )
                  : Icon(Icons.refresh_rounded, color: p.accent),
            ),
          ],
        ),
        // L11-routerai-balance: реальные значения из /credits и /key.
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _infoBox(p, 'Баланс', balanceText)),
            const SizedBox(width: 10),
            Expanded(child: _infoBox(p, 'Лимит', limitText)),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (!isActive && manualKey.isEmpty)
              FilledButton.icon(
                onPressed: routerAiAuth.applyToSettings,
                icon: const Icon(Icons.check_circle_outline, size: 18),
                label: const Text('Использовать в чате'),
                style: FilledButton.styleFrom(
                  backgroundColor: p.accent,
                  foregroundColor: const Color(0xFF25180F),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            if (manualKey.isEmpty)
              OutlinedButton.icon(
              onPressed: () => _confirmLogout(context),
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: const Text('Выйти'),
              style: OutlinedButton.styleFrom(
                foregroundColor: p.muted,
                side: BorderSide(color: p.border),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
