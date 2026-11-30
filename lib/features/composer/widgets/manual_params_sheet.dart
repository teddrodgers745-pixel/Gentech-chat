// Copyright (c) 2026 Minkail. All rights reserved.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app_state.dart';
import '../../../core/models/param_spec.dart';
// Palette используется в секциях полей и чипсов ниже.
import '../../../theme.dart';

/// Показывает нижнюю шторку ручного ввода параметров модели.
/// Возвращает разобранный [ModelParameters] (confidence 'user') либо
/// null — шторка закрыта без сохранения.
///
/// [initial] — предзаполнение полей: сохранённый override пользователя,
/// а когда override нет — параметры каталога активной модели
/// (M1-prefill; вызывающий код передаёт `override ?? caps.params`).
///
/// Списки allowed* — значения, которые поддерживает ИМЕННО ЭТА модель
/// (из каталога через caps/params): непустой список включает чипсы под
/// соответствующим полем — тап подставляет значение в поле. У
/// длительностей чипсы строятся только из дискретных значений каталога;
/// если у модели диапазон (min-max), чипсов нет — вместо них подсказка
/// «от min до max с» ([durationRange]). Пустой список каталога для поля —
/// чипсов нет, только поле ввода. Итог сохраняется вызывающим кодом в
/// UserParamOverrideStore как раньше.
Future<ModelParameters?> showManualParamsSheet(
  BuildContext context, {
  ModelParameters? initial,
  List<String> allowedAspectRatios = const <String>[],
  List<int> allowedDurations = const <int>[],
  DurationRange? durationRange,
  List<String> allowedResolutions = const <String>[],
  List<String> allowedSizes = const <String>[],
  List<String> allowedQualities = const <String>[],
}) {
  return showModalBottomSheet<ModelParameters>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ManualParamsSheet(
      initial: initial,
      allowedAspectRatios: allowedAspectRatios,
      allowedDurations: allowedDurations,
      durationRange: durationRange,
      allowedResolutions: allowedResolutions,
      allowedSizes: allowedSizes,
      allowedQualities: allowedQualities,
    ),
  );
}

/// Шторка ручного ввода параметров: пять текстовых полей
/// (пропорции, длительности, разрешения, размеры, качества) с чипсами
/// значений каталога под каждым полем плюс секция «Параметры без
/// чипсов» (Seed — числовой ввод). Значения разбираются терпимо:
/// списки через запятую, длительности — «5, 10» либо диапазон «2-30».
class _ManualParamsSheet extends StatefulWidget {
  final ModelParameters? initial;

  /// Поддерживаемые моделью значения полей (из caps.params); непустой
  /// список включает чипсы под соответствующим полем.
  final List<String> allowedAspectRatios;
  final List<int> allowedDurations;
  final DurationRange? durationRange;
  final List<String> allowedResolutions;
  final List<String> allowedSizes;
  final List<String> allowedQualities;

  const _ManualParamsSheet({
    this.initial,
    this.allowedAspectRatios = const <String>[],
    this.allowedDurations = const <int>[],
    this.durationRange,
    this.allowedResolutions = const <String>[],
    this.allowedSizes = const <String>[],
    this.allowedQualities = const <String>[],
  });

  @override
  State<_ManualParamsSheet> createState() => _ManualParamsSheetState();
}

class _ManualParamsSheetState extends State<_ManualParamsSheet> {
  late final TextEditingController _ratios;
  late final TextEditingController _durations;
  late final TextEditingController _resolutions;
  late final TextEditingController _sizes;
  late final TextEditingController _qualities;
  late final TextEditingController _seed;

  late final List<String> _chipRatios;
  late final List<int> _chipDurations;
  late final List<String> _chipResolutions;
  late final List<String> _chipSizes;
  late final List<String> _chipQualities;

  /// Диапазон длительностей каталога (min..max). Чипсов для диапазона
  /// не даёт — вместо них подсказка «от min до max с» (значения не
  /// выдумываются — каталог источник правды).
  DurationRange? _durationRange;

  /// Трим, дубликаты и пустые значения из списка caps убираются.
  static List<String> _cleanList(List<String> raw) {
    final out = <String>[];
    for (final e in raw) {
      final s = e.trim();
      if (s.isNotEmpty && !out.contains(s)) out.add(s);
    }
    return out;
  }

