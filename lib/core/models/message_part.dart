import '../utils/currency_format.dart';
import 'gen_error.dart';

/// Часть составного сообщения: то, из чего состоит пользовательский запрос
/// или ответ модели. Базовый sealed-тип гарантирует, что switch по частям
/// будет исчерпывающим без default — новые типы добавляются явно.
sealed class MessagePart {
  const MessagePart();

  /// Краткая человекочитаемая подпись части (для отладки и будущих UI).
  String get label;
}

/// Стоимость ответа модели: сумма, валюта и счётчики токенов.
/// Данные приходят из статистики использования (usage) провайдера,
/// которую ChatService отдаёт в [StreamChunk.usage] при стриминге
/// (stream_options.include_usage) и в непотоковом ответе.
class MessageCost {
  /// Стоимость ответа в валюте [currency]; null — провайдер не сообщил
  /// сумму (известны только счётчики токенов). Неизвестная сумма НЕ
  /// заменяется нулём и НЕ переводится в другую валюту наугад:
  /// «нет данных» и «ноль» — разные вещи (R4/R6, честная стоимость).
  final double? cost;

  /// Код валюты ('USD', 'RUB' ...). Пустая строка — валюта неизвестна
  /// либо противоречива (суммы раундов в разных валютах не складываются).
  /// Пустая валюта НЕ означает 'USD'.
  final String currency;

  /// Токены входа (промпт).
  final int promptTokens;

  /// Токены выхода (ответ модели).
  final int completionTokens;

  /// L10-money-format: происхождение суммы. true — сумма получена из
  /// ПРЕДВАРИТЕЛЬНОЙ ОЦЕНКИ каталога (CostEstimator): это прогноз,
  /// а не списание — строка помечается «(оценка)» в интерфейсе и такая
  /// сумма НЕ увеличивает фактический итог чата. false — фактическая
  /// стоимость из usage провайдера. В хранилище признак пишется всегда
  /// ('isEstimate'); записи, сохранённые до L10 (без признака),
  /// читаются как факты — отличить их в данных невозможно, но новый код
  /// оценки в фактический итог больше не добавляет.
  final bool isEstimate;

  /// L51-cost-honesty: итог ЧАСТИЧНЫЙ — часть платных раундов не
  /// сообщила сумму, известная часть показана как «от X ₽», а не как
  /// полный итог. false — все раунды сообщили сумму (подтверждённый
  /// итог, включая подтверждённый ноль).
  final bool isPartial;

  /// L22-routerai-chat-cost: диагностика происхождения/отсутствия суммы
  /// (без секретов), показывается долгим нажатием на строку стоимости.
  final String diagnostic;

  const MessageCost({
    this.cost,
    this.currency = '',
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.isEstimate = false,
    this.isPartial = false,
    this.diagnostic = '',
  });

  /// Символ валюты для интерфейса. Известная валюта не выдумывается:
  /// пустая (неизвестная) валюта даёт пустой символ, а не доллар.
  String get symbol {
    final cur = currency.trim().toUpperCase();
    if (cur == 'RUB') return '₽';
    if (cur == 'USD') return r'$';
    return cur;
  }

  /// Сумма в формате интерфейса по ЕДИНОЙ политике L10-money-format
  /// (см. [CurrencyFormat.amountText]): суммы от 0,01 — ровно два
  /// знака ('0,86 ₽'), меньше — до четырёх ('0,0012 ₽'), ноль в
  /// округлении — '< 0,0001 ₽', фактический ноль — '0,00 ₽'. Хранилище
  /// при этом сохраняет исходное число без округления — округляется
  /// только отображение. Стоимость неизвестна (null) — возвращается
  /// 'Стоимость неизвестна', ноль не подставляется.
  ///
  /// L10-money-format-heal2: признак оценки ставится ПОСЛЕ валюты —
  /// '1,25 ₽ (оценка)', а не '1.25 (оценка) ₽': сумма с валютой
  /// читается как единое число, пометка относится ко всей строке.
  String get formatted {
    final c = cost;
    if (c == null) return 'Стоимость неизвестна';
    final text = CurrencyFormat.amountText(c);
    final sym = symbol;
    final withSymbol = sym.isEmpty ? text : '$text $sym';
    if (isEstimate) return '$withSymbol (оценка)';
    return isPartial ? 'от $withSymbol' : withSymbol;
  }

  /// Всего токенов (вход + выход).
  int get totalTokens => promptTokens + completionTokens;

