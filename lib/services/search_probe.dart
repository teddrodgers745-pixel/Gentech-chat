// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import '../core/security/endpoint_policy.dart';

/// Итог проверки поддержки серверного веб-поиска провайдером.
enum WebSearchProbeResult {
  /// Ответ 200: провайдер принял запрос с инструментом web_search.
  supported,

  /// Ответ 400: провайдер отклонил инструмент web_search.
  unsupported,

  /// Сетевая ошибка, таймаут либо иной код ответа.
  error,
}

/// Лёгкая проверка поддержки серверного веб-поиска.
///
/// POST {baseUrl}/chat/completions с минимальным телом:
/// модель, одно сообщение 'ping', max_tokens: 1 и
/// tools: [{'type': 'web_search'}]. Ответ 200 — поиск поддерживается,
/// 400 — не поддерживается. Функция никогда не бросает исключений:
/// любые сбои возвращаются как [WebSearchProbeResult.error].
///
/// A5-chat-tool-calls-and-vision: имя серверного инструмента в теле
/// запроса берётся из документации провайдера, а не выдумывается:
///  - Polza: `polza:web_search` (api-reference/chat/completions.md,
///    gaidy/server-tools.md). Проба с legacy-именем `web_search`
///    у Polza даёт 400 -> ложный `unsupported`;
///  - остальные провайдеры: `web_search` (legacy-контракт).
Future<WebSearchProbeResult> probeWebSearchSupport({
  required String baseUrl,
  required String apiKey,
  required String model,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  // L49-A: точный адрес запроса и точный домен Polza.
  final uri = EndpointPolicy.authorizedUri(base, '/chat/completions');
  if (uri == null || model.trim().isEmpty) {
    return WebSearchProbeResult.error;
  }
  // Документированное имя серверного инструмента поиска провайдера.
  final toolType =
      EndpointPolicy.isPolzaUrl(base) ? 'polza:web_search' : 'web_search';
  final client = http.Client();
  try {
    final request = http.Request('POST', uri)
      ..followRedirects = false
      ..headers.addAll(<String, String>{
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $apiKey',
      })
      ..body = jsonEncode(<String, dynamic>{
        'model': model.trim(),
        'messages': <Map<String, String>>[
          <String, String>{'role': 'user', 'content': 'ping'},
        ],
        'max_tokens': 1,
        'stream': false,
        'tools': <Map<String, String>>[
          <String, String>{'type': toolType},
        ],
      });
    final resp = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return WebSearchProbeResult.supported;
    }
    if (resp.statusCode == 400) {
      return WebSearchProbeResult.unsupported;
    }
    return WebSearchProbeResult.error;
  } on TimeoutException {
    return WebSearchProbeResult.error;
  } catch (_) {
    return WebSearchProbeResult.error;
  } finally {
    client.close();
  }
}
