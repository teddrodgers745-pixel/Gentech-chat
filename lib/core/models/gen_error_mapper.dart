// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../services/chat_service.dart' show ChatServiceException;
import '../errors/friendly_error.dart';
import 'gen_error.dart';

/// Преобразует любые исключения генерации в типизированный [GenError]:
/// - 401/403 -> AuthError;
/// - 402 -> InsufficientFunds;
/// - 429 -> RateLimited;
/// - 400/422 с признаками фильтра контента -> ContentFiltered,
///   иначе BadRequestError;
/// - 404 -> ModelNotFoundError;
/// - 5xx -> ServerError;
/// - таймауты -> JobTimeout;
/// - сетевые сбои -> NetworkError;
/// - остальное -> UnknownGenError.
///
/// L10-friendly-errors: детали ошибок санитизируются — сырые исключения,
/// токены, auth-коды и секретные query-параметры не попадают ни в UI,
/// ни в сохраняемую историю сообщений. Старые записи при восстановлении
/// отображаются через безопасный mapper без изменения исходных данных.
abstract final class GenErrorMapper {
  /// Подстроки, по которым 400/422 распознаётся как фильтр контента.
  static const List _safetyHints = [
    'safety',
    'content_filter',
    'content filtering',
    'content_policy',
    'content policy',
    'moderation',
    'filtered',
    'flagged',
  ];

  /// Подстроки таймаута в текстовых сообщениях.
  static const List _timeoutHints = [
    'timeout',
    'timed out',
    'таймаут',
    'не ответил',
  ];

  /// Главная точка входа: любое исключение -> [GenError].
  ///
  /// Для [ChatServiceException] фактический HTTP-статус ВАЖНЕЕ цифр в
  /// тексте сообщения: провайдер может упомянуть один код в описании
  /// причины другого ограничения (например, «402» внутри текста лимита
  /// 429). Разбор по тексту выполняется только когда статус неизвестен.
  static GenError fromException(Object error) {
    if (error is GenError) return error;
    if (error is DioException) return _fromDio(error);
    if (error is ChatServiceException) {
      final status = error.statusCode;
      if (status != null && status > 0) {
        return _fromStatusCode(status, error.message);
      }
      return _fromText(error.message);
    }
    if (error is TimeoutException) {
      return const JobTimeout(details: 'Превышено время ожидания ответа.');
    }
    if (error is SocketException) {
      // L19: причина не теряется — карточка честно показывает
      // санитизированную деталь (обрыв, DNS), а не голое «сеть».
      return NetworkError(
        details: FriendlyError.sanitizeProviderReason(error.message),
      );
    }
    if (error is HttpException) {
      return NetworkError(
        details: FriendlyError.sanitizeProviderReason(error.message),
      );
    }
    return FriendlyError.fromException(error).toGenError();
  }