  Map<String, dynamic> toJson() => {
        'cost': cost,
        'currency': currency,
        'promptTokens': promptTokens,
        'completionTokens': completionTokens,
        // L10: признак происхождения пишется всегда — сохранённая
        // оценка не выдаётся за фактическое списание при чтении.
        'isEstimate': isEstimate,
        if (isPartial) 'isPartial': true,
        if (diagnostic.isNotEmpty) 'diagnostic': diagnostic,
      };

  /// Терпимый разбор сохранённой стоимости: отсутствие полей не
  /// подменяется значениями по умолчанию (cost не становится 0,
  /// валюта не становится 'USD') — нулевое списание и неизвестная
  /// сумма различимы. Признак оценки ('isEstimate') читается, если он
  /// был записан; у записей до L10 его нет — они читаются как факты.
  factory MessageCost.fromJson(Map j) => MessageCost(
        cost: _num(j['cost']),
        currency: j['currency'] is String
            ? (j['currency'] as String).trim()
            : '',
        promptTokens: _num(j['promptTokens'])?.toInt() ?? 0,
        completionTokens: _num(j['completionTokens'])?.toInt() ?? 0,
        isEstimate: j['isEstimate'] == true,
        isPartial: j['isPartial'] == true,
        diagnostic:
            j['diagnostic'] is String ? j['diagnostic'] as String : '',
      );

  /// Разбор статистики использования провайдера.
  ///
  /// Если присутствует cost_rub, это фактическая сумма в рублях и она
  /// имеет приоритет над cost/total_cost, а валюта — 'RUB'. Сумма без
  /// валюты провайдера ('cost' без 'currency') не считается долларом:
  /// валюта остаётся пустой. Для ответов без cost_rub прежний порядок
  /// разбора сохранён. Результат — ФАКТ (isEstimate == false): usage
  /// сообщает уже списанную сумму (доки Polza, Usage Accounting).
  ///
  /// R-COST-1: параметр [providerCurrency] фиксирует валюту провайдера,
  /// когда ответ не сообщает её сам. Ответы routerai.ru считают
  /// в рублях, но поле currency в usage не передают — слой, знающий
  /// подключение, передаёт 'RUB'. Подстановка применяется ТОЛЬКО когда
  /// ни cost_rub, ни currency в usage нет: явно указанная
  /// провайдером валюта всегда приоритетна. Пустой/незаданный параметр — прежнее
  /// поведение (валюта остаётся пустой и НЕ считается долларом).
  ///
  /// J1-media-cost: медиа-ответы (GET /v1/media/{id}) сообщают токены
  /// ключами input_tokens/output_tokens (MediaUsagePresenter), а не
  /// prompt_tokens/completion_tokens. Эти ключи читаются как запасные:
  /// для текстовых ответов ничего не меняется, для медиа счётчики
  /// токенов перестают молча теряться.
  static MessageCost? fromUsage(Map? usage, {String? providerCurrency}) {
    final u = usage;
    if (u == null) return null;
    final costRub = _num(u['cost_rub']);
    final cost = costRub ?? _num(u['cost']) ?? _num(u['total_cost']);
    final prompt =
        (_num(u['prompt_tokens']) ?? _num(u['input_tokens']))?.toInt() ?? 0;
    final completion =
        (_num(u['completion_tokens']) ?? _num(u['output_tokens']))?.toInt() ??
            0;
    final diagnostic =
        u['_cost_diag'] is String ? (u['_cost_diag'] as String).trim() : '';
    if (cost == null &&
        prompt == 0 &&
        completion == 0 &&
        diagnostic.isEmpty) {
      return null;
    }
    final rawCurrency = u['currency'] is String
        ? (u['currency'] as String).trim()
        : '';
    final providerCur = (providerCurrency ?? '').trim().toUpperCase();
    final currency = costRub != null
        ? 'RUB'
        : rawCurrency.isNotEmpty
            ? rawCurrency
            : providerCur;
    return MessageCost(
      cost: cost,
      currency: currency,
      promptTokens: prompt,
      completionTokens: completion,
      diagnostic: diagnostic,
    );
  }

