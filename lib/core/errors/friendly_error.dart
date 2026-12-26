// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

import '../models/gen_error.dart';

/// Минимальный интерфейс исключения с HTTP-статусом и текстом.
/// ChatServiceException реализует его без циклического импорта.
abstract interface class CodedHttpException {
  int? get statusCode;
  String get message;
}

/// Классификация пользовательских ошибок L10-friendly-errors.
enum FriendlyErrorKind {
  network,
  timeout,
  auth,
  payment,
  rateLimit,
  moderation,
  server,
  badRequest,
  notFound,
  cancelled,
  statusUnknown,
  unknown,
}

/// Безопасная ошибка: [userMessage] можно показывать пользователю,
/// [diagnostic] — только в лог/диагностику (секреты вычищены).
class FriendlyError {
  final FriendlyErrorKind kind;
  final String userMessage;
  final String diagnostic;
  final int? statusCode;
  final String safeDetails;
  final bool retryable;

  const FriendlyError({
    required this.kind,
    required this.userMessage,
    this.diagnostic = '',
    this.statusCode,
    this.safeDetails = '',
    this.retryable = false,
  });

  static const String networkMessage =
      'Не удалось подключиться. Проверьте интернет и повторите.';
  static const String timeoutMessage =
      'Сервер не ответил вовремя. Проверьте интернет и повторите.';

  String get code => switch (kind) {
        FriendlyErrorKind.network => 'network',
        FriendlyErrorKind.timeout => 'timeout',
        FriendlyErrorKind.auth => 'auth',
        FriendlyErrorKind.payment => 'funds',
        FriendlyErrorKind.rateLimit => 'rate_limit',
        FriendlyErrorKind.moderation => 'content_filtered',
        FriendlyErrorKind.server => 'server',
        FriendlyErrorKind.badRequest => 'bad_request',
        FriendlyErrorKind.notFound => 'model_not_found',
        FriendlyErrorKind.cancelled => 'cancelled',
        FriendlyErrorKind.statusUnknown => 'status_unknown',
        FriendlyErrorKind.unknown => 'unknown',
      };

  static bool _defaultRetryable(FriendlyErrorKind kind) => switch (kind) {
        FriendlyErrorKind.network => true,
        FriendlyErrorKind.timeout => true,
        FriendlyErrorKind.server => true,
        FriendlyErrorKind.rateLimit => true,
        FriendlyErrorKind.statusUnknown => true,
        FriendlyErrorKind.cancelled => true,
        _ => false,
      };

  /// Локально сформированное человеческое сообщение (без разбора текста).
  static FriendlyError local(
    String message, {
    FriendlyErrorKind kind = FriendlyErrorKind.unknown,
    String diagnostic = '',
    bool? retryable,
  }) {
    final safe = message.trim().isEmpty
        ? 'Не удалось выполнить действие. Повторите попытку.'
        : message.trim();
    return FriendlyError(
      kind: kind,
      userMessage: safe,
      diagnostic: sanitizeForDiagnostic(diagnostic),
      safeDetails: '',
      retryable: retryable ?? _defaultRetryable(kind),
    );
  }

  /// Главная точка входа: классифицирует любое исключение.
  static FriendlyError fromException(Object error, {String context = ''}) {
    if (error is FriendlyError) return error;
    if (error is GenError) return fromGenError(error);
    if (error is DioException) return _fromDio(error, context);
    if (error is CodedHttpException) {
      final status = error.statusCode;
      if (status != null && status > 0) {
        return fromStatus(status, error.message, context: context);
      }
      return _fromText(error.message, context: context);
    }
    if (error is TimeoutException) {
      return _timeout(context: context, raw: error.toString());
    }
    if (error is SocketException) {
      return _network(context: context, raw: error.toString());
    }
    if (error is HandshakeException) {
      return _network(context: context, raw: error.toString());
    }
    if (error is HttpException) {
      return _network(context: context, raw: error.toString());
    }
    if (error is http.ClientException) {
      return _network(context: context, raw: error.toString());
    }
    return _fromText(error.toString(), context: context);
  }

