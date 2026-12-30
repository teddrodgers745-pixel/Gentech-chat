// Copyright (c) 2026 Minkail. All rights reserved.

// L67-first-launch: чистая логика первого запуска.
//
// Онбординг показывается только когда нет ни одного подключённого
// провайдера и пользователь ещё не проходил/не пропускал настройку.
// Подключением считается любой реально настроенный источник ключа:
// OAuth-сессия Polza, OAuth-сессия RouterAI, ручное подключение из
// настроек (адрес + ключ) либо пресет с адресом и ключом. Существующий
// пользователь с подключением онбординга не видит, его настройки
// здесь не читаются на запись и не сбрасываются.
//
// Рекомендуемая модель после подключения берётся из каталога самого
// подключения теми же причинами рекомендации, что экран каталога
// (#1094): никаких выдуманных моделей и рейтингов. Если каталог ещё
// не догрузился, честно показываем текущую модель приложения
// человеческим именем, а не обещаем несуществующую запись.

import '../../app_state.dart';
import '../../core/auth/polza_auth_service.dart';
import '../../core/auth/routerai_auth_service.dart';
import '../../core/catalog/catalog_entry.dart';
import '../../core/catalog/model_catalog_browse.dart';
import '../../core/models/model_identity.dart';

/// Агрегатор, который новичок выбирает на онбординге. Оба остаются
/// равноправными; Polza показывается первой как рекомендуемая
/// (форму провайдера Tedd не выбирал, это только порядок карточек).
enum OnboardingProvider {
  polza('Polza AI', 'polza'),
  routerAi('RouterAI', 'routerai');

  const OnboardingProvider(this.label, this.connectionId);

  /// Человеческое имя сервиса для экрана.
  final String label;

  /// Id подключения в каталоге моделей ('polza' / 'routerai').
  final String connectionId;
}

/// Есть ли хоть одно подключённое подключение. Чистая функция:
/// источники передаются явно, чтобы тесты не зависели от синглтонов.
bool hasAnyConnection({
  required bool polzaAuthenticated,
  required bool routerAiAuthenticated,
  required String settingsBaseUrl,
  required String settingsApiKey,
  required Iterable<({String baseUrl, String apiKey})> presets,
}) {
  if (polzaAuthenticated || routerAiAuthenticated) return true;
  if (settingsBaseUrl.trim().isNotEmpty &&
      settingsApiKey.trim().isNotEmpty) {
    return true;
  }
  for (final preset in presets) {
    if (preset.baseUrl.trim().isNotEmpty &&
        preset.apiKey.trim().isNotEmpty) {
      return true;
    }
  }
  return false;
}

/// Показывать ли онбординг: только без подключения и только пока
/// пользователь не прошёл настройку и не нажал «Позже».
bool shouldShowOnboarding({
  required bool hasConnection,
  required bool onboardingDone,
}) =>
    !hasConnection && !onboardingDone;

/// Живая проверка подключения по текущему состоянию приложения.
/// Только чтение: ничего не записывает и не сбрасывает.
bool liveHasConnection() => hasAnyConnection(
      polzaAuthenticated: polzaAuth.isAuthenticated,
      routerAiAuthenticated: routerAiAuth.isAuthenticated,
      settingsBaseUrl: settings.baseUrl,
      settingsApiKey: settings.apiKey,
      presets: <({String baseUrl, String apiKey})>[
        for (final preset in presets.items)
          (baseUrl: preset.baseUrl, apiKey: preset.apiKey),
      ],
    );

/// Рекомендуемая текстовая модель из записей каталога подключения:
/// та же оценка причин, что на экране каталога (#1094), служебные и
/// медиа-модели не рекомендуются как стартовая. null — каталог пуст
/// или в нём нет текстовой модели: вызывающий честно покажет текущую
/// модель приложения вместо выдуманной рекомендации.
CatalogEntry? recommendedCatalogEntry(Iterable<CatalogEntry> entries) {
  CatalogEntry? best;
  var bestScore = -1;
  for (final entry in entries) {
    if (entry.id.trim().isEmpty) continue;
    if (isOtherModel(entry)) continue;
    final facts = modelFacts(entry);
    // Стартовая модель — текстовая; тип, который каталог не заявил,
    // не выдаём за текстовый молча (isOtherModel такие уже отсекает,
    // но явная проверка честнее).
    if (facts.category != 'text') continue;
    final item = CatalogBrowseItem(
      entry: entry,
      identity: ModelIdentity(
        connectionId: entry.connectionId,
        providerId: '',
        modelId: entry.id,
      ),
      providerLabel: '',
    );
    final score = recommendationOf(item).score;
    if (score > bestScore) {
      best = entry;
      bestScore = score;
    }
  }
  return best;
}

/// Человеческое имя рекомендуемой модели для экрана готовности.
/// Каталог ещё пуст — имя текущей модели приложения (её id
/// форматируется тем же formatModelId каталога); модели нет вовсе —
/// пустая строка, экран честно скажет, что модель выберется в чате.
String recommendedModelHumanName({
  required Iterable<CatalogEntry> entries,
  required String currentModelId,
}) {
  final recommended = recommendedCatalogEntry(entries);
  if (recommended != null) return humanModelName(recommended);
  final current = currentModelId.trim();
  if (current.isEmpty) return '';
  return formatModelId(current);
}