  /// Разбор DioException: таймауты, HTTP-статус из badResponse, сеть.
  static GenError _fromDio(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return const JobTimeout(details: 'Провайдер не ответил вовремя.');
      case DioExceptionType.badResponse:
        final status = e.response?.statusCode ?? 0;
        return _fromStatusCode(status, e.response?.data);
      case DioExceptionType.cancel:
        return const NetworkError(details: 'Запрос отменён.');
      case DioExceptionType.badCertificate:
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        return const NetworkError(details: '');
      default:
        // Прочие типы Dio (в т.ч. добавленные в новых версиях пакета)
        // трактуем как сбой соединения — безопасное значение по умолчанию.
        return const NetworkError(details: '');
    }
  }

  /// Публичная точка входа для исполнителей (R6-audio-robustness-3, п.8):
  /// код HTTP-ответа + текст тела -> типизированный [GenError]. Единая
  /// типизированная функция для видео- и медиа-опроса: расхождения
  /// 403/402 между исполнителями устранены.
  static GenError fromStatusCode(int code, String body) =>
      _fromStatusCode(code, body);

  /// Код HTTP-ответа + тело -> [GenError]. Тело может быть строкой JSON,
  /// готовым Map или чем угодно ещё — разбор безопасен.
  static GenError _fromStatusCode(int code, Object? body) {
    final details = _detailsFromBody(body);
    switch (code) {
      case 401:
      case 403:
        return AuthError(details: details);
      case 402:
        return InsufficientFunds(details: details);
      case 429:
        return RateLimited(details: details);
      case 404:
        return ModelNotFoundError(details: details);
      case 400:
      case 422:
        return _looksLikeSafety(details)
            ? ContentFiltered(details: details)
            : BadRequestError(details: details);
    }
    if (code >= 500) return ServerError(statusCode: code, details: details);
    return UnknownGenError(details: 'Ошибка $code. ${_clip(details)}');
  }

  /// Разбор текста ошибки: ChatServiceException уже содержит код ответа
  /// провайдера в сообщении ('Неверный API-ключ (401)...').
  /// Вызывается только когда фактический HTTP-статус неизвестен.
  static GenError _fromText(String message) {
    final m = message.trim();
    if (FriendlyError.looksLikeNetworkText(m)) {
      return const NetworkError(details: '');
    }
    if (FriendlyError.looksLikeTimeoutText(m)) {
      return const JobTimeout(details: '');
    }
    final safe = _clip(m);
    if (m.contains('401') || m.contains('403')) {
      return AuthError(details: safe);
    }
    if (m.contains('402')) return InsufficientFunds(details: safe);
    if (m.contains('429')) return RateLimited(details: safe);
    if (m.contains('404')) return ModelNotFoundError(details: safe);
    if (m.contains('400') || m.contains('422')) {
      return _looksLikeSafety(m)
          ? ContentFiltered(details: safe)
          : BadRequestError(details: safe);
    }
    if (RegExp(r'\b5\d{2}\b').hasMatch(m)) {
      return ServerError(details: safe);
    }
    if (_looksLikeTimeout(m)) return JobTimeout(details: safe);
    if (FriendlyError.looksLikeModerationText(m)) {
      return ContentFiltered(details: safe);
    }
    if (safe.isEmpty) return const UnknownGenError(details: '');
    return UnknownGenError(details: safe);
  }

  static bool _looksLikeSafety(String text) {
    final lower = text.toLowerCase();
    for (final h in _safetyHints) {
      if (lower.contains(h)) return true;
    }
    return false;
  }

  static bool _looksLikeTimeout(String text) {
    final lower = text.toLowerCase();
    for (final h in _timeoutHints) {
      if (lower.contains(h)) return true;
    }
    return false;
  }

  /// Безопасное извлечение текста ошибки из тела ответа.
  /// Порядок: error.message -> error (строка) -> message -> detail ->
  /// сырой текст (обрезается до 300 символов и санитизируется).
  static String _detailsFromBody(Object? body) {
    if (body == null) return '';
    Object? json = body;
    if (body is String) {
      try {
        json = jsonDecode(body);
      } catch (_) {
        return _clip(body);
      }
    }
    if (json is Map) {
      final error = json['error'];
      if (error is Map) {
        final m = error['message'];
        if (m is String && m.trim().isNotEmpty) return _clip(m);
      }
      if (error is String && error.trim().isNotEmpty) return _clip(error);
      final m = json['message'];
      if (m is String && m.trim().isNotEmpty) return _clip(m);
      final detail = json['detail'];
      if (detail is String && detail.trim().isNotEmpty) return _clip(detail);
    }
    return _clip(body.toString());
  }

  /// L10-friendly-errors: единственная точка клиппинга деталей — сразу
  /// с санитайзером, чтобы в историю/UI не ушли секреты и сырые
  /// исключения.
  static String _clip(String s) {
    final safe = FriendlyError.sanitizeProviderReason(s);
    return safe.length > 300 ? safe.substring(0, 300) : safe;
  }

  /// Сырые детали из любого [GenError] (для сохранения в ChatMessage).
  /// L10-friendly-errors: перед сохранением детали санитизируются.
  /// Исчерпывающий switch по sealed-типу: каждый новый подтип GenError
  /// обязан появиться здесь (R6-audio-robustness-3: добавлен
  /// JobStatusUnknown).
  static String detailsOf(GenError e) => FriendlyError.sanitizeProviderReason(
        switch (e) {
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
        },
      );

  /// Восстановление [GenError] по сохранённому коду (ChatMessage.errorCode),
  /// чтобы ошибка корректно отображалась после перезапуска приложения.
  /// Код 'status_unknown' (JobStatusUnknown, F1-retry-resume) обязателен:
  /// без него карточка «Статус задачи неизвестен» после перезапуска
  /// восстанавливалась как UnknownGenError («Ошибка генерации»).
  /// jobId для повтора живёт в GenerationSnapshot, пустой jobId в
  /// восстановленной ошибке безопасен.
  ///
  /// L10-friendly-errors: старые записи (с сырым DioException/hostname
  /// в details) отображаются через безопасный mapper; исходные данные
  /// в хранилище не перезаписываются и не разрушаются.
  static GenError fromCode(String code, {String details = ''}) {
    final safe = FriendlyError.sanitizeProviderReason(details);
    switch (code) {
      case 'auth':
        return AuthError(details: safe);
      case 'funds':
        return InsufficientFunds(details: safe);
      case 'rate_limit':
        return RateLimited(details: safe);
      case 'model_not_found':
        return ModelNotFoundError(details: safe);
      case 'server':
        return ServerError(details: safe);
      case 'content_filtered':
        return ContentFiltered(details: safe);
      case 'timeout':
        return JobTimeout(details: safe);
      case 'network':
        return NetworkError(details: safe);
      case 'bad_request':
        return BadRequestError(details: safe);
      case 'status_unknown':
        return JobStatusUnknown(details: safe);
      default:
        return UnknownGenError(details: safe);
    }
  }
}
