// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../core/auth/polza_auth_service.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../theme.dart';
import 'connection_models_panel.dart';

/// Карточка аккаунта Polza AI (OAuth 2.0 PKCE) — первая секция настроек.
///
/// L10-oauth-account-metrics: отдельный заголовок «POLZA AI» над карточкой,
/// бейдж «OAuth 2.0 PKCE» и плитки «Статус»/«Ключ» удалены. Имя провайдера
/// живёт внутри карточки. Показываются только «Баланс» и «Лимит»:
/// до входа — «Войдите», при неизвестных данных — «Недоступно».
///
/// До входа: кнопка «Войти через Polza» (системный браузер + локальный
/// loopback-перехват редиректа), состояние ожидания и ручной ввод
/// кода/ключа. После входа: email, баланс и лимит с обновлением,
/// «Пополнить» и «Выйти». Маскированный ключ в UI не выводится.
///
/// Панель «Загрузить модели» рендерится снаружи, сразу под карточкой.
class PolzaAuthSection extends StatefulWidget {
  const PolzaAuthSection({super.key});

  @override
  State<PolzaAuthSection> createState() => _PolzaAuthSectionState();

  static const Color _ok = Color(0xFF2E7D32);
  static const Color _bad = Color(0xFFB3261E);
}

class _PolzaAuthSectionState extends State<PolzaAuthSection> {
  /// A6-oauth-live-refresh: каталог моделей обновляется значком обновления
  /// вместе с балансом/лимитом — нужен локальный флаг, чтобы спиннер
  /// показывался, пока идёт ЛЮБАЯ из двух параллельных операций.
  bool _refreshingCatalog = false;

  static const String _signInValue = 'Войдите';
  static const String _unavailableValue = 'Недоступно';