  /// Рекурсивно ищет карту usage в ответе провайдера (верхний уровень
  /// либо вложенные контейнеры вроде data). null — usage нет.
  /// Документация Polza (GET /v1/media/{id}, POST /v1/media): usage —
  /// объект MediaUsagePresenter с cost_rub/cost, input_tokens и т.д.
  static Map<String, dynamic>? findUsageIn(Object? node, [int depth = 0]) {
    if (node is Map && depth <= 8) {
      final u = node['usage'];
      if (u is Map) return Map<String, dynamic>.from(u);
      for (final entry in node.entries) {
        final r = findUsageIn(entry.value, depth + 1);
        if (r != null) return r;
      }
    }
    if (node is List && depth <= 8) {
      for (final e in node) {
        final r = findUsageIn(e, depth + 1);
        if (r != null) return r;
      }
    }
    return null;
  }

  static double? _num(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim().replaceAll(',', '.'));
    return null;
  }
}

/// Текстовая часть сообщения.
class TextPart extends MessagePart {
  final String text;

  /// Стоимость ответа (из usage провайдера); null — стоимости нет.
  final MessageCost? cost;

  /// Ссылки-источники из ответа провайдера (citations/annotations).
  /// Пустой список — источников нет.
  final List<String> sources;

  const TextPart(this.text, {this.cost, this.sources = const <String>[]});

  @override
  String get label => text.trim().isEmpty ? '(пустой текст)' : text;

  @override
  String toString() => 'TextPart(${text.length} chars)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TextPart && other.text == text && other.cost == cost);

  @override
  int get hashCode => Object.hash(text, cost);
}

/// Изображение: либо локальный файл (путь на устройстве), либо ссылка
/// (например, data URL либо https-адрес). По договорённости ровно один
/// источник должен быть задан; конструкторы .fromPath/.fromUrl это
/// гарантируют, явная проверка в assert невозможна в const-конструкторе.
class ImagePart extends MessagePart {
  final String? localPath;
  final String? remoteUrl;

  /// Фактическая стоимость генерации изображения (usage ответа задачи
  /// GET /v1/media/{id}, J1-media-cost); null — провайдер не сообщил
  /// usage. Контракт R4: неизвестная сумма не подменяется нулём.
  final MessageCost? cost;

  const ImagePart({this.localPath, this.remoteUrl, this.cost});

  /// Удобный конструктор для файла на устройстве.
  const ImagePart.fromPath(String path, {this.cost})
      : localPath = path,
        remoteUrl = null;

  /// Удобный конструктор для ссылки (data URL либо https).
  const ImagePart.fromUrl(String url, {this.cost})
      : localPath = null,
        remoteUrl = url;

  /// Задан ли локальный источник (иначе считается, что ссылка).
  bool get isLocal => (localPath ?? '').isNotEmpty;

  /// Копия части с заменой отдельных полей; null-аргумент означает
  /// «оставить прежнее значение».
  ImagePart copyWith({
    String? localPath,
    String? remoteUrl,
    MessageCost? cost,
  }) =>
      ImagePart(
        localPath: localPath ?? this.localPath,
        remoteUrl: remoteUrl ?? this.remoteUrl,
        cost: cost ?? this.cost,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'localPath': localPath,
        'remoteUrl': remoteUrl,
        if (cost != null) 'cost': cost!.toJson(),
      };

  /// Терпимый разбор сохранённой части: незнакомые/отсутствующие поля
  /// не подменяются выдуманными значениями.
  factory ImagePart.fromJson(Map j) {
    final rawCost = j['cost'];
    return ImagePart(
      localPath: j['localPath'] is String ? j['localPath'] as String : null,
      remoteUrl: j['remoteUrl'] is String ? j['remoteUrl'] as String : null,
      cost: rawCost is Map ? MessageCost.fromJson(rawCost) : null,
    );
  }

  @override
  String get label =>
      isLocal ? 'изображение: $localPath' : 'изображение: $remoteUrl';

  @override
  String toString() => 'ImagePart(${isLocal ? localPath : remoteUrl})';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ImagePart &&
          other.localPath == localPath &&
          other.remoteUrl == remoteUrl &&
          other.cost == cost);

  @override
  int get hashCode => Object.hash(localPath, remoteUrl, cost);
}

/// Видео-фрагмент: локальный файл либо ссылка, как у [ImagePart].
class VideoPart extends MessagePart {
  final String? localPath;
  final String? remoteUrl;

  /// Фактическая стоимость генерации видео (usage ответа задачи
  /// GET /v1/media/{id}, J1-media-cost); null — провайдер не сообщил
  /// usage. Контракт R4: неизвестная сумма не подменяется нулём.
  final MessageCost? cost;

  const VideoPart({this.localPath, this.remoteUrl, this.cost});

  /// Удобный конструктор для файла на устройстве.
  const VideoPart.fromPath(String path, {this.cost})
      : localPath = path,
        remoteUrl = null;

