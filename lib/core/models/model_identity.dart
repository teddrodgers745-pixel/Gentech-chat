// Copyright (c) 2026 Minkail. All rights reserved.

// L49-B8: идентичность модели — тройка connectionId + providerId +
// modelId. Одна и та же строка модели у Polza и RouterAI — разные
// модели приложения: выбор, параметры, выученные уровни и цены не
// должны перетекать между подключениями молча (аудит Астры:
// совпадение пресета по одной строке модели включало чужой пресет).

import '../security/endpoint_policy.dart';

/// Тройка, однозначно называющая модель в конкретном подключении.
class ModelIdentity {
  /// Подключение: 'polza', 'routerai', 'preset:<id>' либо 'global'
  /// (та же конвенция, что каталог подключений).
  final String connectionId;

  /// Провайдер маршрута: 'polza', 'routerai', явный providerId
  /// пресета либо хост стороннего API.
  final String providerId;

  /// Идентификатор модели, как его понимает провайдер.
  final String modelId;

  const ModelIdentity({
    required this.connectionId,
    required this.providerId,
    required this.modelId,
  });

  /// Стабильный ключ для хранилищ: компоненты экранируются, чтобы
  /// разделитель не мог встретиться внутри id.
  String get key => <String>[
        Uri.encodeComponent(connectionId.trim()),
        Uri.encodeComponent(providerId.trim().toLowerCase()),
        Uri.encodeComponent(modelId.trim()),
      ].join('|');

  ModelIdentity withModel(String model) => ModelIdentity(
        connectionId: connectionId,
        providerId: providerId,
        modelId: model.trim(),
      );

  bool get isComplete =>
      connectionId.trim().isNotEmpty &&
      providerId.trim().isNotEmpty &&
      modelId.trim().isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is ModelIdentity && other.key == key;

  @override
  int get hashCode => key.hashCode;

  @override
  String toString() => 'ModelIdentity($key)';
}

/// Провайдер по адресу маршрута. Явный [explicit] (providerId
/// пресета) учитывается только для сторонних адресов: адрес Polza/
/// RouterAI определяет провайдера сам, расхождение пресета с
/// фактическим маршрутом не должно маскировать чужого провайдера.
String providerIdForBaseUrl(String baseUrl, {String explicit = ''}) {
  // Heal L49: известный провайдер — только по границе домена
  // хоста (EndpointPolicy), не подстрокой адреса: путь вида
  // 127.0.0.1/routerai.ru и evilrouterai.example — не RouterAI,
  // иначе идентичность (и scoped-записи) маскировала бы чужой
  // маршрут под известный провайдер.
  if (EndpointPolicy.isPolzaUrl(baseUrl)) return 'polza';
  if (EndpointPolicy.isRouterAiUrl(baseUrl)) return 'routerai';
  if (EndpointPolicy.isOpenRouterUrl(baseUrl)) return 'openrouter';
  final declared = explicit.trim().toLowerCase();
  if (declared.isNotEmpty) return declared;
  final host = EndpointPolicy.hostOf(baseUrl);
  return host.isNotEmpty ? host : 'custom';
}

/// Подключение по адресу маршрута (без пресета): каталоговая
/// конвенция 'polza' / 'routerai' / 'global'.
String connectionIdForBaseUrl(String baseUrl) {
  if (EndpointPolicy.isPolzaUrl(baseUrl)) return 'polza';
  if (EndpointPolicy.isRouterAiUrl(baseUrl)) return 'routerai';
  return 'global';
}

/// Идентичность для маршрута [baseUrl] + [modelId]; [connectionId]
/// задаётся вызывающим, когда подключение известно точнее адреса
/// (например 'preset:<id>').
ModelIdentity modelIdentityForRoute({
  required String baseUrl,
  required String modelId,
  String? connectionId,
  String explicitProviderId = '',
}) {
  return ModelIdentity(
    connectionId: (connectionId ?? '').trim().isNotEmpty
        ? connectionId!.trim()
        : connectionIdForBaseUrl(baseUrl),
    providerId:
        providerIdForBaseUrl(baseUrl, explicit: explicitProviderId),
    modelId: modelId.trim(),
  );
}