  @override
  void initState() {
    super.initState();
    // A6-oauth-live-refresh: при открытии экрана настроек карточка
    // аутентифицированного аккаунта сразу обновляет баланс, лимиты
    // и профиль — без ожидания ручного нажатия.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (polzaAuth.isAuthenticated && !polzaAuth.isLoadingBalance) {
        unawaited(polzaAuth.refreshAccountStatus());
      }
    });
  }

  Future<void> _manualCodeDialog(BuildContext context) async {
    final controller = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Завершение входа Polza AI'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Если браузер не вернул вас автоматически, вставьте код '
              'авторизации либо API-ключ Polza AI:',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Код авторизации или ключ',
                hintText: 'pza_...',
              ),
            ),
          ],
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
      await polzaAuth.completeWithCodeOrKey(submitted);
    }
  }

  Future<void> _confirmLogout(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Выйти из Polza AI?'),
        content: const Text(
          'Токен доступа будет удалён с устройства. Войти снова можно '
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
    if (ok == true) await polzaAuth.logout();
  }

  /// A6-oauth-live-refresh: значок обновления дергает И баланс/лимит
  /// (refreshAccountStatus: GET /v2/balance + GET /v1/key + userinfo),
  /// И каталог моделей (providerCatalog.sync(force: true) — с фиксом
  /// дедупликации это гарантированный сетевой запрос).
  Future<void> _refreshAll() async {
    if (polzaAuth.isLoadingBalance || _refreshingCatalog) return;
    setState(() => _refreshingCatalog = true);
    try {
      await Future.wait<void>(<Future<void>>[
        polzaAuth.refreshAccountStatus(),
        providerCatalog.sync(
          CatalogConnection(
            id: 'polza',
            baseUrl: PolzaAuthService.polzaBaseUrl,
            apiKey: polzaAuth.accessToken,
          ),
          force: true,
        ),
      ]);
    } catch (_) {
      // Ошибки уже отражаются в карточке аккаунта и панели моделей.
    } finally {
      if (mounted) setState(() => _refreshingCatalog = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[polzaAuth, settings]),
        builder: (context, _) {
          final p = settings.palette;
          final authed = polzaAuth.isAuthenticated;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                key: const ValueKey<String>('polza_auth_card'),
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(
                  // L70: новый компактный стиль — тёплый графит с
                  // медной рамкой, без прежних серых плиток внутри.
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [p.card, p.surface],
                  ),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: p.accent.withValues(alpha: authed ? 0.65 : 0.35),
                    width: authed ? 1.4 : 1.0,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    authed
                        ? _buildAuthed(context, p)
                        : _buildUnsigned(context, p),
                  ],
                ),
              ),
              if (authed) ...[
                const SizedBox(height: 8),
                ConnectionModelsPanel(
                  key: const ValueKey<String>('polza_models_panel'),
                  connectionId: 'polza',
                  baseUrl: PolzaAuthService.polzaBaseUrl,
                  apiKey: polzaAuth.accessToken,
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

  String _money(double value, String currency) {
    final sym = switch (currency) {
      'RUB' => '₽',
      'USD' => r'$',
      'EUR' => '€',
      'CNY' => '¥',
      _ => currency,
    };
    return '${value.toStringAsFixed(2)} $sym';
  }

  Widget _buildUnsigned(BuildContext context, Palette p) {
    final busy = polzaAuth.isAuthenticating;
    final err = polzaAuth.errorMessage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _iconBox(p, Icons.bolt_rounded, p.accent),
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
                        'Polza AI',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: p.text,
                        ),
                      ),
                      _badge('Не подключено', p.muted),
                    ],
                  ),
                  const SizedBox(height: 3),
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
              color: PolzaAuthSection._bad.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: PolzaAuthSection._bad.withValues(alpha: 0.35),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  size: 18,
                  color: PolzaAuthSection._bad,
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
                      if (polzaAuth.canRetryError) ...[
                        const SizedBox(height: 6),
                        OutlinedButton.icon(
                          key: const ValueKey<String>(
                            'polza_auth_retry_button',
                          ),
                          onPressed: polzaAuth.retryAuthFlow,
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
              key: const ValueKey<String>('polza_login_button'),
              onPressed: polzaAuth.startOAuthPkceFlow,
              icon: const Icon(Icons.login_rounded, size: 19),
              label: const Text(
                'Войти через Polza',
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
                onPressed: polzaAuth.cancelAuthFlow,
                child: const Text('Отмена'),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildAuthed(BuildContext context, Palette p) {
    final acc = polzaAuth.account;
    final rawCurrency = acc?.currency.trim() ?? '';
    final currency = rawCurrency.isEmpty ? 'RUB' : rawCurrency;
    final email = acc?.email.trim() ?? '';
    final balance = acc?.balance;
    final limit = acc?.creditLimit;
    final limitRemaining = acc?.limitRemaining;
    final isPolzaActive =
        settings.baseUrl.trim() == PolzaAuthService.polzaBaseUrl &&
            settings.apiKey.trim() == polzaAuth.accessToken.trim();

    final busy = polzaAuth.isLoadingBalance || _refreshingCatalog;

    final String balanceText;
    if (balance == null) {
      balanceText = _unavailableValue;
    } else {
      balanceText = _money(balance, currency);
    }

    String limitText = _unavailableValue;
    double? limitProgress;
    if (limit != null) {
      if (limitRemaining != null) {
        limitText = 'Осталось ${_money(limitRemaining, currency)} '
            'из ${_money(limit, currency)}';
        if (limit > 0) {
          final used =
              (limit - limitRemaining).clamp(0.0, limit).toDouble();
          limitProgress = (used / limit).clamp(0.0, 1.0).toDouble();
        }
      } else {
        limitText = _money(limit, currency);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _iconBox(p, Icons.verified_user_rounded, PolzaAuthSection._ok),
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
                        'Polza AI',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: p.text,
                        ),
                      ),
                      _badge('Подключено', PolzaAuthSection._ok),
                    ],
                  ),
                  const SizedBox(height: 3),
                  // L10-oauth-account-metrics: только email/имя профиля.
                  // Маскированная копия ключа больше не выводится.
                  Text(
                    email.isNotEmpty ? email : 'Аккаунт подключён',
                    softWrap: true,
                    style: TextStyle(
                      fontSize: 12,
                      color: p.muted,
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            // A6-oauth-live-refresh: во время запроса вместо Icons.refresh
            // — спиннер; по нажатию обновляются баланс/лимит И каталог.
            IconButton(
              tooltip: 'Обновить баланс, лимит и модели',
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
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _infoBox(p, 'Баланс', balanceText)),
            const SizedBox(width: 10),
            Expanded(
              child: _infoBox(
                p,
                'Лимит',
                limitText,
                progress: limitProgress,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (!isPolzaActive)
              FilledButton.icon(
                onPressed: polzaAuth.applyToSettings,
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
            OutlinedButton.icon(
              onPressed: () => launchUrl(
                Uri.parse(PolzaAuthService.polzaBillingUrl),
                mode: LaunchMode.externalApplication,
              ),
              icon: const Icon(
                Icons.account_balance_wallet_outlined,
                size: 18,
              ),
              label: const Text('Пополнить'),
              style: OutlinedButton.styleFrom(
                foregroundColor: p.accent,
                side: BorderSide(color: p.accent.withValues(alpha: 0.55)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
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

  Widget _infoBox(
    Palette p,
    String label,
    String value, {
    double? progress,
  }) {
    // L70: баланс и лимит на виду крупно, без серых плиток-боксов.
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
        if (progress != null) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 4,
              color: p.accent,
              backgroundColor: p.border,
            ),
          ),
        ],
      ],
    );
  }

}