  /// Удобный конструктор для ссылки.
  const VideoPart.fromUrl(String url, {this.cost})
      : localPath = null,
        remoteUrl = url;

  /// Задан ли локальный источник (иначе считается, что ссылка).
  bool get isLocal => (localPath ?? '').isNotEmpty;

  /// Копия части с заменой отдельных полей; null-аргумент означает
  /// «оставить прежнее значение».
  VideoPart copyWith({
    String? localPath,
    String? remoteUrl,
    MessageCost? cost,
  }) =>
      VideoPart(
        localPath: localPath ?? this.localPath,
        remoteUrl: remoteUrl ?? this.remoteUrl,
        cost: cost ?? this.cost,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'localPath': localPath,
        'remoteUrl': remoteUrl,
        if (cost != null) 'cost': cost!.toJson(),
      };

  /// Терпимый разбор сохранённой части: незнакомые/отсутствующие поля
  /// не подменяются выдуманными значениями.
  factory VideoPart.fromJson(Map j) {
    final rawCost = j['cost'];
    return VideoPart(
      localPath: j['localPath'] is String ? j['localPath'] as String : null,
      remoteUrl: j['remoteUrl'] is String ? j['remoteUrl'] as String : null,
      cost: rawCost is Map ? MessageCost.fromJson(rawCost) : null,
    );
  }

  @override
  String get label => isLocal ? 'видео: $localPath' : 'видео: $remoteUrl';

  @override
  String toString() => 'VideoPart(${isLocal ? localPath : remoteUrl})';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VideoPart &&
          other.localPath == localPath &&
          other.remoteUrl == remoteUrl &&
          other.cost == cost);

  @override
  int get hashCode => Object.hash(localPath, remoteUrl, cost);
}

/// Аудио-фрагмент: синтезированная озвучка (TTS) либо аудио по ссылке.
/// Отдельный тип части нужен, чтобы чат не подменял аудио видеоплеером:
/// UI рисует аудиокарточку (play/pause, длительность, сохранение, share)
/// без чёрного видеополотна.
///
/// [generationId] — X-Generation-Id ответа POST /audio/speech (он же
/// `jobId` GenCompleted). Хранится, чтобы позднее/повторно запросить
/// стоимость (`GET /generation?id=...`) без создания новой генерации.
class AudioPart extends MessagePart {
  final String? localPath;
  final String? remoteUrl;

  /// Фактическая стоимость озвучки (GET /generation -> total_cost, рубли);
  /// null — стоимость честно неизвестна (не ноль).
  final MessageCost? cost;

  /// Идентификатор генерации у провайдера (X-Generation-Id). Пустая
  /// строка — идентификатор не пришёл (повтор стоимости невозможен).
  final String generationId;

  const AudioPart({
    this.localPath,
    this.remoteUrl,
    this.cost,
    this.generationId = '',
  });

  /// Удобный конструктор для файла на устройстве.
  const AudioPart.fromPath(
    String path, {
    this.cost,
    this.generationId = '',
  })  : localPath = path,
        remoteUrl = null;

  /// Удобный конструктор для ссылки (https/data).
  const AudioPart.fromUrl(
    String url, {
    this.cost,
    this.generationId = '',
  })  : localPath = null,
        remoteUrl = url;

  /// Задан ли локальный источник (иначе считается, что ссылка).
  bool get isLocal => (localPath ?? '').isNotEmpty;

  /// Копия части с заменой отдельных полей; null-аргумент означает
  /// «оставить прежнее значение».
  AudioPart copyWith({
    String? localPath,
    String? remoteUrl,
    MessageCost? cost,
    String? generationId,
  }) =>
      AudioPart(
        localPath: localPath ?? this.localPath,
        remoteUrl: remoteUrl ?? this.remoteUrl,
        cost: cost ?? this.cost,
        generationId: generationId ?? this.generationId,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'localPath': localPath,
        'remoteUrl': remoteUrl,
        if (cost != null) 'cost': cost!.toJson(),
        if (generationId.trim().isNotEmpty)
          'generationId': generationId.trim(),
      };

  /// Терпимый разбор сохранённой части: незнакомые/отсутствующие поля
  /// не подменяются выдуманными значениями.
  factory AudioPart.fromJson(Map j) {
    final rawCost = j['cost'];
    return AudioPart(
      localPath: j['localPath'] is String ? j['localPath'] as String : null,
      remoteUrl: j['remoteUrl'] is String ? j['remoteUrl'] as String : null,
      cost: rawCost is Map
          ? MessageCost.fromJson(Map<String, dynamic>.from(rawCost))
          : null,
      generationId: j['generationId'] is String
          ? (j['generationId'] as String).trim()
          : '',
    );
  }

