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
/// [catalogDefaults] — опциональные ЧИСТЫЕ параметры каталога модели
/// (caps.params без override; M3 — именно чистый каталог из
/// caps.catalogParams). Используется кнопкой «Сбросить к значениям
/// каталога»: сброс восстанавливает именно каталог. Когда НЕ передана,
/// сбросить «к каталогу» не к чему — все поля ОЧИЩАЮТСЯ (в том числе
/// предзаполненные из пользовательского override), а сохранение такого
/// пустого листа закрывает его с ПУСТЫМ результатом (hasAny == false):
/// для модели без параметров каталога (или с одним seed) это единственный
/// способ удалить сохранённый override (M3).
///
/// Списки allowed* — значения, которые поддерживает ИМЕННО ЭТА модель
/// (из каталога через caps/params): непустой список включает чипсы под
/// соответствующим полем — тап подставляет значение в поле, повторный
/// тап по единственному выбранному чипсу возвращает полный список
/// каталога (M2). У длительностей чипсы строятся из дискретных значений
/// каталога; если у модели только диапазон (min-max) — чипсы-ЯРЛЫКИ
/// min / дефолт / max (M2-flow), а подсказка «от min до max с»
/// ([durationRange]) сохраняется. Пустой список каталога для поля —
/// чипсов нет, только поле ввода с честным helperText «Нет в каталоге
/// модели — свободный ввод» (для «Размеры» и «Качество» — свои честные
/// подсказки, M3). Итог сохраняется вызывающим кодом в
/// UserParamOverrideStore как раньше.
///
/// V7-3 (Б4): если [durationRange] задаёт границы min и/или max,
/// введённые длительности проверяются на попадание в [min..max].
/// Значение вне диапазона — ошибка НА САМОМ ПОЛЕ (errorText; SnackBar
/// под модальной шторкой ненадёжен — только как дополнение), лист НЕ
/// закрывается и невалидное значение не сохраняется.
Future<ModelParameters?> showManualParamsSheet(
  BuildContext context, {
  ModelParameters? initial,
  ModelParameters? catalogDefaults,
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
      catalogDefaults: catalogDefaults,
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
/// значений каталога ПОД каждым полем плюс секция «Параметры без
/// чипсов» (Seed — числовой ввод с валидацией на самом поле). Значения
/// разбираются терпимо: списки через запятую, длительности — «5, 10»
/// либо диапазон «2-30».
class _ManualParamsSheet extends StatefulWidget {
  final ModelParameters? initial;

  /// Чистые параметры каталога для кнопки сброса (см. док
  /// [showManualParamsSheet]); null — сброс ОЧИЩАЕТ все поля.
  final ModelParameters? catalogDefaults;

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
    this.catalogDefaults,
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

  /// Ошибка валидации поля Seed — показывается на самом поле
  /// (errorText), т.к. SnackBar ПОД модальной шторкой ненадёжен
  /// (M2). Обнуляется при вводе и при сбросе к каталогу.
  String? _seedError;

  /// V7-3 (Б4): ошибка валидации поля длительностей против диапазона
  /// каталога (min..max). Показывается на самом поле (errorText);
  /// обнуляется при вводе и при сбросе к каталогу.
  String? _durationsError;

  /// M3-pure-catalog-reset-and-seed: пользователь нажал «Сбросить к
  /// значениям каталога». Сохранение пустого листа после сброса —
  /// легальный исход (полная очистка override), а не ошибка «Заполните
  /// хотя бы одно поле»: лист закрывается с пустым результатом
  /// (ModelParameters.unknown(confidence: 'user'), hasAny == false) —
  /// вызывающий код удаляет сохранённый override.
  bool _wasResetToCatalog = false;

  late final List<String> _chipRatios;
  late final List<int> _chipDurations;
  late final List<String> _chipResolutions;
  late final List<String> _chipSizes;
  late final List<String> _chipQualities;

  /// Диапазон длительностей каталога (min..max). M2-flow: чипсы для
  /// диапазона — ярлыки min/дефолт/max (их передаёт вызывающий код в
  /// allowedDurations); подсказка «от min до max с» сохраняется —
  /// значения внутри диапазона не выдумываются.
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

  /// Токены строки поля: список через запятую (пробелы и пустые
  /// элементы отброшены). Используется и подсветкой чипсов, и тапом.
  static List<String> _tokensOf(String text) {
    final t = text.trim();
    if (t.isEmpty) return const <String>[];
    return <String>[
      for (final e in t.split(','))
        if (e.trim().isNotEmpty) e.trim(),
    ];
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

  /// V7-3 (Б4): текст ошибки «вне диапазона» — в формулировке всегда
  /// видны границы каталога («от 3 до 15 с»).
  String _rangeErrorText() {
    final r = _durationRange!;
    final min = r.min;
    final max = r.max;
    if (min != null && max != null) {
      return max > min
          ? 'Значение вне диапазона: от $min до $max с'
          : 'Допустима только длительность $min с';
    }
    if (min != null) return 'Значение вне диапазона: от $min с';
    return 'Значение вне диапазона: до $max с';
  }

  /// V7-3 (Б4): валидация введённых длительностей против диапазона
  /// каталога. Проверяются и одиночные значения/список discrete, и
  /// границы диапазона «min-max». null — ошибок нет (либо диапазон
  /// каталога не задаёт границ).
  String? _durationsValidationError() {
    final range = _durationRange;
    if (range == null) return null;
    final min = range.min;
    final max = range.max;
    if (min == null && max == null) return null;
    final raw = _durations.text.trim();
    if (raw.isEmpty) return null;
    final rangeMatch = RegExp(r'^(\d+)\s*-\s*(\d+)$').firstMatch(raw);
    final List<int> values;
    if (rangeMatch != null) {
      final a = int.tryParse(rangeMatch.group(1)!);
      final b = int.tryParse(rangeMatch.group(2)!);
      if (a == null || b == null) return null; // разбор — слой _parse
      values = <int>[a, b];
    } else {
      values = <int>[
        for (final e in raw.split(','))
          if (int.tryParse(e.trim()) != null) int.parse(e.trim()),
      ];
      if (values.isEmpty) return null;
    }
    for (final v in values) {
      if ((min != null && v < min) || (max != null && v > max)) {
        return _rangeErrorText();
      }
    }
    return null;
  }

  /// Поле с чипсами поддерживаемых моделью значений ПОД ним (M2:
  /// раскладка «Поле → чипсы под полем» — тап подставляет значение в
  /// поле, поле визуально «владеет» своими чипсами); сохранение —
  /// общим путём через «Сохранить» (UserParamOverrideStore).
  ///
  /// M2: если каталог не дал ни чипсов, ни подсказки — честный
  /// helperText «Нет в каталоге модели — свободный ввод» вместо
  /// hint'а, маскирующегося под пресет модели.
  Widget _paramField(
    Palette p, {
    required String label,
    required TextEditingController controller,
    List<String> chips = const <String>[],
    String? hint,
    String? helper,
    String? errorText,
    ValueChanged<String>? onChanged,
  }) {
    final effectiveHelper =
        (helper == null && chips.isEmpty) ? 'Нет в каталоге модели — свободный ввод' : helper;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: controller,
          autocorrect: false,
          cursorColor: p.accent,
          onChanged: onChanged,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            helperText: effectiveHelper,
            errorText: errorText,
          ),
        ),
        if (chips.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final v in chips)
                _mediaChip(p, v, controller, allChips: chips),
            ],
          ),
        ],
        const SizedBox(height: 16),
      ],
    );
  }

  /// Секция «Параметры без чипсов» (M1): числовой ввод Seed. Пустое
  /// поле — seed не задан, ключ 'seed' в запрос не отправляется.
  /// M2: ошибка валидации показывается на самом поле (errorText).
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
          onChanged: (_) {
            // Любой новый ввод снимает прошлую ошибку валидации.
            if (_seedError != null) {
              setState(() => _seedError = null);
            }
          },
          inputFormatters: <TextInputFormatter>[
            FilteringTextInputFormatter.digitsOnly,
          ],
          decoration: InputDecoration(
            labelText: 'Seed',
            hintText: 'например, 12345',
            helperText: 'Целое число ≥ 0; пусто — не отправляется',
            errorText: _seedError,
          ),
        ),
      ],
    );
  }

  /// Чипс значения каталога. M2: подсветка честная — по токенам поля
  /// (список через запятую), а не сравнением всей строки целиком:
  /// поле '360p, 720p, 1080p, 4k' подсвечивает каждый входящий в него
  /// чипс. Повторный тап по единственному выбранному чипсу (когда у
  /// поля больше одного чипса) возвращает в поле ПОЛНЫЙ список
  /// каталога; первый тап — всегда ровно [value] (контракт
  /// M1-T-PER-FIELD-CHIPS).
  Widget _mediaChip(
    Palette p,
    String value,
    TextEditingController target, {
    required List<String> allChips,
  }) {
    final selected = _tokensOf(target.text).contains(value);
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () {
        setState(() {
          final tokens = _tokensOf(target.text);
          if (tokens.length == 1 &&
              tokens.first == value &&
              allChips.length > 1) {
            final full = allChips.join(', ');
            target.text = full;
            target.selection = TextSelection.collapsed(offset: full.length);
          } else {
            target.text = value;
            target.selection = TextSelection.collapsed(offset: value.length);
          }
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

  /// M3: сброс к ЧИСТЫМ значениям каталога ([catalogDefaults]).
  ///
  /// Когда каталог не передан ([catalogDefaults] == null), сбросить «к
  /// каталогу» не к чему: все поля ОЧИЩАЮТСЯ (включая предзаполненные
  /// из пользовательского override) — сохранение такого листа означает
  /// полную очистку override (см. [_save]). Выставляется флаг
  /// [_wasResetToCatalog], ошибки валидации снимаются.
  ///
  /// Для поля ДЛИТЕЛЬНОСТЕЙ значение берётся ИЗ ИСТОЧНИКА
  /// ([_durationsText] от source), а не из чипсов: чипсы диапазона —
  /// ярлыки min/дефолт/max, и запись их в поле превратила бы диапазон
  /// '3-15' в дискретный список (потеря min/max-семантики и
  /// duration_default). Для дискретных списков [_durationsText] даёт
  /// ту же строку, что и чипсы, — поведение не меняется. Поля с
  /// чипсами восстанавливаются из списков каталога (_chip*), Seed
  /// очищается, ошибки валидации снимаются.
  void _resetToCatalog() {
    final source = widget.catalogDefaults;
    setState(() {
      _wasResetToCatalog = true;
      _seedError = null;
      _durationsError = null;
      if (source == null) {
        // Каталога у модели нет: сброс = полная очистка полей.
        _ratios.clear();
        _durations.clear();
        _resolutions.clear();
        _sizes.clear();
        _qualities.clear();
        _seed.clear();
        return;
      }
      _ratios.text = _chipRatios.isNotEmpty
          ? _chipRatios.join(', ')
          : source.aspectRatios.join(', ');
      _durations.text = _durationsText(source);
      _resolutions.text = _chipResolutions.isNotEmpty
          ? _chipResolutions.join(', ')
          : source.resolutions.join(', ');
      _sizes.text = _chipSizes.isNotEmpty
          ? _chipSizes.join(', ')
          : source.sizes.join(', ');
      _qualities.text = _chipQualities.isNotEmpty
          ? _chipQualities.join(', ')
          : source.qualities.join(', ');
      _seed.clear();
    });
  }

  void _save() {
    // V7-3 (Б4): валидация длительностей против диапазона каталога —
    // ошибка НА САМОМ ПОЛЕ (errorText), лист не закрывается,
    // невалидное значение не сохраняется. SnackBar под модальной
    // шторкой ненадёжен — дублируем как дополнение.
    final durError = _durationsValidationError();
    if (durError != null) {
      setState(() => _durationsError = durError);
      _snack(durError);
      return;
    }
    // Валидация seed: только целое неотрицательное число; нечисловой
    // ввод (страховка поверх форматтера) — ошибка НА САМОМ ПОЛЕ
    // (errorText через setState; SnackBar под модальной шторкой
    // ненадёжен, поэтому дублируем), лист не сохраняется.
    final seedRaw = _seed.text.trim();
    if (seedRaw.isNotEmpty) {
      final v = int.tryParse(seedRaw);
      if (v == null || v < 0) {
        setState(() => _seedError = 'Seed — целое неотрицательное число');
        _snack('Seed — целое неотрицательное число');
        return;
      }
    }
    final params = _parse();
    if (params == null) {
      // M3-pure-catalog-reset-and-seed: полная очистка — легальный
      // исход, а не ошибка. После «Сбросить к значениям каталога»
      // (когда каталогу нечего вернуть) либо при очистке previously
      // заполненного листа сохранение закрывает лист с ПУСТЫМ
      // результатом (hasAny == false) — вызывающий код удалит
      // сохранённый override. Блокировать снекбаром нельзя: иначе у
      // модели без параметров каталога (или с одним seed) сохранённый
      // override физически не удалить.
      if (_wasResetToCatalog ||
          (widget.initial != null && widget.initial!.hasAny)) {
        Navigator.of(context)
            .pop(ModelParameters.unknown(confidence: 'user'));
        return;
      }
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
                  'Настройка параметров для этой модели (одно значение '
                  'или список через запятую для чипсов панели). Под '
                  'каждым полем — доступные значения из каталога модели.',
                  style: TextStyle(color: p.muted, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                _paramField(
                  p,
                  label: 'Пропорции',
                  controller: _ratios,
                  chips: _chipRatios,
                  hint: 'например: 16:9 или 1:1, 16:9',
                ),
                _paramField(
                  p,
                  label: 'Длительности (для видео)',
                  controller: _durations,
                  chips: <String>[for (final v in _chipDurations) '$v'],
                  hint: (_chipDurations.isEmpty &&
                          _durationHelper() == null)
                      ? 'например: 5, 10 или 3-15'
                      : null,
                  helper: _durationHelper(),
                  errorText: _durationsError,
                  onChanged: (_) {
                    // Любой новый ввод снимает прошлую ошибку валидации.
                    if (_durationsError != null) {
                      setState(() => _durationsError = null);
                    }
                  },
                ),
                _paramField(
                  p,
                  label: 'Разрешения',
                  controller: _resolutions,
                  chips: _chipResolutions,
                  hint: 'например: 720p, 1080p',
                ),
                _paramField(
                  p,
                  label: 'Размеры',
                  controller: _sizes,
                  chips: _chipSizes,
                  hint: 'например: 1024x1024',
                  // M3: честная подсказка — size в Polza Media API не
                  // отправляется (toPolzaMediaInput не передаёт поле).
                  helper: _chipSizes.isEmpty
                      ? 'Нет в каталоге модели — в Polza Media API не '
                          'отправляется (используйте Пропорции и Разрешения)'
                      : null,
                ),
                _paramField(
                  p,
                  label: 'Качество',
                  controller: _qualities,
                  chips: _chipQualities,
                  hint: 'например: high',
                  // M3: честная подсказка — произвольное quality уходит
                  // в input.quality и может быть отвергнуто моделью.
                  helper: _chipQualities.isEmpty
                      ? 'Нет в каталоге модели — свободный ввод (модель '
                          'может не принять значение)'
                      : null,
                ),
                const SizedBox(height: 4),
                _extraSection(p),
                const SizedBox(height: 16),
                // M2: сброс к каталогу. Показывается, когда есть
                // чему «откатываться» (каталог либо предзаполнение).
                if (widget.catalogDefaults != null ||
                    widget.initial != null) ...[
                  TextButton.icon(
                    key: const ValueKey('m2_reset_catalog_button'),
                    onPressed: _resetToCatalog,
                    icon: const Icon(Icons.restart_alt, size: 20),
                    label: const Text('Сбросить к значениям каталога'),
                  ),
                ],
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
