// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../core/catalog/model_catalog_store.dart';
import '../core/generation/model_type_override_store.dart';
import '../core/models/model_identity.dart';
import '../theme.dart';
import '../widgets/model_header_pill.dart';

/// Шторка «Быстрый доступ»: список моделей из пресетов и общих настроек
/// и секция «Тип модели» — ручной override типа активной модели
/// (Авто / Текст / Изображение / Видео), сохраняемый в SharedPreferences.
class QuickAccessSheet extends StatefulWidget {
  /// Вызывается после сохранения override типа: экран чата переразрешает
  /// тип активной модели, не дожидаясь следующей пересборки.
  final void Function(String modelId)? onTypeChanged;

  /// Открыть полный каталог моделей. Вызывается после закрытия шторки,
  /// чтобы экран каталога не остался под ней.
  final void Function()? onOpenCatalog;

  const QuickAccessSheet({super.key, this.onTypeChanged, this.onOpenCatalog});

  @override
  State<QuickAccessSheet> createState() => _QuickAccessSheetState();
}

class _QuickAccessSheetState extends State<QuickAccessSheet> {
  /// Активная модель: к ней применяется override типа.
  late final String _selected;

  /// Текущий override ('auto' — не задан, работает автораспознавание).
  String _type = ModelTypes.auto;

  @override
  void initState() {
    super.initState();
    _selected = effectiveConfig().model.trim();
    _loadType();
  }

  Future<void> _loadType() async {
    final t = await ModelTypeOverrideStore.instance
        .loadOverride(_selected, identity: activeModelIdentity());
    if (!mounted || t == null) return;
    setState(() => _type = t);
  }

  /// L49-B8: выбор модели по тройке connectionId+providerId+
  /// modelId. Запись пресета активирует ИМЕННО этот пресет, а не
  /// первый с той же строкой модели: одинаковая модель у Polza и
  /// RouterAI не включает чужой пресет молча. Запись настроек
  /// снимает пользовательский пресет, а не перезаписывает его
  /// модель чужой. Шторка закрывается.
  Future<void> _pickEntry(_QuickModelEntry entry) async {
    final presetId = entry.presetId;
    if (presetId != null) {
      await presets.setActive(presetId);
    } else {
      final active = presets.active;
      if (active != null &&
          active.id != PresetStore.defaultPresetId) {
        await presets.clearActive();
      }
      await presets.updateActivePresetModel(entry.identity.modelId);
    }
    // Явный выбор — в недавние каталога, по полной идентичности.
    await modelCatalogUserStore.recordRecent(entry.identity);
    if (!mounted) return;
    Navigator.pop(context);
  }

