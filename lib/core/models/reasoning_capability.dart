// Copyright (c) 2026 Minkail. All rights reserved.

/// Уровни размышлений (Reasoning Effort), поддерживаемые моделью,
/// по данным каталога провайдера (OpenRouter: reasoning.supported_efforts).
class ReasoningCapability {
  /// Поддерживаемые уровни ('max', 'high', 'low', 'none' ...).
  final List<String> supportedEfforts;

  /// Уровень по умолчанию ('medium' и т.п.); '' — не сообщён.
  final String defaultEffort;

  /// true — уровень 'none' модели запрещён (размышления обязательны).
  final bool mandatory;

  const ReasoningCapability({
    this.supportedEfforts = const <String>[],
    this.defaultEffort = 'medium',
    this.mandatory = false,
  });

  /// Разрешён ли уровень 'none' (выключенные размышления).
  bool get allowsNone => supportedEfforts.contains('none');

  /// Поддерживает ли модель размышления вообще (есть хоть один уровень).
  bool get hasEfforts => supportedEfforts.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'supportedEfforts': <String>[...supportedEfforts],
        'defaultEffort': defaultEffort,
        'mandatory': mandatory,
      };

  /// Терпимый разбор: битые элементы пропускаются, разбор не роняет код.
  factory ReasoningCapability.fromJson(Map<String, dynamic> j) {
    final raw = j['supportedEfforts'];
    final efforts = <String>[
      if (raw is List)
        for (final e in raw)
          if (e != null && e.toString().trim().isNotEmpty)
            e.toString().trim(),
    ];
    final def = j['defaultEffort'];
    return ReasoningCapability(
      supportedEfforts: efforts,
      defaultEffort: def is String ? def.trim() : 'medium',
      mandatory: j['mandatory'] == true,
    );
  }

  /// Fallback для моделей без данных в кэше: базовые уровни,
  /// 'none' разрешён (mandatory: false).
  static const ReasoningCapability standard = ReasoningCapability(
    supportedEfforts: <String>['off', 'medium', 'high'],
    defaultEffort: 'medium',
    mandatory: false,
  );

  @override
  String toString() =>
      'ReasoningCapability($supportedEfforts, def: $defaultEffort, '
      'mandatory: $mandatory)';
}

/// L12-routerai-reasoning-toggle: тумблер мышления RouterAI.
///
/// RouterAI не отдаёт метаданные уровней reasoning по моделям
/// (специалист подтвердил 2026-12-18): в каталоге только факт
/// поддержки — 'reasoning' в supported_parameters, уровней нет.
/// Проба показала: reasoning:{}, {enabled:true} и
/// include_reasoning:true дают 0 символов мышления, работает
/// только явный effort. Решение Tedd (2026-12-15, подтверждено
/// 2026-12-18): простой тумблер вкл/выкл без уровней в UI;
/// вкл -> effort "medium", выкл -> effort "none". Это единственное
/// место, где приложение подставляет своё значение вместо каталога.
///
/// Модели с уровнями в каталоге (Polza и др.) тумблер не получают —
/// у них чипсы уровней как были. Модель без reasoning в
/// supported_parameters тумблера не показывает. Mandatory RouterAI
/// не сообщает: если модель думает и при "none", блок мышления
/// честно виден на экране.
abstract final class ReasoningToggle {
  /// Effort включённого тумблера.
  static const String onEffort = 'medium';

  /// Effort выключенного тумблера.
  static const String offEffort = 'none';

  /// Применим ли тумблер: только RouterAI, reasoning заявлен в
  /// supported_parameters, уровней в каталоге нет.
  static bool appliesTo({
    required bool isRouterAi,
    required List<String> supportedParams,
    required bool hasCatalogLevels,
  }) {
    if (!isRouterAi || hasCatalogLevels) return false;
    for (final p in supportedParams) {
      final v = p.trim().toLowerCase();
      if (v == 'reasoning' || v == 'reasoning_effort') return true;
    }
    return false;
  }

  /// Включён ли тумблер при сохранённом выборе модели.
  /// По умолчанию (выбора нет) — включён: мышление видно сразу.
  static bool isOn(String? saved) =>
      (saved ?? '').trim().toLowerCase() != offEffort;

  /// Effort для payload по состоянию тумблера.
  static String effortFor(bool on) => on ? onEffort : offEffort;

  /// Effort по сохранённому выбору ('none' — выкл, иначе вкл).
  static String effortForSaved(String? saved) => effortFor(isOn(saved));
}
