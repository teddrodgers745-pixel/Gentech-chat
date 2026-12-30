// Copyright (c) 2026 Minkail. All rights reserved.

// ignore: unused_import
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// ignore: unused_import
import 'package:http/http.dart' as http;

import '../app_state.dart';
// ignore: unused_import
import '../core/auth/polza_auth_service.dart';
// ignore: unused_import
import '../core/auth/routerai_auth_service.dart';
// ignore: unused_import
import '../core/catalog/provider_catalog_service.dart';
import '../core/storage.dart';
import '../core/utils/currency_format.dart';
import '../models.dart';
import '../services/tts_service.dart';
import 'expenses_screen.dart';
import 'model_catalog_screen.dart';
import 'preset_edit_screen.dart';
import '../theme.dart';
import '../widgets/global_connection_section.dart';
import '../widgets/polza_auth_section.dart';
import '../widgets/routerai_auth_section.dart';
import '../widgets/search_settings_section.dart';
import '../widgets/settings_section_card.dart';
import '../ui/screens/mcp_screen.dart';
import '../ui/screens/tools_screen.dart';
import '../widgets/message_view.dart';
import '../widgets/theme_toggle_action.dart';

const String _sampleMd = '''
Так будет выглядеть текст ответа модели: **жирный**, *курсив* и `инлайн-код`.

- Первый пункт списка
- Второй пункт списка

```dart
void main() {}
```
''';

/// L66-settings-sections: разделы настроек. Раньше все настройки жили
/// одной огромной страницей; теперь хаб разделов + отдельная страница
/// каждого раздела. Ни одна существующая настройка не потеряна и не
/// изобретена: состав разделов — по факту прежней страницы
/// (подключения, озвучка, экономика, инструменты/поиск, модели и
/// профили, внешний вид), экспорт/импорт пресетов переехал в
/// «Данные и резервные копии», каталог моделей (#1094) получил вход
/// из «Моделей», «О приложении» показывает имя и версию из pubspec.
/// Значения, ключи хранилища, OAuth и Keystore (#1059/#1060) не
/// меняются — переехала только навигация.
enum SettingsSection {
  connections,
  models,
  expenses,
  appearance,
  voice,
  data,
  tools,
  about,
}

class _SectionInfo {
  final SettingsSection section;
  final String title;
  final String subtitle;
  final IconData icon;

  /// Слова для поиска по разделам на хабе (названия настроек внутри).
  final String keywords;

  const _SectionInfo(
    this.section,
    this.title,
    this.subtitle,
    this.icon,
    this.keywords,
  );
}

const List<_SectionInfo> _sections = <_SectionInfo>[
  _SectionInfo(
    SettingsSection.connections,
    'Подключения',
    'Polza AI, RouterAI и свои API · баланс и лимит ключа',
    Icons.hub_outlined,
    'polza routerai баланс лимит ключ oauth вход api подключение аккаунт',
  ),
  _SectionInfo(
    SettingsSection.models,
    'Модели',
    'Каталог моделей и пресеты',
    Icons.smart_toy_outlined,
    'модель каталог пресет профиль активная',
  ),
  _SectionInfo(
    SettingsSection.expenses,
    'Расходы и бюджеты',
    'Стоимость ответов, журнал трат и валюта',
    Icons.receipt_long_outlined,
    'расходы бюджет деньги валюта стоимость журнал траты лимиты рубли',
  ),
  _SectionInfo(
    SettingsSection.appearance,
    'Внешний вид',
    'Тема, шрифты и размер текста',
    Icons.palette_outlined,
    'тема шрифт размер интервал палитра светлая тёмная книжная amoled',
  ),
  _SectionInfo(
    SettingsSection.voice,
    'Озвучка',
    'Автоозвучка ответов',
    Icons.record_voice_over_outlined,
    'озвучка голос tts автоозвучка чтение вслух',
  ),
  _SectionInfo(
    SettingsSection.data,
    'Данные и резервные копии',
    'Экспорт и импорт пресетов без ключей',
    Icons.backup_outlined,
    'данные резервная копия экспорт импорт пресеты ключи перенос',
  ),
  _SectionInfo(
    SettingsSection.tools,
    'Инструменты и MCP',
    'Инструменты, коннекторы MCP и поиск',
    Icons.build_outlined,
    'инструменты mcp коннекторы поиск api серверы',
  ),
  _SectionInfo(
    SettingsSection.about,
    'О приложении',
    'GenTech Chat · версия',
    Icons.info_outlined,
    'версия о приложении gentech',
  ),
];