  /// Сохранение override типа; «Авто» удаляет override из хранилища.
  Future<void> _setType(String t) async {
    setState(() => _type = t);
    final id = _selected.trim();
    if (id.isEmpty) return;
    if (t == ModelTypes.auto) {
      await ModelTypeOverrideStore.instance
          .clear(id, identity: activeModelIdentity());
    } else {
      await ModelTypeOverrideStore.instance
          .save(id, t, identity: activeModelIdentity());
    }
    widget.onTypeChanged?.call(id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[settings, presets]),
      builder: (context, _) {
        final p = settings.palette;
        // L49-B8: записи — по идентичности, не по строке модели:
        // одна модель двух провайдеров даёт две записи.
        final entries = _quickModelEntries();
        final currentIdentity = activeModelIdentity();
        final activePresetId = presets.active?.id;
        final duplicatedModels = <String>{
          for (final e in entries)
            if (entries
                    .where((x) => x.identity.modelId == e.identity.modelId)
                    .length >
                1)
              e.identity.modelId,
        };

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    'Быстрый доступ',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: p.text,
                    ),
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [
                      // Вход в полный каталог моделей; быстрый выбор
                      // ниже сохраняется как был.
                      ListTile(
                        leading: Icon(Icons.menu_book_outlined,
                            size: 22, color: p.accent),
                        title: Text(
                          'Каталог моделей',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: p.text,
                          ),
                        ),
                        subtitle: Text(
                          'Все модели провайдеров: поиск, фильтры, цены',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: p.muted),
                        ),
                        trailing: Icon(Icons.chevron_right,
                            size: 20, color: p.muted),
                        onTap: () {
                          final open = widget.onOpenCatalog;
                          Navigator.pop(context);
                          open?.call();
                        },
                      ),
                      const Divider(height: 1),
                      if (entries.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                          child: Text(
                            'Моделей пока нет. Задайте модель в настройках провайдера.',
                            style: TextStyle(color: p.muted, fontSize: 13),
                          ),
                        )
                      else
                        for (final entry in entries)
                          Builder(
                            builder: (context) {
                              // Вечер 2026-12-31 (Tedd): всё мелкое.
                              // Человеческое имя модели и провайдер
                              // целиком, крупно, а не технический id
                              // моноширинным мелким шрифтом.
                              final label = modelHeaderLabel(
                                modelId: entry.identity.modelId,
                                providerId: entry.identity.providerId,
                                entry: cachedCatalogEntryFor(
                                      entry.identity.connectionId,
                                      entry.identity.modelId,
                                    ) ??
                                    cachedCatalogEntryFor(
                                      entry.identity.providerId,
                                      entry.identity.modelId,
                                    ),
                              );
                              final providerText = <String>[
                                if (label.provider.isNotEmpty)
                                  label.provider,
                                if (duplicatedModels
                                    .contains(entry.identity.modelId))
                                  entry.label,
                              ].join(' · ');
                              return ListTile(
                                title: Text(
                                  label.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: p.text,
                                  ),
                                ),
                                subtitle: providerText.isEmpty
                                    ? null
                                    : Text(
                                        providerText,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            fontSize: 13, color: p.muted),
                                      ),
                                trailing: entry.isCurrent(
                                        currentIdentity, activePresetId)
                                    ? Icon(Icons.check,
                                        size: 20, color: p.accent)
                                    : null,
                                onTap: () => _pickEntry(entry),
                              );
                            },
                          ),
                      _typeSection(p),
                      _streamSection(p),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Секция «ГЕНЕРАЦИЯ»: тумблер «Поток (Stream)», привязанный к
  /// presets.active.stream (сохраняется через PresetStore). Если активного
  /// пресета нет, создаётся системный дефолтный.
  Widget _streamSection(Palette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            'ГЕНЕРАЦИЯ',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: p.accent,
            ),
          ),
        ),
        SwitchListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          title: const Text('Поток (Stream)'),
          subtitle: Text(
            'Ответ приходит по частям по мере генерации. '
            'Модели без поддержки стриминга получают stream: false '
            'автоматически.',
            style: TextStyle(color: p.muted, fontSize: 12, height: 1.35),
          ),
          value: presets.active?.stream ?? true,
          onChanged: (v) => presets.updateActivePresetStream(v),
        ),
      ],
    );
  }

  /// Секция «Тип модели»: четыре чипа — Авто / Текст / Изображение / Видео.
  Widget _typeSection(Palette p) {
    final id = _selected.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text(
            'ТИП МОДЕЛИ',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
              color: p.accent,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: id.isEmpty
              ? Text(
                  'Модель не выбрана — тип задаётся после выбора модели.',
                  style: TextStyle(color: p.muted, fontSize: 12.5),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Ручной тип для модели «$id». «Авто» — тип определяется '
                      'автоматически по каталогу и параметрам.',
                      style: TextStyle(
                        color: p.muted,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _typeChip('Авто', ModelTypes.auto, p),
                        _typeChip('Текст', ModelTypes.text, p),
                        _typeChip('Изображение', ModelTypes.image, p),
                        _typeChip('Видео', ModelTypes.video, p),
                      ],
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _typeChip(String label, String value, Palette p) {
    final selected = _type == value;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => _setType(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? p.accent.withValues(alpha: 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? p.accent : p.border,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (selected) ...[
              Icon(Icons.check_rounded, size: 15, color: p.accent),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 13,
                height: 1.2,
                fontWeight: FontWeight.w600,
                color: selected ? p.accent : p.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// L49-B8: одна запись быстрого доступа — модель в конкретном
/// подключении. [presetId] задан у записи пресета; запись настроек
/// пресета не имеет.
class _QuickModelEntry {
  final ModelIdentity identity;
  final String? presetId;
  final String label;

  const _QuickModelEntry({
    required this.identity,
    required this.presetId,
    required this.label,
  });

  bool isCurrent(ModelIdentity current, String? activePresetId) {
    if (identity.modelId != current.modelId) return false;
    final pid = presetId;
    if (pid != null) return pid == activePresetId;
    // Запись настроек текущая, только когда пользовательский
    // пресет не активен и провайдер маршрута совпал.
    return (activePresetId == null ||
            activePresetId == PresetStore.defaultPresetId) &&
        identity.providerId == current.providerId;
  }
}

List<_QuickModelEntry> _quickModelEntries() {
  final out = <_QuickModelEntry>[];
  final seen = <String>{};
  void add(_QuickModelEntry entry) {
    if (entry.identity.modelId.isEmpty) return;
    if (!seen.add(entry.identity.key)) return;
    out.add(entry);
  }

  for (final pr in presets.items) {
    add(_QuickModelEntry(
      identity: ModelIdentity(
        connectionId: 'preset:${pr.id}',
        providerId:
            providerIdForBaseUrl(pr.baseUrl, explicit: pr.providerId),
        modelId: pr.model.trim(),
      ),
      presetId: pr.id,
      label: pr.name.trim().isNotEmpty
          ? pr.name.trim()
          : providerIdForBaseUrl(pr.baseUrl, explicit: pr.providerId),
    ));
  }
  final settingsIdentity = modelIdentityForRoute(
    baseUrl: settings.baseUrl,
    modelId: settings.model,
  );
  // Модель настроек, уже представленная системным дефолтным
  // пресетом того же провайдера, второй записью не дублируется.
  final representedByDefault = out.any((e) =>
      e.presetId == PresetStore.defaultPresetId &&
      e.identity.modelId == settingsIdentity.modelId &&
      e.identity.providerId == settingsIdentity.providerId);
  if (!representedByDefault) {
    add(_QuickModelEntry(
      identity: settingsIdentity,
      presetId: null,
      label: settingsIdentity.providerId,
    ));
  }
  return out;
}
