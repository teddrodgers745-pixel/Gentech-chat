// Copyright (c) 2026 Minkail. All rights reserved.

import '../models/gen_error.dart';
import '../models/message_part.dart';
import '../models/tool_media.dart';

/// Событие генерации, приходящее из [GenerationExecutor] потоковым
/// образом. Sealed-тип: обработка switch исчерпывающая без default —
/// новые виды событий добавляются явно.
sealed class GenerationEvent {
  const GenerationEvent();
}

/// Дельта текста и/или размышлений модели. Поля дополняются
/// накопительно вызывающей стороной.
class GenerationDelta extends GenerationEvent {
  final String content;
  final String reasoning;

  const GenerationDelta({this.content = '', this.reasoning = ''});

  /// Пустая дельта ничего не меняет в интерфейсе.
  bool get isEmpty => content.isEmpty && reasoning.isEmpty;
}

/// Модель запросила вызов инструмента: начинается выполнение.
class ToolCallStarted extends GenerationEvent {
  final String name;
  final String arguments;

  const ToolCallStarted({required this.name, this.arguments = ''});
}

/// Выполнение инструмента завершилось (успешно либо с ошибкой).
class ToolCallFinished extends GenerationEvent {
  final String name;
  final String result;
  final bool ok;

  /// Медиа-результат инструмента (image/video/audio), если модель
  /// по каталогу оказалась медиа-моделью; null — инструмент текстовый
  /// либо результата нет. Потребитель материализует в медиа-часть.
  final List<ToolMedia>? media;

  const ToolCallFinished({
    required this.name,
    required this.ok,
    this.result = '',
    this.media,
  });
}

/// Пришли источники ответа (citations/annotations) — URL, найденные
/// серверным инструментом провайдера (polza:web_search / polza:web_fetch),
/// нативной моделью или моделью-инструментом. Список уже дедуплицирован;
/// порядок сохраняется. Потребитель (чат-сцена) складывает их в
/// TextPart.sources и показывает в блоке «Источники».
class SourcesReceived extends GenerationEvent {
  final List<String> sources;

  const SourcesReceived({required this.sources});

  @override
  String toString() => 'SourcesReceived(${sources.length})';
}

/// Генерация завершена ошибкой; текст готов для показа пользователю.
/// Прилетает последним событием, после неё поток закрывается.
class GenerationFailure extends GenerationEvent {
  final GenError error;

  /// Идентификатор асинхронной задачи, к которой относится ошибка
  /// ('' — ошибка не привязана к конкретной задаче).
  final String jobId;

  const GenerationFailure(this.error, {this.jobId = ''});

  @override
  String toString() => 'GenerationFailure(${error.code})';
}

/// Прогресс асинхронной задачи (генерация видео и т.п.): процент 0..100.
class GenProgress extends GenerationEvent {
  final String jobId;
  final double percent;

  /// true — сервер не сообщил числовой прогресс, но задача «в процессе»:
  /// интерфейс показывает неопределённую индикацию вместо процента.
  final bool indeterminate;

  /// Диагностика зависшей задачи: последние события исполнителя
  /// ('create: ...', 'poll N (http=X): ...') и путь JSONL-файла
  /// с полным журналом. null — диагностика недоступна.
  final List<String>? debugSnippets;
  final String? debugLogPath;

  const GenProgress({
    required this.jobId,
    required this.percent,
    this.indeterminate = false,
    this.debugSnippets,
    this.debugLogPath,
  });
}

/// Асинхронная задача завершена: артефакт готов. Заполнен локальный путь
/// (файл сохранён через ArtifactMaterializer) либо удалённая ссылка.
class GenCompleted extends GenerationEvent {
  final String jobId;
  final String localPath;
  final String remoteUrl;

  /// Фактическая стоимость генерации — usage из ответа задачи
  /// (GET /v1/media/{id}: cost_rub/cost, input_tokens/output_tokens),
  /// разобранный через MessageCost.fromUsage (J1-media-cost).
  /// null — провайдер не сообщил usage; контракт R4: неизвестная сумма
  /// не подменяется нулём, интерфейс показывает «Стоимость неизвестна».
  final MessageCost? cost;

  /// Вид задачи ('image' | 'video' | 'audio', '' — не указан).
  ///
  /// I1-image-job-persistence: GenCompleted от возобновлённой картинки
  /// ОБЯЗАН донести до чата вид задачи — медиа-часть должна получить
  /// картинку (ImagePart), а не видео. '' трактуется как видео:
  /// все существующие потребители продолжают работать как раньше.
  final String kind;

  const GenCompleted({
    required this.jobId,
    this.localPath = '',
    this.remoteUrl = '',
    this.cost,
    this.kind = '',
  });
}

/// Позднее обновление стоимости уже доставленного результата.
///
/// L10-audio-result-cost: сохранённое аудио (файл уже материализован и
/// показано в чате) не должно ждать GET стоимости: GenCompleted уходит
/// сразу с `cost == null`, а если GET /generation завершился позже и
/// вернул документированный `total_cost`, приходит это событие. Потребитель
/// применяет сумму к AudioPart ИДЕМПОТЕНТНО: итог чата увеличивается ровно
/// один раз, повтор того же события ничего не меняет. Повтор запроса
/// стоимости — только GET по сохранённому X-Generation-Id, без нового
/// POST /audio/speech (новой генерации и нового списания нет).
class GenCostUpdated extends GenerationEvent {
  /// X-Generation-Id, к которому относится стоимость.
  final String jobId;

  /// Подтверждённая стоимость (документированное поле total_cost, рубли).
  final MessageCost cost;

  const GenCostUpdated({required this.jobId, required this.cost});

  @override
  String toString() => 'GenCostUpdated($jobId: ${cost.formatted})';
}

/// V8-video-show-immediately: локальный файл готов после ФОНОВОГО
/// скачивания. Чат подменяет VideoPart.fromUrl на VideoPart.fromPath
/// в ТОЙ ЖЕ части ТОГО ЖЕ сообщения (без дублей, без нового сообщения,
/// без сброса jobId/снимка). Стоимость повторно не списывается и не
/// пересчитывается — она уже была в первом GenCompleted; поле [cost]
/// донесено, чтобы замена части не потеряла строку стоимости.
/// После сбоя/таймаута скачивания событие НЕ приходит — видео остаётся
/// играемым по ссылке.
class MediaLocalReady extends GenerationEvent {
  final String jobId;
  final String localPath;

  /// Ссылка, по которой видео было показано в GenCompleted
  /// (для сопоставления на стороне потребителя).
  final String remoteUrl;

  /// Та же стоимость, что и в соответствующем GenCompleted.
  final MessageCost? cost;

  const MediaLocalReady({
    required this.jobId,
    required this.localPath,
    this.remoteUrl = '',
    this.cost,
  });

  @override
  String toString() => 'MediaLocalReady($jobId)';
}