class SettingsScreen extends StatefulWidget {
  /// Раздел, открытый сразу (например, «Инструменты и MCP» из
  /// подсказки капсулы поиска); null — хаб разделов. Кнопка назад
  /// из раздела ведёт на хаб, а не из настроек.
  final SettingsSection? initialSection;

  const SettingsScreen({super.key, this.initialSection});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SettingsSection? _section;
  final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _section = widget.initialSection;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // L9-settings-sections: секция «АКТИВНОЕ ПОДКЛЮЧЕНИЕ» и общая кнопка
  // «Загрузить модели» удалены ранее — Polza и RouterAI подключаются
  // одновременно.
  //
  // L10-settings-cards: содержимое каждого раздела настроек обёрнуто в
  // единую карточную оболочку [SettingsSectionCard] — контур, тень,
  // оттенок из текущей палитры. OAuth-карточки PolzaAuthSection /
  // RouterAiAuthSection в карточку НЕ вкладываются: у них своя рамка.
  //
  // L66-settings-sections: разделы стали отдельными страницами хаба;
  // карточки и обработчики внутри — прежние.

  /// Экспорт: все пресеты из Storage -> JSON без API-ключей -> буфер обмена.
  Future<void> _exportPresets() async {
    final list = await storage.getPresets();
    if (!mounted) return;
    if (list.isEmpty) {
      _snack('Пресетов пока нет');
      return;
    }
    final data = <Map<String, dynamic>>[];
    for (final pr in list) {
      final j = pr.toJson();
      j['apiKey'] = ''; // ключи не покидают устройство
      data.add(j);
    }
    final payload = jsonEncode(<String, dynamic>{
      'app': 'GenTech Chat',
      'type': 'presets',
      'version': 1,
      'presets': data,
    });
    await Clipboard.setData(ClipboardData(text: payload));
    if (!mounted) return;
    _snack('Скопировано пресетов: ${list.length} (без API-ключей)');
  }

  /// Импорт: JSON из буфера обмена -> новые пресеты в Storage.
  Future<void> _importPresets() async {
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = (clip?.text ?? '').trim();
    if (text.isEmpty) {
      _snack('Буфер обмена пуст');
      return;
    }
    try {
      final decoded = jsonDecode(text);
      final List<dynamic> list;
      if (decoded is List) {
        list = decoded;
      } else if (decoded is Map && decoded['presets'] is List) {
        list = decoded['presets'] as List;
      } else {
        throw const FormatException('no presets');
      }
      var added = 0;
      for (final item in list) {
        if (item is! Map) continue;
        final src = Preset.fromJson(Map<String, dynamic>.from(item));
        await presets.upsert(Preset(
          id: newId(),
          name: src.name.trim().isEmpty ? 'Импортированный пресет' : src.name,
          providerId: src.providerId,
          baseUrl: src.baseUrl,
          apiKey: '', // ключи не переносятся
          model: src.model,
          stream: src.stream,
          temperature: src.temperature,
          systemPrompt: src.systemPrompt,
        ));
        added++;
      }
      if (!mounted) return;
      setState(() {});
      _snack(
        added > 0 ? 'Импортировано пресетов: $added' : 'В JSON нет пресетов',
      );
    } catch (_) {
      _snack('Не удалось импортировать: неверный формат JSON');
    }
  }