  static FriendlyError _fromDio(DioException e, String context) {
    final inner = e.error;
    final raw = inner != null ? inner.toString() : (e.message ?? '');
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return _timeout(context: context, raw: raw);
      case DioExceptionType.badResponse:
        final code = e.response?.statusCode ?? 0;
        return fromStatus(code, e.response?.data, context: context);
      case DioExceptionType.cancel:
        return local(
          'Запрос отменён.',
          kind: FriendlyErrorKind.cancelled,
          diagnostic: _diag(context, 'cancelled', raw),
          retryable: true,
        );
      case DioExceptionType.badCertificate:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        final status = e.response?.statusCode ?? 0;
        if (status > 0) {
          return fromStatus(status, e.response?.data, context: context);
        }
        return _network(
          context: context,
          raw: raw.isEmpty ? (e.message ?? '') : raw,
        );
      default:
        return _network(context: context, raw: raw);
    }
  }

  /// Классификация по HTTP-статусу и телу ответа провайдера.
  static FriendlyError fromStatus(
    int statusCode,
    Object? body, {
    String context = '',
  }) {
    if (statusCode <= 0) {
      return _fromText(
        body?.toString() ?? 'Ошибка соединения.',
        context: context,
      );
    }
    final reason = _reasonFromBody(body);
    final diag = _diag(context, 'http $statusCode', reason);

    if (statusCode == 402) {
      final msg = reason.isEmpty
          ? 'Ошибка оплаты или лимита ключа (402): недостаточно средств '
              'либо превышен лимит ключа.'
          : 'Ошибка оплаты или лимита (402): $reason';
      return FriendlyError(
        kind: FriendlyErrorKind.payment,
        userMessage: msg,
        diagnostic: diag,
        statusCode: statusCode,
        safeDetails: reason,
        retryable: false,
      );
    }
    if (statusCode == 401 || statusCode == 403) {
      final msg = reason.isEmpty
          ? 'Ошибка авторизации ($statusCode). Проверьте ключ или войдите '
              'заново.'
          : 'Ошибка авторизации ($statusCode). Проверьте ключ или войдите '
              'заново. $reason';
      return FriendlyError(
        kind: FriendlyErrorKind.auth,
        userMessage: msg,
        diagnostic: diag,
        statusCode: statusCode,
        safeDetails: reason,
        retryable: false,
      );
    }
    if (statusCode == 429) {
      final msg = reason.isEmpty
          ? 'Слишком много запросов (429). Подождите немного и повторите.'
          : 'Слишком много запросов (429). Подождите немного и повторите. '
              '$reason';
      return FriendlyError(
        kind: FriendlyErrorKind.rateLimit,
        userMessage: msg,
        diagnostic: diag,
        statusCode: statusCode,
        safeDetails: reason,
        retryable: true,
      );
    }
    if (statusCode == 408) {
      return _timeout(
        context: context,
        raw: reason,
        statusCode: statusCode,
      );
    }
    if (statusCode == 404) {
      final msg = reason.isEmpty
          ? 'Модель или ресурс не найден (404).'
          : 'Модель или ресурс не найден (404). $reason';
      return FriendlyError(
        kind: FriendlyErrorKind.notFound,
        userMessage: msg,
        diagnostic: diag,
        statusCode: statusCode,
        safeDetails: reason,
        retryable: false,
      );
    }
    if (statusCode == 400 || statusCode == 422) {
      if (_looksLikeModeration(reason.toLowerCase()) ||
          _looksLikeModeration(body?.toString().toLowerCase() ?? '')) {
        final msg = reason.isEmpty
            ? 'Запрос отклонён фильтром безопасности провайдера '
                '($statusCode).'
            : 'Запрос отклонён фильтром безопасности провайдера '
                '($statusCode). $reason';
        return FriendlyError(
          kind: FriendlyErrorKind.moderation,
          userMessage: msg,
          diagnostic: diag,
          statusCode: statusCode,
          safeDetails: reason,
          retryable: false,
        );
      }
      final msg = reason.isEmpty
          ? 'Запрос отклонён провайдером ($statusCode).'
          : 'Запрос отклонён провайдером ($statusCode). $reason';
      return FriendlyError(
        kind: FriendlyErrorKind.badRequest,
        userMessage: msg,
        diagnostic: diag,
        statusCode: statusCode,
        safeDetails: reason,
        retryable: false,
      );
    }
    if (statusCode >= 500) {
      final msg = reason.isEmpty
          ? 'Сервер провайдера временно недоступен ($statusCode). '
              'Попробуйте позже.'
          : 'Сервер провайдера временно недоступен ($statusCode). '
              'Попробуйте позже. $reason';
      return FriendlyError(
        kind: FriendlyErrorKind.server,
        userMessage: msg,
        diagnostic: diag,
        statusCode: statusCode,
        safeDetails: reason,
        retryable: true,
      );
    }
    final msg = reason.isEmpty
        ? 'Ошибка запроса ($statusCode).'
        : 'Ошибка запроса ($statusCode). $reason';
    return FriendlyError(
      kind: FriendlyErrorKind.unknown,
      userMessage: msg,
      diagnostic: diag,
      statusCode: statusCode,
      safeDetails: reason,
      retryable: false,
    );
  }

  /// Текст ошибки от провайдера (OAuth redirect error, stream error и т.п.)
  /// с сохранением смысла и безопасной классификацией.
  static FriendlyError fromProviderMessage(String raw, {String prefix = ''}) {
    final safe = sanitizeProviderReason(raw);
    final kind = _kindFromLooseText(raw);
    final user = prefix.isEmpty
        ? (safe.isEmpty ? 'Операция отклонена провайдером.' : safe)
        : (safe.isEmpty ? '$prefix.' : '$prefix: $safe');
    return FriendlyError(
      kind: kind,
      userMessage: user,
      diagnostic: sanitizeForDiagnostic(raw),
      statusCode: null,
      safeDetails: safe,
      retryable: _defaultRetryable(kind),
    );
  }

  static FriendlyError _network({
    required String context,
    required String raw,
  }) {
    return FriendlyError(
      kind: FriendlyErrorKind.network,
      userMessage: networkMessage,
      diagnostic: _diag(context, 'network', raw),
      statusCode: null,
      safeDetails: '',
      retryable: true,
    );
  }

  static FriendlyError _timeout({
    required String context,
    required String raw,
    int? statusCode,
  }) {
    final safe = sanitizeProviderReason(raw);
    final user = safe.isEmpty ? timeoutMessage : '$timeoutMessage $safe';
    return FriendlyError(
      kind: FriendlyErrorKind.timeout,
      userMessage: user,
      diagnostic: _diag(context, 'timeout', raw),
      statusCode: statusCode,
      safeDetails: safe,
      retryable: true,
    );
  }

  static FriendlyError _fromText(String text, {String context = ''}) {
    final lower = text.toLowerCase();
    if (_looksLikeTimeout(lower)) {
      return _timeout(context: context, raw: text);
    }
    if (_looksLikeNetwork(lower)) {
      return _network(context: context, raw: text);
    }
    final status = _statusFromText(text);
    if (status != null) {
      return fromStatus(status, text, context: context);
    }
    final kind = _kindFromLooseText(text);
    if (kind != FriendlyErrorKind.unknown) {
      return fromProviderMessage(text);
    }
    final safe = sanitizeProviderReason(text);
    if (safe.isEmpty) {
      return local(
        'Не удалось выполнить запрос. Повторите попытку.',
        kind: FriendlyErrorKind.unknown,
        diagnostic: _diag(context, 'unknown', text),
        retryable: false,
      );
    }
    return FriendlyError(
      kind: FriendlyErrorKind.unknown,
      userMessage: safe,
      diagnostic: _diag(context, 'unknown', text),
      safeDetails: safe,
      retryable: false,
    );
  }

  /// Ошибка из GenError (в т.ч. восстановленная из старой записи истории).
  static FriendlyError fromGenError(GenError e) {
    final rawDetails = _genDetails(e);
    final safe = sanitizeProviderReason(rawDetails);
    final kind = switch (e.code) {
      'auth' => FriendlyErrorKind.auth,
      'funds' => FriendlyErrorKind.payment,
      'rate_limit' => FriendlyErrorKind.rateLimit,
      'model_not_found' => FriendlyErrorKind.notFound,
      'server' => FriendlyErrorKind.server,
      'content_filtered' => FriendlyErrorKind.moderation,
      'timeout' => FriendlyErrorKind.timeout,
      'network' => FriendlyErrorKind.network,
      'bad_request' => FriendlyErrorKind.badRequest,
      'status_unknown' => FriendlyErrorKind.statusUnknown,
      _ => FriendlyErrorKind.unknown,
    };
    final status = e is ServerError ? e.statusCode : null;
    final suffix = safe.isEmpty ? '' : ' $safe';
    final user = switch (kind) {
      FriendlyErrorKind.network =>
        safe.isEmpty ? networkMessage : '$networkMessage $safe',
      FriendlyErrorKind.timeout =>
        safe.isEmpty ? timeoutMessage : '$timeoutMessage $safe',
      FriendlyErrorKind.auth => safe.isEmpty
          ? 'Ошибка авторизации. Проверьте ключ или войдите заново.'
          : 'Ошибка авторизации. $safe',
      FriendlyErrorKind.payment => safe.isEmpty
          ? 'Ошибка оплаты или лимита ключа (402): недостаточно средств '
              'либо превышен лимит ключа.'
          : 'Ошибка оплаты или лимита (402): $safe',
      FriendlyErrorKind.rateLimit =>
        'Слишком много запросов. Подождите немного и повторите.$suffix',
      FriendlyErrorKind.moderation =>
        'Запрос отклонён фильтром безопасности провайдера.$suffix',
      FriendlyErrorKind.server =>
        'Сервер провайдера временно недоступен${status != null ? ' ($status)' : ''}.$suffix',
      FriendlyErrorKind.badRequest => 'Запрос отклонён провайдером.$suffix',
      FriendlyErrorKind.notFound => 'Модель не найдена у провайдера.$suffix',
      FriendlyErrorKind.cancelled => 'Запрос отменён.',
      FriendlyErrorKind.statusUnknown =>
        'Задача уже создана и продолжает выполняться у провайдера. '
            'Не удалось получить её статус из-за сети. «Повторить» '
            'продолжит ожидание той же задачи — без нового списания.$suffix',
      FriendlyErrorKind.unknown => safe.isEmpty
          ? 'Неизвестная ошибка генерации.'
          : 'Неизвестная ошибка генерации. $safe',
    };
    final diagRaw = sanitizeForDiagnostic(rawDetails);
    final diagnostic = diagRaw.isEmpty ? e.code : '${e.code}: $diagRaw';
    return FriendlyError(
      kind: kind,
      userMessage: user,
      diagnostic: diagnostic,
      statusCode: status,
      safeDetails: safe,
      retryable: _defaultRetryable(kind),
    );
  }

  static String _genDetails(GenError e) => switch (e) {
        AuthError(:final details) => details,
        InsufficientFunds(:final details) => details,
        RateLimited(:final details) => details,
        ModelNotFoundError(:final details) => details,
        ServerError(:final details) => details,
        ContentFiltered(:final details) => details,
        JobTimeout(:final details) => details,
        NetworkError(:final details) => details,
        BadRequestError(:final details) => details,
        JobStatusUnknown(:final details) => details,
        UnknownGenError(:final details) => details,
      };

  /// Преобразование в типизированный GenError для карточки ошибки.
  GenError toGenError() {
    switch (kind) {
      case FriendlyErrorKind.network:
        return NetworkError(details: safeDetails);
      case FriendlyErrorKind.timeout:
        return JobTimeout(details: safeDetails);
      case FriendlyErrorKind.auth:
        return AuthError(details: safeDetails);
      case FriendlyErrorKind.payment:
        return InsufficientFunds(details: safeDetails);
      case FriendlyErrorKind.rateLimit:
        return RateLimited(details: safeDetails);
      case FriendlyErrorKind.moderation:
        return ContentFiltered(details: safeDetails);
      case FriendlyErrorKind.server:
        return ServerError(statusCode: statusCode, details: safeDetails);
      case FriendlyErrorKind.badRequest:
        return BadRequestError(details: safeDetails);
      case FriendlyErrorKind.notFound:
        return ModelNotFoundError(details: safeDetails);
      case FriendlyErrorKind.statusUnknown:
        return JobStatusUnknown(details: safeDetails);
      case FriendlyErrorKind.cancelled:
        return const NetworkError(details: '');
      case FriendlyErrorKind.unknown:
        return UnknownGenError(details: safeDetails);
    }
  }

  // ---------- Санитайзеры ----------

  /// Полное скрытие секрета (для отладочного хранилища).
  static String maskSecret(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return '';
    return '[скрыто]';
  }

  /// Диагностика: можно хранить в лог/отладку, но без токенов, auth-кодов,
  /// секретных query-параметров, длинных base64 и стектрейсов.
  static String sanitizeForDiagnostic(String input) {
    if (input.trim().isEmpty) return '';
    var s = input;
    s = s.replaceAll(
      RegExp(
        r'\b(Bearer|Basic|Token)\s+[A-Za-z0-9._\-]+',
        caseSensitive: false,
      ),
      r'$1 [скрыто]',
    );
    s = s.replaceAll(
      RegExp(
        r'\b(?:pza_[A-Za-z0-9._\-]{4,}|sk-[A-Za-z0-9._\-]{4,}|'
        r'AIza[0-9A-Za-z_\-]{8,}|ghp_[A-Za-z0-9]{8,})\b',
      ),
      '[скрыто]',
    );
    s = s.replaceAllMapped(
      RegExp(
        r'([?&](?:code|code_verifier|code_challenge|state|access_token|'
        r'refresh_token|token|api_key|key|secret|client_secret|'
        r'authorization|password)=)[^&#\s]+',
        caseSensitive: false,
      ),
      (m) => '${m.group(1)}[скрыто]',
    );
    s = s.replaceAllMapped(
      RegExp(
        r'''(?:["'])?\b(access_token|refresh_token|api_key|client_secret|token|code_verifier|code_challenge|state|key|authorization|password|code)\b(?:["'])?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s,&;]+)''',
        caseSensitive: false,
      ),
      (m) => '${m.group(1)}=[скрыто]',
    );
    s = s.replaceAll(
      RegExp(r'[A-Za-z0-9+/=_\-]{80,}'),
      '[данные скрыты]',
    );
    final stackIdx = s.indexOf('Stack trace:');
    if (stackIdx >= 0) {
      s = s.substring(0, stackIdx);
    }
    s = s.replaceAll(RegExp(r'\s*#\d+\s+[^\n]*'), '');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (s.length > 500) s = '${s.substring(0, 500)}…';
    return s;
  }

  /// Текст причины от провайдера для UI: секреты вычищены, сырые
  /// исключения/HTML/стектрейсы не показываются.
  static String sanitizeProviderReason(String raw) {
    if (raw.trim().isEmpty) return '';
    // L43: сырой список ReasoningEffort с угловыми скобками
    // пользователю не показываем — человеческая суть с уровнями.
    if (raw.contains('reasoning_effort') &&
        raw.contains('supported values')) {
      final levels = <String>[
        for (final m
            in RegExp(r'ReasoningEffort\.([A-Za-z]+)').allMatches(raw))
          m.group(1)!.toLowerCase(),
      ];
      return levels.isEmpty
          ? 'модель не приняла уровень мышления'
          : 'модель не приняла уровень мышления, поддерживаются: '
              '${levels.join(', ')}';
    }
    var s = sanitizeForDiagnostic(raw);
    if (s.isEmpty) return '';
    final lower = s.toLowerCase();
    if (lower.contains('<html') || lower.contains('<!doctype')) return '';
    if (_looksLikeRawException(s)) return '';
    if (s.length > 300) s = '${s.substring(0, 300)}…';
    return s;
  }

  static bool looksLikeNetworkText(String text) =>
      _looksLikeNetwork(text.toLowerCase());
  static bool looksLikeTimeoutText(String text) =>
      _looksLikeTimeout(text.toLowerCase());
  static bool looksLikeModerationText(String text) =>
      _looksLikeModeration(text.toLowerCase());

  static String _reasonFromBody(Object? body) {
    if (body == null) return '';
    if (body is Map) return _reasonFromMap(body);
    if (body is List) {
      for (final item in body) {
        final r = _reasonFromBody(item);
        if (r.isNotEmpty) return r;
      }
      return '';
    }
    if (body is String) {
      final t = body.trim();
      if (t.isEmpty) return '';
      try {
        final decoded = jsonDecode(t);
        final r = _reasonFromBody(decoded);
        if (r.isNotEmpty) return r;
      } catch (_) {}
      return sanitizeProviderReason(t);
    }
    return sanitizeProviderReason(body.toString());
  }

  static String _reasonFromMap(Map map) {
    final error = map['error'];
    if (error is Map) {
      final m = error['message'];
      if (m is String && m.trim().isNotEmpty) {
        return sanitizeProviderReason(m);
      }
      final c = error['code'];
      if (c is String && c.trim().isNotEmpty) {
        return sanitizeProviderReason(c);
      }
    }
    if (error is String && error.trim().isNotEmpty) {
      return sanitizeProviderReason(error);
    }
    final message = map['message'];
    if (message is String && message.trim().isNotEmpty) {
      return sanitizeProviderReason(message);
    }
    final detail = map['detail'];
    if (detail is String && detail.trim().isNotEmpty) {
      return sanitizeProviderReason(detail);
    }
    if (detail is Map) {
      final dm = detail['message'];
      if (dm is String && dm.trim().isNotEmpty) {
        return sanitizeProviderReason(dm);
      }
      final de = detail['error'];
      if (de is String && de.trim().isNotEmpty) {
        return sanitizeProviderReason(de);
      }
    }
    return '';
  }

  static String _diag(String context, String kind, String raw) {
    final safe = sanitizeForDiagnostic(raw);
    final prefix = context.trim().isEmpty ? '' : '${context.trim()}: ';
    final suffix = safe.isEmpty ? '' : ': $safe';
    return '$prefix$kind$suffix';
  }

  static bool _looksLikeRawException(String s) {
    final lower = s.toLowerCase();
    if (lower.contains('dioexception') ||
        lower.contains('socketexception') ||
        lower.contains('handshakeexception') ||
        lower.contains('clientexception') ||
        lower.contains('formatexception') ||
        lower.contains('typeerror') ||
        lower.contains('stateerror') ||
        lower.contains('argumenterror') ||
        lower.contains('rangeerror') ||
        lower.contains('failed host lookup') ||
        lower.contains('bad state:') ||
        lower.contains('errno =') ||
        lower.contains('errno=') ||
        lower.contains('os error') ||
        lower.contains('stack trace')) {
      return true;
    }
    return RegExp(
      r'(^|\s)([A-Za-z_][A-Za-z0-9_.]*)?exception\s*:',
      caseSensitive: false,
    ).hasMatch(s);
  }

  static bool _looksLikeModeration(String lower) {
    return lower.contains('safety') ||
        lower.contains('content_filter') ||
        lower.contains('content filtering') ||
        lower.contains('content_policy') ||
        lower.contains('content policy') ||
        lower.contains('moderation') ||
        lower.contains('filtered') ||
        lower.contains('flagged') ||
        lower.contains('фильтр безопасности') ||
        lower.contains('модерац');
  }

  static bool _looksLikeNetwork(String lower) {
    return lower.contains('failed host lookup') ||
        lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('handshakeexception') ||
        lower.contains('connection error') ||
        lower.contains('connection refused') ||
        lower.contains('connection reset') ||
        lower.contains('connection closed') ||
        lower.contains('network is unreachable') ||
        lower.contains('os error') ||
        lower.contains('errno') ||
        lower.contains('dns') ||
        lower.contains('ошибка соединения') ||
        lower.contains('не удалось подключиться');
  }

  static bool _looksLikeTimeout(String lower) {
    return lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('таймаут') ||
        lower.contains('не ответил') ||
        lower.contains('время ожидания') ||
        lower.contains('истекло время');
  }

  static bool _looksLikePayment(String lower) {
    return lower.contains('insufficient funds') ||
        lower.contains('insufficient_funds') ||
        lower.contains('insufficient balance') ||
        lower.contains('payment required') ||
        lower.contains('payment_required') ||
        lower.contains('not enough funds') ||
        lower.contains('недостаточно средств') ||
        lower.contains('превышен лимит') ||
        lower.contains('лимит ключа');
  }

  static bool _looksLikeRateLimit(String lower) {
    return lower.contains('rate limit') ||
        lower.contains('rate_limit') ||
        lower.contains('too many requests') ||
        lower.contains('quota exceeded') ||
        lower.contains('слишком много запросов') ||
        lower.contains('превышена квота');
  }

  static bool _looksLikeAuth(String lower) {
    return lower.contains('invalid api key') ||
        lower.contains('invalid_api_key') ||
        lower.contains('unauthorized') ||
        lower.contains('invalid token') ||
        lower.contains('access denied') ||
        lower.contains('forbidden') ||
        lower.contains('неверный api') ||
        lower.contains('нет ключа');
  }

  static bool _looksLikeServer(String lower) {
    return lower.contains('server error') ||
        lower.contains('internal server error') ||
        lower.contains('bad gateway') ||
        lower.contains('service unavailable') ||
        lower.contains('gateway timeout') ||
        lower.contains('overloaded') ||
        lower.contains('ошибка сервера') ||
        lower.contains('сервер недоступен');
  }

  static FriendlyErrorKind _kindFromLooseText(String text) {
    final lower = text.toLowerCase();
    if (_looksLikeModeration(lower)) return FriendlyErrorKind.moderation;
    if (_looksLikePayment(lower)) return FriendlyErrorKind.payment;
    if (_looksLikeRateLimit(lower)) return FriendlyErrorKind.rateLimit;
    if (_looksLikeAuth(lower)) return FriendlyErrorKind.auth;
    if (_looksLikeTimeout(lower)) return FriendlyErrorKind.timeout;
    if (_looksLikeNetwork(lower)) return FriendlyErrorKind.network;
    if (_looksLikeServer(lower)) return FriendlyErrorKind.server;
    return FriendlyErrorKind.unknown;
  }

  static int? _statusFromText(String text) {
    final m = RegExp(
      r'(?:HTTP\s*|\(|Ошибка\s+|ошибка\s+|status\s*)(\d{3})(?:\)|\b)',
      caseSensitive: false,
    ).firstMatch(text);
    if (m == null) return null;
    final code = int.tryParse(m.group(1) ?? '');
    if (code == null || code < 400 || code > 599) return null;
    return code;
  }
}
