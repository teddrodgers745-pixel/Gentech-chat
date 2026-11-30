// Copyright (c) 2026 Minkail. All rights reserved.

/// Модель параметров генерации конкретной модели: какие пропорции,
/// длительности, разрешения, размеры и качества она поддерживает.
/// Данные приходят из каталога либо пользовательского override.
///
/// Нейтральная модель: значения — plain data, подписи и нормализацию
/// под конкретный API делает существующий ParameterTranslator.
library;

/// Виды параметров генерации, которые описывает [ModelParameters].
enum ParamKind {
  aspectRatio,
  duration,
  resolution,
  size,
  quality,
}

/// Диапазон длительности видео: либо непрерывный диапазон (min..max),
/// либо дискретный список допустимых значений ([discrete]).
///
/// [defaultValue] — значение по умолчанию из каталога (например, у
/// Seedance это 15 с при min 4 и max 15). Используется транслятором
/// как дефолт и предпочтительнее первого элемента списка или min.
class DurationRange {
  /// Минимальная длительность в секундах; null — диапазон не задан.
  int? min;

  /// Максимальная длительность в секундах; null — диапазон не задан.
  int? max;

  /// Значение по умолчанию из каталога (duration_default); null — не задан.
  int? defaultValue;

  /// Дискретный список длительностей (4, 8, 12 ...); null либо пусто —
  /// длительность задаётся диапазоном min..max, если он известен.
  List<int>? discrete;

  DurationRange({
    this.min,
    this.max,
    this.defaultValue,
    List<int>? discrete,
  }) : discrete = discrete == null ? null : List<int>.of(discrete);

  /// Есть ли хоть какие-то данные о длительности.
  bool get isEmpty =>
      min == null && max == null && (discrete == null || discrete!.isEmpty);

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (min != null) 'min': min,
        if (max != null) 'max': max,
        if (defaultValue != null) 'defaultValue': defaultValue,
        if (discrete != null) 'discrete': <int>[...?discrete],
      };

  factory DurationRange.fromJson(Map<String, dynamic> j) {
    List<int>? discrete;
    final raw = j['discrete'];
    if (raw is List) {
      discrete = <int>[
        for (final e in raw)
          if (e is num) e.round(),
      ];
      if (discrete.isEmpty) discrete = null;
    }
    return DurationRange(
      min: (j['min'] as num?)?.toInt(),
      max: (j['max'] as num?)?.toInt(),
      defaultValue: (j['defaultValue'] as num?)?.toInt(),
      discrete: discrete,
    );
  }
}

/// Сводка параметров генерации одной модели.
class ModelParameters {
  /// Поддерживаемые пропорции ('1:1', '16:9', ...).
  List<String> aspectRatios;

  /// Диапазон/список длительностей видео; null — параметра нет.
  DurationRange? durations;

  /// Допустимые разрешения ('720p', '1K', '4K' ...).
  List<String> resolutions;

  /// Допустимые размеры холста ('1024x1024', ...).
  List<String> sizes;

  /// Допустимые уровни качества ('low', 'hd' ...).
  List<String> qualities;

  /// Особые ограничения модели в свободной текстовой форме.
  List<String> constraints;

  /// M1-manual-params-seed: значение seed генерации, заданное
  /// пользователем (лист «Свои параметры модели»). null — seed не задан:
  /// ключ 'seed' в запрос не добавляется и дефолт не выдумывается.
  /// Для Polza Media API это легальное поле входа
  /// ImageInputDto/VideoInputDto (api-reference/media/create.md).
  int? seed;

  /// Тип модели ('video' и т.п.); null — тип не задан (авто).
  String? type;

  /// Достоверность данных.
  String confidence;

  /// true — параметры заданы пользователем (override), а не каталогом.
  bool isUserDefined;

  /// Создаёт собственные изменяемые копии переданных списков.
  ModelParameters({
    List<String>? aspectRatios,
    DurationRange? durations,
    List<String>? resolutions,
    List<String>? sizes,
    List<String>? qualities,
    List<String>? constraints,
    this.seed,
    this.type,
    this.confidence = 'low',
    this.isUserDefined = false,
  })  : aspectRatios = List<String>.of(aspectRatios ?? const <String>[]),
        durations = durations == null
            ? null
            : DurationRange(
                min: durations.min,
                max: durations.max,
                defaultValue: durations.defaultValue,
                discrete: durations.discrete,
              ),
        resolutions = List<String>.of(resolutions ?? const <String>[]),
        sizes = List<String>.of(sizes ?? const <String>[]),
        qualities = List<String>.of(qualities ?? const <String>[]),
        constraints = List<String>.of(constraints ?? const <String>[]);

  /// Пустая спецификация: данных о параметрах нет.
  factory ModelParameters.unknown({String confidence = 'low'}) =>
      ModelParameters(confidence: confidence, isUserDefined: false);

  /// Есть ли у модели хоть один настраиваемый параметр.
  /// Заданный пользователем seed тоже считается параметром.
  bool get hasAny =>
      aspectRatios.isNotEmpty ||
      (durations != null && !durations!.isEmpty) ||
      resolutions.isNotEmpty ||
      sizes.isNotEmpty ||
      qualities.isNotEmpty ||
      seed != null;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'aspectRatios': <String>[...aspectRatios],
        if (durations != null) 'durations': durations!.toJson(),
        'resolutions': <String>[...resolutions],
        'sizes': <String>[...sizes],
        'qualities': <String>[...qualities],
        'constraints': <String>[...constraints],
        if (seed != null) 'seed': seed,
        if (type != null) 'type': type,
        'confidence': confidence,
        'isUserDefined': isUserDefined,
      };

  /// Терпимый разбор: отсутствующие поля -> пустые значения,
  /// битые элементы пропускаются. Старые override без ключа 'seed'
  /// разбираются как seed == null (M1: round-trip не ломается).
  factory ModelParameters.fromJson(Map<String, dynamic> j) {
    List<String> strings(Object? raw) {
      if (raw is! List) return <String>[];
      return <String>[
        for (final e in raw)
          if (e != null) e.toString(),
      ];
    }

    DurationRange? durations;
    final rawDur = j['durations'];
    if (rawDur is Map) {
      try {
        final dr = DurationRange.fromJson(Map<String, dynamic>.from(rawDur));
        if (!dr.isEmpty) durations = dr;
      } catch (_) {
        durations = null;
      }
    }
    return ModelParameters(
      aspectRatios: strings(j['aspectRatios']),
      durations: durations,
      resolutions: strings(j['resolutions']),
      sizes: strings(j['sizes']),
      qualities: strings(j['qualities']),
      constraints: strings(j['constraints']),
      seed: (j['seed'] as num?)?.toInt(),
      type: (j['type'] as String?),
      confidence: (j['confidence'] as String?) ?? 'low',
      isUserDefined: j['isUserDefined'] == true,
    );
  }
}
