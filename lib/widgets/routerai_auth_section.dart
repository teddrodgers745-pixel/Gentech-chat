// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/auth/routerai_auth_service.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../theme.dart';
import 'connection_models_panel.dart';

/// Карточка аккаунта RouterAI (OAuth 2.0 PKCE) — вторая секция настроек,
/// размещается ниже карточки Polza AI.
///
/// L9-settings-sections: карточке предшествует заголовок секции
/// (uppercase-имя провайдера + разделительная линия). Карточка больше
/// не выглядит бедной: и до входа показываются имя провайдера, бейдж
/// статуса («Не подключено»), информационный ряд «Статус / Ключ» и
/// действия; после входа — бейдж «Подключено», информационный ряд
/// «Статус сессии / Ключ» и действия (вход/выход, обновление).
///
/// До входа: кнопка «Войти через RouterAI» (системный браузер и локальный
/// loopback-перехват редиректа), состояние ожидания и ручной ввод кода
/// или ключа. После входа: статус, маскированный ключ (sk-...), значок
/// обновления сессии/каталога и выход.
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

  @override
  void initState() {
    super.initState();
    // A6-oauth-live-refresh: при открытии экрана настроек карточка
    // аутентифицированного аккаунта сразу обновляет данные сессии.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (routerAiAuth.isAuthenticated && !routerAiAuth.isLoadingBalance) {
        unawaited(routerAiAuth.refreshAccountStatus());
      }
    });
  }

  /// L9-settings-sections: заголовок секции подключения — uppercase
  /// имя провайдера с иконкой и тонкой линией до края. Даёт визуальную
  /// иерархию при прокрутке: секции Polza и RouterAI не сливаются.
  /// L9-settings-sections-heal1: ключ по требованию живого теста
  /// L9-T-SECTIONS (settings_section_header_routerai).
  Widget _sectionHeader(Palette p) {
    return Padding(
      key: const ValueKey<String>('settings_section_header_routerai'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.hub_outlined, size: 15, color: p.accent),
          const SizedBox(width: 6),
          const Text(
            'ROUTERAI',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(child: Container(height: 1, color: p.divider)),
        ],
      ),
    );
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
  /// (refreshAccountStatus — реальный сетевой запрос подтверждения
  /// сессии), И каталог моделей (providerCatalog.sync(force: true) —
  /// с фиксом дедупликации это гарантированный сетевой запрос).
  Future<void> _refreshAll() async {
    if (routerAiAuth.isLoadingBalance || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      await Future.wait<void>(<Future<void>>[
        routerAiAuth.refreshAccountStatus(),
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

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[routerAiAuth, settings]),
        builder: (context, _) {
          final p = settings.palette;
          final authed = routerAiAuth.isAuthenticated;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sectionHeader(p),
              Container(
                key: const ValueKey<String>('routerai_auth_card'),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: authed ? p.accent.withValues(alpha: 0.55) : p.border,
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
              // Панель «Загрузить модели» рендерится СНАРУЖИ карточки,
              // сразу под ней, и только после успешного OAuth-входа.
              if (authed) ...[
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
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(icon, color: color, size: 23),
    );
  }

  Widget _badge(String text, Color color, Palette p) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        softWrap: true,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  /// L9-settings-sections: информационный бокс, как в карточке Polza —
  /// маленький контейнер «метка + значение» для статуса и ключа.
  Widget _infoBox(Palette p, String label, String value) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: p.bg.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            softWrap: true,
            style: TextStyle(fontSize: 11.5, color: p.muted),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            softWrap: true,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: p.text,
              height: 1.25,
            ),
          ),
        ],
      ),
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
                      // L9-settings-sections: статус всегда виден —
                      // карточка не превращается в пустой блок.
                      _badge('Не подключено', p.muted, p),
                      _badge('OAuth 2.0 PKCE', p.accent, p),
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
        // L9-settings-sections: до входа карточка показывает
        // информационный ряд (статус + ключ), как authed-состояние.
        // L9-settings-sections-heal1 (лог CI run 48165705815, шаг 10
        // Run tests, L9-T-OAUTH-CARD строка 116: «Found 2 widgets with
        // text "Не подключено"»): бейдж И значение инфобокса дублировали
        // одну и ту же строку, тест требует РОВНО одну. Бейдж остаётся
        // (тест: «бейдж статуса должен быть виден и до входа»), значение
        // инфобокса переформулировано — уникальный текст без дублей.
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _infoBox(p, 'Статус', 'Ожидает входа')),
            const SizedBox(width: 10),
            Expanded(child: _infoBox(p, 'Ключ', 'Не задан')),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          'После входа здесь появится статус сессии, ключ и панель '
          'загрузки моделей каталога RouterAI.',
          softWrap: true,
          style: TextStyle(
            fontSize: 12,
            color: p.muted,
            height: 1.3,
          ),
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
                foregroundColor: Colors.white,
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

  Widget _buildAuthed(BuildContext context, Palette p) {
    // R-AUTH-1-switch: признак «активно в чате» берётся из effectiveConfig()
    // — фактического маршрута запросов. При двух живых сессиях выбор
    // провайдера определяется settings.baseUrl (см. effectiveConfig),
    // поэтому бейдж и кнопка «Использовать в чате» обязаны отражать именно
    // его, а не сырые настройки.
    final isActive = effectiveConfig().baseUrl.trim() ==
        RouterAiAuthService.routeraiBaseUrl;
    final busy = routerAiAuth.isLoadingBalance || _refreshing;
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
                      _badge('Подключено', RouterAiAuthSection._ok, p),
                      // R-AUTH-1-switch: бейдж показывает, что запросы
                      // фактически уходят через RouterAI.
                      if (isActive)
                        _badge('Активно в чате', RouterAiAuthSection._ok, p),
                    ],
                  ),
                ],
              ),
            ),
            // A6-oauth-live-refresh: во время запроса вместо Icons.refresh
            // — спиннер; по нажатию обновляются сессия И каталог моделей.
            IconButton(
              tooltip: 'Обновить сессию и модели',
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
        // L9-settings-sections: после входа карточка показывает
        // полноценный информационный ряд (статус сессии + ключ) —
        // не только текстовую строку.
        const SizedBox(height: 14),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _infoBox(p, 'Статус сессии', 'Активна')),
            const SizedBox(width: 10),
            // Маскированный ключ переносится целиком, без обрезки.
            Expanded(child: _infoBox(p, 'Ключ', routerAiAuth.maskedToken)),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (!isActive)
              FilledButton.tonalIcon(
                onPressed: routerAiAuth.applyToSettings,
                icon: const Icon(Icons.check_circle_outline, size: 18),
                label: const Text('Использовать в чате'),
              ),
            OutlinedButton.icon(
              onPressed: () => _confirmLogout(context),
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: const Text('Выйти'),
            ),
          ],
        ),
      ],
    );
  }
}