  Future<void> _openPresetEditor(Preset? existing) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PresetEditScreen(existing: existing)),
    );
  }

  Future<void> _pickFont({
    required String title,
    required List<String> fonts,
    required String current,
    required String sample,
    required void Function(String) onPick,
  }) async {
    final p = settings.palette;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: p.surface,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.92,
        builder: (ctx, scroll) => ListView.builder(
          controller: scroll,
          itemCount: fonts.length + 1,
          itemBuilder: (ctx, i) {
            if (i == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: p.text,
                  ),
                ),
              );
            }
            final f = fonts[i - 1];
            return ListTile(
              selected: f == current,
              title: Text(f, style: fontStyle(f, size: 18, color: p.text)),
              subtitle: Text(sample, style: fontStyle(f, size: 14, color: p.muted)),
              trailing: f == current ? Icon(Icons.check, color: p.accent) : null,
              onTap: () {
                onPick(f);
                Navigator.pop(ctx);
              },
            );
          },
        ),
      ),
    );
  }

  _SectionInfo _info(SettingsSection section) =>
      _sections.firstWhere((s) => s.section == section);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[settings, settings.fontSizeN]),
      builder: (context, _) {
        final p = settings.palette;
        final section = _section;
        return PopScope(
          // Назад из раздела — на хаб; с хаба — обычный выход.
          canPop: section == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _section != null) {
              setState(() => _section = null);
            }
          },
          child: Scaffold(
            appBar: AppBar(
              leading: section == null
                  ? null
                  : IconButton(
                      tooltip: 'Все разделы настроек',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => setState(() => _section = null),
                    ),
              title: Text(section == null ? 'Настройки' : _info(section).title),
              actions: const [ThemeToggleAction()],
            ),
            body: section == null ? _hub(p) : _sectionPage(p, section),
          ),
        );
      },
    );
  }

  /// Хаб: поиск по разделам + карточки разделов в тёплом графите/меди
  /// текущей палитры (светлая тема — те же токены).
  Widget _hub(Palette p) {
    final query = _search.text.trim().toLowerCase();
    final visible = <_SectionInfo>[
      for (final s in _sections)
        if (query.isEmpty ||
            s.title.toLowerCase().contains(query) ||
            s.subtitle.toLowerCase().contains(query) ||
            s.keywords.contains(query))
          s,
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        TextField(
          key: const ValueKey<String>('settings_search'),
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: 'Поиск по разделам',
            prefixIcon: Icon(Icons.search_rounded, color: p.muted),
            suffixIcon: query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Очистить поиск',
                    icon: Icon(Icons.close_rounded, color: p.muted),
                    onPressed: () {
                      _search.clear();
                      setState(() {});
                    },
                  ),
          ),
        ),
        const SizedBox(height: 14),
        if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Text(
              'Разделов по запросу не нашлось',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.muted, fontSize: 14),
            ),
          ),
        for (final s in visible) ...[
          _hubCard(p, s),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _hubCard(Palette p, _SectionInfo s) {
    return Material(
      color: p.card,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        key: ValueKey<String>('settings_section_${s.section.name}'),
        borderRadius: BorderRadius.circular(20),
        onTap: () => setState(() => _section = s.section),
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: p.border),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(s.icon, size: 22, color: p.accent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: p.muted),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: p.muted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionPage(Palette p, SettingsSection section) {
    final children = switch (section) {
      SettingsSection.connections => _connections(p),
      SettingsSection.models => _models(p),
      SettingsSection.expenses => _expenses(p),
      SettingsSection.appearance => _appearance(p),
      SettingsSection.voice => _voice(p),
      SettingsSection.data => _data(p),
      SettingsSection.tools => _tools(p),
      SettingsSection.about => _about(p),
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: children,
    );
  }

  /// Подключения: компактные карточки провайдеров с балансом и
  /// лимитом ключа (свои рамки OAuth-карточек сохранены) и своё
  /// подключение. Баланс провайдера не смешивается с бюджетом
  /// GenTech — об этом прямая подпись под карточками.
  List<Widget> _connections(Palette p) {
    return [
      const PolzaAuthSection(),
      const SizedBox(height: 18),
      const RouterAiAuthSection(),
      const SizedBox(height: 18),
      SettingsSectionCard(
        palette: p,
        children: const [GlobalConnectionSection()],
      ),
      const SizedBox(height: 14),
      Text(
        'Баланс и лимит в карточках — деньги и ограничения у '
        'провайдера. Бюджет GenTech (журнал трат этого приложения) — '
        'в разделе «Расходы и бюджеты», это разные суммы.',
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
    ];
  }

  /// Модели: вход в каталог (#1094) и пресеты профилей.
  List<Widget> _models(Palette p) {
    return [
      SettingsSectionCard(
        palette: p,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.grid_view_rounded, color: p.accent),
            title: const Text('Каталог моделей'),
            subtitle: Text(
              'Человеческие имена, цены и возможности из каталога '
              'подключений',
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const ModelCatalogScreen(),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 14),
      SettingsSectionCard(
        palette: p,
        children: [
          Text(
            'Нажмите на пресет, чтобы сделать его активным — он будет '
            'использоваться для всех запросов в чате.',
            style: TextStyle(color: p.muted, fontSize: 13),
          ),
          ListenableBuilder(
            listenable: presets,
            builder: (context, _) {
              final active = presets.active;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.tune_rounded, color: p.muted),
                    title: const Text('Без пресета'),
                    subtitle: Text(
                      'Подключение по умолчанию, без профиля',
                      style: TextStyle(color: p.muted, fontSize: 12),
                    ),
                    trailing: active == null
                        ? Icon(Icons.check, color: p.accent)
                        : null,
                    onTap: () => presets.clearActive(),
                  ),
                  for (final pr in presets.items)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.auto_awesome, color: p.accent),
                      title: Text(
                        pr.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        pr.model.trim().isEmpty
                            ? 'Модель не задана'
                            : pr.model,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: p.muted, fontSize: 12),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (active?.id == pr.id)
                            Icon(Icons.check, color: p.accent),
                          IconButton(
                            tooltip: 'Изменить',
                            icon: const Icon(Icons.edit_outlined, size: 20),
                            onPressed: () => _openPresetEditor(pr),
                          ),
                        ],
                      ),
                      onTap: () => presets.setActive(pr.id),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 4),
          OutlinedButton.icon(
            onPressed: () => _openPresetEditor(null),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Создать пресет'),
          ),
        ],
      ),
    ];
  }

  /// Расходы и бюджеты: показ стоимости, вход в экран расходов
  /// (#1097) и валюта.
  List<Widget> _expenses(Palette p) {
    return [
      SettingsSectionCard(
        palette: p,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Показывать стоимость ответов'),
            subtitle: Text(
              'Суммы «≈ X ₽» под ответами и итоги в списке чатов. '
              'Счётчики токенов («N ток.») видны всегда',
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
            value: settings.showCost,
            onChanged: (v) => settings.setShowCost(v),
          ),
          ListTile(
            key: const ValueKey<String>('settings_expenses_entry'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.receipt_long_outlined),
            title: const Text('Расходы и бюджеты'),
            subtitle: Text(
              'Журнал трат этого приложения: сегодня, месяц, '
              'операции и лимиты. Баланс провайдера — в '
              'разделе «Подключения»',
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const ExpensesScreen(),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: DropdownButtonFormField<String>(
              initialValue:
                  CurrencyFormat.rubRates.containsKey(settings.currency)
                      ? settings.currency
                      : 'RUB',
              decoration: const InputDecoration(labelText: 'Валюта'),
              items: const <DropdownMenuItem<String>>[
                DropdownMenuItem<String>(
                  value: 'RUB',
                  child: Text('RUB'),
                ),
                DropdownMenuItem<String>(
                  value: 'USD',
                  child: Text('USD'),
                ),
                DropdownMenuItem<String>(
                  value: 'EUR',
                  child: Text('EUR'),
                ),
                DropdownMenuItem<String>(
                  value: 'CNY',
                  child: Text('CNY'),
                ),
              ],
              onChanged: (v) {
                if (v != null) settings.setCurrency(v);
              },
            ),
          ),
        ],
      ),
    ];
  }

  /// Внешний вид: палитры, шрифты, размер и интервал, пример ответа.
  List<Widget> _appearance(Palette p) {
    return [
      SettingsSectionCard(
        palette: p,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final x in palettes)
                ChoiceChip(
                  label: Text(
                    x.name,
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  labelPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 4,
                  ),
                  visualDensity: VisualDensity.comfortable,
                  selected: x.id == settings.paletteId,
                  avatar: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      color: x.accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  onSelected: (_) => settings.setPalette(x.id),
                ),
            ],
          ),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Шрифт текста'),
            subtitle: Text(
              settings.bodyFont,
              style: fontStyle(settings.bodyFont, size: 16, color: p.muted),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _pickFont(
              title: 'Шрифт текста',
              fonts: bodyFonts,
              current: settings.bodyFont,
              sample: 'Съешь ещё этих мягких французских булок',
              onPick: settings.setBodyFont,
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Шрифт кода'),
            subtitle: Text(
              settings.codeFont,
              style: fontStyle(settings.codeFont, size: 15, color: p.muted),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _pickFont(
              title: 'Шрифт кода',
              fonts: codeFonts,
              current: settings.codeFont,
              sample: 'final x = 42; // 0O 1lI',
              onPick: settings.setCodeFont,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Размер текста: ${settings.fontSizeN.value.toStringAsFixed(0)}',
            style: TextStyle(color: p.text),
          ),
          Slider(
            value: settings.fontSizeN.value.clamp(12.0, 30.0).toDouble(),
            min: 12,
            max: 30,
            divisions: 36,
            activeColor: p.accent,
            onChanged: settings.setFontSize,
            onChangeEnd: (_) => settings.saveNow(),
          ),
          Text(
            'Межстрочный интервал: ${settings.lineHeight.toStringAsFixed(2)}',
            style: TextStyle(color: p.text),
          ),
          Slider(
            value: settings.lineHeight.clamp(1.2, 2.0).toDouble(),
            min: 1.2,
            max: 2.0,
            divisions: 16,
            activeColor: p.accent,
            onChanged: settings.setLineHeight,
            onChangeEnd: (_) => settings.saveNow(),
          ),
        ],
      ),
      // Пример ответа — собственная рамка превью вне карточки раздела,
      // чтобы не вкладывать двойную рамку.
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: p.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: p.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Пример ответа',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: p.text,
              ),
            ),
            const SizedBox(height: 8),
            const RichMarkdown(_sampleMd),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Text(
        'Размер текста также меняется щипком двумя пальцами прямо в чате.',
        style: TextStyle(color: p.muted, fontSize: 13),
      ),
    ];
  }

  /// Озвучка: автоозвучка ответов.
  List<Widget> _voice(Palette p) {
    return [
      SettingsSectionCard(
        palette: p,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Автоозвучка ответов'),
            subtitle: Text(
              'Новые ответы модели озвучиваются автоматически',
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
            value: settings.autoTts,
            onChanged: (v) {
              settings.setAutoTts(v);
              if (!v) ttsService.stop();
            },
          ),
          const SizedBox(height: 8),
          Text(
            'Озвучить конкретный ответ можно кнопкой динамика рядом с кнопкой копирования. Повторное нажатие останавливает чтение.',
            style: TextStyle(color: p.muted, fontSize: 13),
          ),
        ],
      ),
    ];
  }

  /// Данные и резервные копии: экспорт/импорт пресетов (без ключей).
  /// Облачной копии чатов в приложении нет — раздел не обещает того,
  /// чего нет; ключи живут в Keystore (#1059) и в экспорт не попадают.
  List<Widget> _data(Palette p) {
    return [
      SettingsSectionCard(
        palette: p,
        children: [
          OutlinedButton.icon(
            onPressed: _exportPresets,
            icon: const Icon(Icons.upload_outlined, size: 18),
            label: const Text('Экспорт пресетов'),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _importPresets,
            icon: const Icon(Icons.download_outlined, size: 18),
            label: const Text('Импорт пресетов'),
          ),
          const SizedBox(height: 8),
          Text(
            'Экспорт копирует JSON всех пресетов в буфер обмена без API-ключей. Импорт добавляет пресеты из JSON в буфере обмена.',
            style: TextStyle(color: p.muted, fontSize: 13),
          ),
          const SizedBox(height: 8),
          Text(
            'API-ключи хранятся в защищённом хранилище устройства '
            '(Keystore) и в экспорт не попадают. История чатов '
            'хранится на устройстве.',
            style: TextStyle(color: p.muted, fontSize: 13),
          ),
        ],
      ),
    ];
  }

  /// Инструменты и MCP: инструменты, коннекторы и режим поиска.
  List<Widget> _tools(Palette p) {
    return [
      SettingsSectionCard(
        palette: p,
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.build_outlined, color: p.accent),
            title: const Text('Инструменты'),
            subtitle: Text(
              'Внешние инструменты, которые модель сможет вызывать',
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ToolsScreen()),
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.dns_outlined, color: p.accent),
            title: const Text('Коннекторы'),
            subtitle: Text(
              'Подключение MCP-серверов и внешних источников данных',
              style: TextStyle(color: p.muted, fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const McpScreen()),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      // Секция ПОИСК — самостоятельная карточка (заголовок «ПОИСК»
      // живёт внутри SearchSettingsSection).
      SettingsSectionCard(
        palette: p,
        children: const [SearchSettingsSection()],
      ),
    ];
  }

  /// О приложении: имя и версия (синхронно с pubspec.yaml).
  List<Widget> _about(Palette p) {
    return [
      SettingsSectionCard(
        palette: p,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(Icons.auto_awesome, size: 26, color: p.accent),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'GenTech Chat',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: p.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      // Версия из pubspec.yaml (version: 1.0.0+1);
                      // package_info в проекте нет, константа здесь.
                      'Версия 1.0.0 (1)',
                      style: TextStyle(fontSize: 13, color: p.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Чат с моделями Polza AI и RouterAI: каталог моделей с '
            'человеческими именами, документы, расходы и бюджеты на '
            'виду. Ключи подключений хранятся на устройстве.',
            style: TextStyle(color: p.muted, fontSize: 13),
          ),
        ],
      ),
    ];
  }
}