  @override
  void initState() {
    super.initState();
    _chipRatios = _cleanList(widget.allowedAspectRatios);
    final seenD = <int>{};
    _chipDurations = <int>[
      for (final v in widget.allowedDurations)
        if (v > 0 && seenD.add(v)) v,
    ];
    _chipResolutions = _cleanList(widget.allowedResolutions);
    _chipSizes = _cleanList(widget.allowedSizes);
    _chipQualities = _cleanList(widget.allowedQualities);
    final range = widget.durationRange;
    _durationRange = (range != null && !range.isEmpty) ? range : null;
    final s = widget.initial;
    _ratios = TextEditingController(text: s?.aspectRatios.join(', ') ?? '');
    _durations = TextEditingController(text: _durationsText(s));
    _resolutions =
        TextEditingController(text: s?.resolutions.join(', ') ?? '');
    _sizes = TextEditingController(text: s?.sizes.join(', ') ?? '');
    _qualities = TextEditingController(text: s?.qualities.join(', ') ?? '');
    final seedVal = s?.seed;
    _seed = TextEditingController(text: seedVal == null ? '' : '$seedVal');
  }

  /// Начальное значение поля длительностей: дискретный список через
  /// запятую либо диапазон 'min-max'.
  static String _durationsText(ModelParameters? s) {
    final d = s?.durations;
    if (d == null || d.isEmpty) return '';
    final disc = d.discrete;
    if (disc != null && disc.isNotEmpty) return disc.join(', ');
    final min = d.min;
    final max = d.max;
    if (min != null && max != null && max != min) return '$min-$max';
    return '${min ?? max ?? ''}';
  }

