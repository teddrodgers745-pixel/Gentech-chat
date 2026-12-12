// Copyright (c) 2026 Minkail. All rights reserved.

/// Результат генерации, сохранённый как отдельный артефакт:
/// изображение или видео, полученное от модели (либо ещё только
/// запрошенное). Ссылается на локальный файл и/или удалённый URL.
class Artifact {
  /// Виды артефактов.
  static const String kindImage = 'image';
  static const String kindVideo = 'video';

  /// Файл, созданный моделью (блок ```lang name=... в ответе),
  /// сохранённый в Documents/GenTech/files/.
  static const String kindFile = 'file';

  /// Уникальный идентификатор артефакта.
  final String id;

  /// Вид артефакта: 'image' либо 'video' ([kindImage] / [kindVideo]).
  final String kind;

  /// Путь к файлу на устройстве; '' — файл ещё не сохранён.
  final String localPath;

  /// Ссылка на ресурс у провайдера; '' — ссылки нет.
  final String remoteUrl;

  /// Промпт, по которому артефакт был сгенерирован.
  final String prompt;

  /// Идентификатор модели, создавшей артефакт.
  final String modelId;

  /// Предварительная оценка стоимости генерации. Значение выражено
  /// в РУБЛЯХ каталога провайдеров (A2-10/R-COST-1: цены Polza и
  /// RouterAI в каталоге — рубли, фактическое списание подтверждено
  /// usage с cost_rub); null — нет оценки. Поле сохраняет прежнее имя
  /// `cost` для совместимости: переименование сломало бы сохранённые
  /// артефакты (round-trip по toJson/fromJson).
  final double? cost;

  /// Момент создания артефакта.
  final DateTime createdAt;

  Artifact({
    required this.id,
    this.kind = kindImage,
    this.localPath = '',
    this.remoteUrl = '',
    this.prompt = '',
    this.modelId = '',
    this.cost,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  /// Есть ли локальная копия файла.
  bool get hasLocalFile => localPath.trim().isNotEmpty;

  /// Есть ли удалённая ссылка.
  bool get hasRemoteUrl => remoteUrl.trim().isNotEmpty;

  /// Чем можно открыть артефакт прямо сейчас.
  bool get isViewable => hasLocalFile || hasRemoteUrl;

  /// Человекочитаемая подпись вида артефакта.
  String get kindLabel => kind == kindVideo
      ? 'видео'
      : kind == kindFile
          ? 'файл'
          : 'изображение';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'kind': kind,
        'localPath': localPath,
        'remoteUrl': remoteUrl,
        'prompt': prompt,
        'modelId': modelId,
        'cost': cost,
        'createdAt': createdAt.toIso8601String(),
      };

  factory Artifact.fromJson(Map<String, dynamic> j) {
    final rawKind = ((j['kind'] as String?) ?? kindImage).trim();
    return Artifact(
      id: (j['id'] as String?) ?? '',
      kind: rawKind == kindVideo
          ? kindVideo
          : rawKind == kindFile
              ? kindFile
              : kindImage,
      localPath: (j['localPath'] as String?) ?? '',
      remoteUrl: (j['remoteUrl'] as String?) ?? '',
      prompt: (j['prompt'] as String?) ?? '',
      modelId: (j['modelId'] as String?) ?? '',
      cost: (j['cost'] as num?)?.toDouble(),
      createdAt:
          DateTime.tryParse((j['createdAt'] as String?) ?? '') ??
              DateTime.now(),
    );
  }

  /// Копия с заменой отдельных полей.
  Artifact copyWith({
    String? kind,
    String? localPath,
    String? remoteUrl,
    String? prompt,
    String? modelId,
    double? cost,
    DateTime? createdAt,
  }) {
    return Artifact(
      id: id,
      kind: kind ?? this.kind,
      localPath: localPath ?? this.localPath,
      remoteUrl: remoteUrl ?? this.remoteUrl,
      prompt: prompt ?? this.prompt,
      modelId: modelId ?? this.modelId,
      cost: cost ?? this.cost,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  bool operator ==(Object other) => identical(this, other) ||
      (other is Artifact && other.id == id);

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'Artifact($id, $kind)';
}
