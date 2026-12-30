// Copyright (c) 2026 Minkail. All rights reserved.

// L66-header: пилюля активной модели в шапке чата.
//
// Раньше в шапке показывался технический id модели моноширинным
// шрифтом (например, 'openai/gpt-5.2-chat-latest'). Теперь —
// человеческое имя из каталога подключения (#1094, humanModelName)
// и короткий провайдер маршрута: «GPT 5.2 Chat · Polza». Если записи
// каталога в кэше ещё нет (офлайн/первый запуск), имя честно
// форматируется из самого id тем же formatModelId каталога —
// технический id в запрос уходит как раньше, меняется только
// отображение. Тап открывает быстрый выбор, как раньше
// (_openQuickAccess в chat_screen). Длинное имя и длинный провайдер
// уходят в ellipsis и шапку не ломают.

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/catalog/catalog_entry.dart';
import '../core/catalog/model_catalog_browse.dart';
import '../core/catalog/provider_catalog_service.dart';
import '../core/models/model_id_normalizer.dart';
import '../theme.dart';

/// Подпись пилюли: человеческое имя модели и короткий провайдер.
/// [provider] пустой — провайдера не показываем (модель не выбрана
/// или маршрут без известного провайдера).
class ModelHeaderLabel {
  final String name;
  final String provider;

  const ModelHeaderLabel({required this.name, required this.provider});
}

/// Короткая подпись провайдера для шапки. Известные агрегаторы —
/// коротко ('Polza', не 'Polza AI'); сторонний маршрут — его хост
/// как есть; 'custom' без хоста не показываем.
String shortProviderLabel(String providerId) {
  final id = providerId.trim();
  return switch (id.toLowerCase()) {
    'polza' => 'Polza',
    'routerai' => 'RouterAI',
    'openrouter' => 'OpenRouter',
    'custom' || '' => '',
    _ => id,
  };
}

/// Человеческое имя активной модели: запись каталога подключения
/// важнее форматирования id; без записи — formatModelId того же
/// каталога (#1094). Пустой id — «Быстрый доступ», как раньше.
ModelHeaderLabel modelHeaderLabel({
  required String modelId,
  required String providerId,
  CatalogEntry? entry,
}) {
  final id = modelId.trim();
  if (id.isEmpty) {
    return const ModelHeaderLabel(name: 'Быстрый доступ', provider: '');
  }
  final name = entry != null ? humanModelName(entry) : formatModelId(id);
  return ModelHeaderLabel(
    name: name.trim().isEmpty ? id : name,
    provider: shortProviderLabel(providerId),
  );
}

/// Запись каталога активной модели из кэша её подключения (без сети).
/// Совпадение — точный id либо нормализованный, как в
/// ProviderCatalogService.lookup; чужие подключения не читаются.
CatalogEntry? cachedCatalogEntryFor(String connectionId, String modelId) {
  final id = modelId.trim();
  if (id.isEmpty) return null;
  final norm = ModelIdNormalizer.normalize(id);
  for (final entry in providerCatalog.cachedEntriesForId(connectionId)) {
    if (entry.id.trim() == id) return entry;
  }
  for (final entry in providerCatalog.cachedEntriesForId(connectionId)) {
    if (ModelIdNormalizer.normalize(entry.id) == norm) return entry;
  }
  return null;
}

/// Пилюля модели в шапке: имя + провайдер, тап — быстрый выбор.
/// Сама следит за настройками/пресетами/каталогом, поэтому имя
/// обновляется и когда кэш каталога догрузился после старта.
class ModelHeaderPill extends StatelessWidget {
  final VoidCallback onTap;

  const ModelHeaderPill({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        settings,
        presets,
        providerCatalog,
      ]),
      builder: (context, _) {
        final p = settings.palette;
        final identity = activeModelIdentity();
        final label = modelHeaderLabel(
          modelId: identity.modelId,
          providerId: identity.providerId,
          entry: cachedCatalogEntryFor(
                identity.connectionId,
                identity.modelId,
              ) ??
              // Маршрут пресета/настроек того же провайдера: каталог
              // мог кэшироваться под id провайдера ('polza'/'routerai').
              cachedCatalogEntryFor(identity.providerId, identity.modelId),
        );
        return InkWell(
          key: const ValueKey<String>('model_header_pill'),
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: p.accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: p.accent.withValues(alpha: 0.4)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.auto_awesome, size: 14, color: p.accent),
                const SizedBox(width: 5),
                Flexible(
                  flex: 3,
                  child: Text(
                    label.name,
                    key: const ValueKey<String>('model_header_name'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                    style: fontStyle(
                      settings.bodyFont,
                      size: 12.5,
                      height: 1.2,
                      weight: FontWeight.w600,
                      color: p.accent,
                    ),
                  ),
                ),
                if (label.provider.isNotEmpty) ...[
                  Text(
                    ' · ',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.2,
                      color: p.muted,
                    ),
                  ),
                  Flexible(
                    flex: 2,
                    child: Text(
                      label.provider,
                      key: const ValueKey<String>('model_header_provider'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.2,
                        fontWeight: FontWeight.w500,
                        color: p.muted,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                Icon(Icons.expand_more, size: 15, color: p.accent),
              ],
            ),
          ),
        );
      },
    );
  }
}