  @override
  void dispose() {
    _ratios.dispose();
    _durations.dispose();
    _resolutions.dispose();
    _sizes.dispose();
    _qualities.dispose();
    _seed.dispose();
    super.dispose();
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text)),
    );
  }

  /// Разбор полей в [ModelParameters]; null — ни одно поле не заполнено.
  ModelParameters? _parse() {
    List<String> list(TextEditingController c) {
      final t = c.text.trim();
      if (t.isEmpty) return const <String>[];
      return <String>[
        for (final e in t.split(','))
          if (e.trim().isNotEmpty) e.trim(),
      ];
    }

    final ratios = list(_ratios);
    final resolutions = list(_resolutions);
    final sizes = list(_sizes);
    final qualities = list(_qualities);

    DurationRange? durations;
    final dRaw = _durations.text.trim();
    if (dRaw.isNotEmpty) {
      final range = RegExp(r'^(\d+)\s*-\s*(\d+)$').firstMatch(dRaw);
      if (range != null) {
        final a = int.tryParse(range.group(1)!);
        final b = int.tryParse(range.group(2)!);
        if (a != null && b != null && b >= a) {
          durations = DurationRange(min: a, max: b);
        }
      } else {
        final discrete = <int>[
          for (final e in dRaw.split(','))
            if (int.tryParse(e.trim()) != null) int.parse(e.trim()),
        ];
        if (discrete.isNotEmpty) {
          durations = DurationRange(discrete: discrete);
        }
      }
      // Если введённый диапазон/список совпадает с исходным (каталог
      // либо прежний override), сохраняем ИСХОДНЫЙ объект DurationRange:
      // defaultValue каталога (duration_default) не теряется.
      final source = widget.initial?.durations;
      if (durations != null && source != null && _sameRange(durations, source)) {
        durations = DurationRange(
          min: source.min,
          max: source.max,
          defaultValue: source.defaultValue,
          discrete: source.discrete,
        );
      }
    }

    // Seed: только целое неотрицательное число. Нечисловой ввод
    // отсекается форматтером; эта проверка — страховка (пустое поле —
    // seed не задан, дефолт не выдумывается).
    int? seed;
    final seedRaw = _seed.text.trim();
    if (seedRaw.isNotEmpty) {
      seed = int.tryParse(seedRaw);
      if (seed != null && seed < 0) seed = null;
    }

    if (ratios.isEmpty &&
        durations == null &&
        resolutions.isEmpty &&
        sizes.isEmpty &&
        qualities.isEmpty &&
        seed == null) {
      return null;
    }
    return ModelParameters(
      aspectRatios: ratios,
      durations: durations,
      resolutions: resolutions,
      sizes: sizes,
      qualities: qualities,
      seed: seed,
      confidence: 'user',
      isUserDefined: true,
    );
  }

  static bool _sameRange(DurationRange a, DurationRange b) {
    if (a.min != b.min || a.max != b.max) return false;
    final ad = a.discrete ?? const <int>[];
    final bd = b.discrete ?? const <int>[];
    if (ad.length != bd.length) return false;
    for (var i = 0; i < ad.length; i++) {
      if (ad[i] != bd[i]) return false;
    }
    return true;
  }

  /// Подсказка для длительностей, когда каталог дал диапазон без
  /// дискретного списка: «от 3 до 15 с» — значения не выдумываются.
  String? _durationHelper() {
    final r = _durationRange;
    if (r == null) return null;
    final min = r.min;
    final max = r.max;
    if (min != null && max != null) {
      return max > min ? 'от $min до $max с' : '$min с';
    }
    if (min != null) return 'от $min с';
    if (max != null) return 'до $max с';
    return null;
  }

  /// Поле с чипсами поддерживаемых моделью значений над ним (тап
  /// подставляет значение в поле); сохранение — общим путём через
  /// «Сохранить» (UserParamOverrideStore).
  Widget _paramField(
    Palette p, {
    required String label,
    required TextEditingController controller,
    List<String> chips = const <String>[],
    String? hint,
    String? helper,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (chips.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final v in chips) _mediaChip(p, v, controller),
            ],
          ),
          const SizedBox(height: 8),
        ],
        TextField(
          controller: controller,
          autocorrect: false,
          cursorColor: p.accent,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            helperText: helper,
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  /// Секция «Параметры без чипсов» (M1): числовой ввод Seed. Пустое
  /// поле — seed не задан, ключ 'seed' в запрос не отправляется.
  Widget _extraSection(Palette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'ПАРАМЕТРЫ БЕЗ ЧИПСОВ',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: p.accent,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Необязательные параметры без списка значений. Пустое поле — '
          'параметр не отправляется, дефолт не подставляется.',
          style: TextStyle(color: p.muted, fontSize: 12.5, height: 1.35),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('m1_seed_field'),
          controller: _seed,
          autocorrect: false,
          cursorColor: p.accent,
          keyboardType: TextInputType.number,
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
          ],
          decoration: const InputDecoration(
            labelText: 'Seed',
            hintText: 'например, 12345',
          ),
        ),
      ],
    );
  }

  Widget _mediaChip(
    Palette p,
    String value,
    TextEditingController target,
  ) {
    final selected = target.text.trim() == value;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () {
        setState(() {
          target.text = value;
          target.selection = TextSelection.collapsed(offset: value.length);
        });
      },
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
              value,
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

  void _save() {
    // Валидация seed: только целое неотрицательное число; нечисловой
    // ввод (страховка поверх форматтера) — сообщение об ошибке, лист
    // не сохраняется.
    final seedRaw = _seed.text.trim();
    if (seedRaw.isNotEmpty) {
      final v = int.tryParse(seedRaw);
      if (v == null || v < 0) {
        _snack('Seed — целое неотрицательное число');
        return;
      }
    }
    final params = _parse();
    if (params == null) {
      _snack('Заполните хотя бы одно поле');
      return;
    }
    Navigator.of(context).pop(params);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final p = settings.palette;
        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 4,
            bottom: MediaQuery.of(context).viewInsets.bottom + 16,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'СВОИ ПАРАМЕТРЫ МОДЕЛИ',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.6,
                    color: p.accent,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Значения сохраняются для этой модели и применяются '
                  'к чипсам панели. Под полями — чипсы значений этой '
                  'модели; ниже — параметры без чипсов.',
                  style: TextStyle(color: p.muted, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                _paramField(
                  p,
                  label: 'Пропорции',
                  controller: _ratios,
                  chips: _chipRatios,
                  hint: '1:1, 16:9, 9:16',
                ),
                _paramField(
                  p,
                  label: 'Длительности (для видео)',
                  controller: _durations,
                  chips: <String>[for (final v in _chipDurations) '$v'],
                  hint: (_chipDurations.isEmpty &&
                          _durationHelper() == null)
                      ? '5, 10 или 2-30'
                      : null,
                  helper: _durationHelper(),
                ),
                _paramField(
                  p,
                  label: 'Разрешения',
                  controller: _resolutions,
                  chips: _chipResolutions,
                  hint: '720p, 1080p',
                ),
                _paramField(
                  p,
                  label: 'Размеры',
                  controller: _sizes,
                  chips: _chipSizes,
                  hint: '1024x1024, 1792x1024',
                ),
                _paramField(
                  p,
                  label: 'Качество',
                  controller: _qualities,
                  chips: _chipQualities,
                  hint: 'low, medium, high',
                ),
                const SizedBox(height: 4),
                _extraSection(p),
                const SizedBox(height: 16),
                SizedBox(
                  height: 48,
                  child: ElevatedButton.icon(
                    // Ключ для детерминированного поиска кнопки в
                    // живом тесте (M1-fix-tests-heal3): поиск по
                    // widgetWithText хрупок, когда кнопка стоит ниже
                    // видимой области шторки.
                    key: const ValueKey('m1_save_button'),
                    onPressed: _save,
                    icon: const Icon(Icons.check_rounded, size: 20),
                    label: const Text('Сохранить'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