  @override
  String get label => isLocal ? 'аудио: $localPath' : 'аудио: $remoteUrl';

  @override
  String toString() => 'AudioPart(${isLocal ? localPath : remoteUrl})';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AudioPart &&
          other.localPath == localPath &&
          other.remoteUrl == remoteUrl &&
          other.cost == cost &&
          other.generationId == generationId);

  @override
  int get hashCode => Object.hash(localPath, remoteUrl, cost, generationId);
}

/// Часть, которая ещё «в процессе»: например, вложение выбрано, но его
/// содержимое ещё не прочитано, либо выполняется асинхронная задача
/// генерации (видео) с прогрессом и идентификатором у провайдера.
class PendingPart extends MessagePart {
  /// Локальный путь файла, который обрабатывается (если известен).
  final String? localPath;

  /// Понятное имя (имя файла либо подпись операции).
  final String name;

  /// Идентификатор асинхронной задачи у провайдера ('' — пока не известен).
  final String jobId;

  /// Прогресс задачи в процентах (0..100).
  final double progress;

  /// true — провайдер не сообщил числовой прогресс, но задача «в
  /// процессе»: интерфейс должен показывать неопределённую индикацию,
  /// а не выдуманный процент (R6, п.8). По умолчанию false — процент
  /// известен и лежит в [progress].
  final bool indeterminate;

  /// Диагностика зависшей задачи (показ в карточке — этап 2):
  /// последние события исполнителя ('create: ...',
  /// 'poll N (http=X): ...', 'file: ') и путь JSONL-файла.
  final List<String>? debugSnippets;

  /// Путь к debug-файлу задачи; null — диагностика недоступна.
  final String? debugLogPath;

  const PendingPart({
    required this.name,
    this.localPath,
    this.jobId = '',
    this.progress = 0,
    this.indeterminate = false,
    this.debugSnippets,
    this.debugLogPath,
  });

  @override
  String get label => 'в обработке: $name';

  @override
  String toString() => 'PendingPart($name, $jobId)';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PendingPart &&
          other.name == name &&
          other.localPath == localPath &&
          other.jobId == jobId);

  @override
  int get hashCode => Object.hash(name, localPath, jobId);
}

/// Часть-ошибка: генерация ответа завершилась ошибкой [GenError].
/// Хранит исходный промпт пользователя и параметры для повторной
/// попытки; отображается через ErrorBubble.
class ErrorPart extends MessagePart {
  final GenError error;

  /// Промпт, на который не удалось получить ответ (для «Повторить»).
  final String originalPrompt;

  /// Параметры повторной попытки (модель, температура и т.п.).
  final Map<String, dynamic> retryParams;

  const ErrorPart({
    required this.error,
    this.originalPrompt = '',
    this.retryParams = const {},
  });

  @override
  String get label => 'ошибка: ${error.code}';

  @override
  String toString() => 'ErrorPart(${error.code})';
}

/// Часть неизвестного приложению типа: встречается при чтении истории,
/// записанной более новой версией приложения (partSchemaVersion выше
/// текущей), либо содержащей незнакомый тип части. Метка типа ([kind])
/// и сырые данные ([raw]) сохраняются при повторной сериализации —
/// часть не превращается в пустой текст и не теряется (R6, п.7).
///
/// ОТДЕЛЬНЫЙ лист sealed-иерархии [MessagePart] (не подтип TextPart):
/// исчерпывающие switch по частям (MessageView._partsWidgets и другие)
/// обязаны иметь явную ветку `case UnknownPart():`. В ленте чата часть
/// не рендерится (данные сохраняются при round-trip), но теперь она
/// типизирована честно: `is TextPart` больше не ловит UnknownPart.
class UnknownPart extends MessagePart {
  /// Метка исходного типа части ('audio', 'video_url', ...).
  final String kind;

  /// Сырые данные части в том виде, как они были сохранены.
  final Map<String, dynamic> raw;

  const UnknownPart({this.kind = '', this.raw = const <String, dynamic>{}});

  @override
  String get label =>
      kind.isEmpty ? 'неизвестная часть' : 'неизвестная часть: $kind';

  @override
  String toString() => 'UnknownPart($kind)';
}
