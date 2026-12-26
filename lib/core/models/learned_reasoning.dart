// Copyright (c) 2026 Minkail. All rights reserved.

// L43-routerai-learned-levels: уровни мышления RouterAI из ошибок
// провайдера. Каталог RouterAI значений уровней не отдаёт (проверено
// Tedd из Termux 2026-12-26: 653 модели, только факт поддержки
// reasoning_effort в supported_parameters), зато ошибка называет
// список дословно:
//   reasoning_effort medium is not supported for this model,
//   supported values: [<ReasoningEffort.low: 'low'>,
//   <ReasoningEffort.high: 'high'>, <ReasoningEffort.max: 'max'>]
// Значения не выдумываются — их назвал сам провайдер, приложение
// запоминает список по провайдеру+модели и дальше показывает
// настоящие уровни вместо тумблера Вкл/Выкл.

/// Достаёт список поддерживаемых уровней из текста ошибки
/// провайдера. Пустой список — это не ошибка про reasoning_effort.
List<String> parseSupportedReasoningEfforts(String text) {
  if (!text.contains('reasoning_effort') ||
      !text.contains('supported values')) {
    return const <String>[];
  }
  final out = <String>[];
  void add(String v) {
    final t = v.trim().toLowerCase();
    if (t.isNotEmpty && !out.contains(t)) out.add(t);
  }

  for (final m
      in RegExp(r'ReasoningEffort\.([A-Za-z]+)').allMatches(text)) {
    add(m.group(1)!);
  }
  if (out.isEmpty) {
    // Запасной формат: supported values: ['low', 'high'].
    final tail = text.substring(text.indexOf('supported values'));
    for (final m in RegExp(r"""['"]([A-Za-z]+)['"]""").allMatches(tail)) {
      add(m.group(1)!);
    }
  }
  return out;
}

/// Шкала уровней для выбора ближайшего поддерживаемого.
const List<String> reasoningEffortScale = <String>[
  'none',
  'minimal',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];

/// Ближайший поддерживаемый уровень к [wanted] по шкале; при равной
/// дистанции — сверху (medium при low/high/max даёт high: тумблер
/// «Вкл» не должен тихо слабеть до low). null — список пуст либо
/// wanted='none' и none не поддерживается: тогда параметр не
/// слать вообще («По умолчанию»), а не подменять выключение
/// включённым мышлением.
String? nearestSupportedEffort(String wanted, List<String> supported) {
  if (supported.isEmpty) return null;
  final w = wanted.trim().toLowerCase();
  if (supported.contains(w)) return w;
  if (w == 'none' || w == 'off' || w == 'default' || w.isEmpty) {
    return null;
  }
  final wi = reasoningEffortScale.indexOf(w);
  if (wi < 0) return supported.first;
  String? best;
  var bestDist = 1 << 30;
  var bestAbove = false;
  for (final s in supported) {
    final si = reasoningEffortScale.indexOf(s);
    if (si < 0) continue;
    final dist = (si - wi).abs();
    final above = si > wi;
    if (dist < bestDist || (dist == bestDist && above && !bestAbove)) {
      best = s;
      bestDist = dist;
      bestAbove = above;
    }
  }
  return best ?? supported.first;
}

/// Ключ запомненных уровней: провайдер+модель. Провайдер — хост
/// baseUrl (routerai.ru), чтобы уровни не перетекали между
/// агрегаторами с одинаковыми id моделей.
String learnedReasoningKey(String baseUrl, String model) {
  var host = baseUrl.trim().toLowerCase();
  final uri = Uri.tryParse(host);
  if (uri != null && uri.host.isNotEmpty) host = uri.host;
  return '$host|${model.trim()}';
}

/// Уровни для UI запомненной модели: «По умолчанию» (параметр не
/// шлётся) первым, если none провайдер не поддерживает; дальше
/// список провайдера в исходном порядке. none показывается как
/// есть и никогда не переименовывается в off.
List<String> learnedReasoningUiLevels(List<String> supported) {
  if (supported.isEmpty) return const <String>[];
  return <String>[
    if (!supported.contains('none')) 'default',
    ...supported,
  ];
}
