// Copyright (c) 2026 Minkail. All rights reserved.

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:http/http.dart' as http;

import '../errors/friendly_error.dart';
import '../models/gen_error.dart';
import '../models/message_part.dart' show MessageCost;
import '../models/model_id_normalizer.dart';
import 'artifact_materializer.dart';
import 'audio_selection_store.dart';
import 'generation_event.dart';
import 'generation_executor.dart';
import 'generation_request.dart';

/// Аудио-фрагмент входного сообщения: {'type': 'input_audio',
/// 'input_audio': {'data': <сырой base64 БЕЗ префикса data:>,
/// 'format': 'wav'}} — как их кодирует ChatService.buildUserContent.
class _AudioPart {
  final String data;
  final String format;
  const _AudioPart(this.data, this.format);
}

/// Общие помощники аудио-исполнителей RouterAI (R-AUDIO-1).
abstract final class _AudioCommon {
  /// RouterAI не понимает суффикс '@provider=...' (см. ChatService):
  /// наружу уходит нормализованный идентификатор, если суффикс есть.
  /// Если суффикса нет — идентификатор уходит без изменений
  /// (ModelIdNormalizer.normalize трогает только такие суффиксы).
  static String outModelId(String model) {
    final m = model.trim();
    if (m.contains('@')) return ModelIdNormalizer.normalize(m);
    return m;
  }

  /// Ключ БЕЗ префикса 'Bearer ' (если он был): ключ подключения может
  /// храниться как «сырое» значение, так и вместе с префиксом —
  /// тот же replaceFirst, что в fetchCost (A2-1).
  static String bearerKey(String apiKey) => apiKey
      .trim()
      .replaceFirst(RegExp(r'^Bearer\s+', caseSensitive: false), '');

  /// Заголовки авторизации для ЛЮБОГО запроса к RouterAI (A2-1):
  /// Bearer-токен добавляется ТОЛЬКО при непустом ключе. Пустой
  /// заголовок Authorization некоторые прокси отвергают 400-й.
  static Map<String, String> authHeaders(String apiKey) {
    final key = bearerKey(apiKey);
    return <String, String>{
      if (key.isNotEmpty) 'Authorization': 'Bearer $key',
    };
  }

  /// MIME-тип аудио для data URI input_references (доки RouterAI:
  /// WAV или MP3 — `data:audio/wav;base64,...` /
  /// `data:audio/mpeg;base64,...`).
  static String audioMime(String format) {
    final f = format.trim().toLowerCase();
    if (f == 'mp3' || f == 'mpeg') return 'mpeg';
    if (f == 'm4a' || f == 'mp4') return 'mp4';
    if (f.isEmpty) return 'wav';
    return f;
  }

  /// Извлекает input_audio-части из последнего пользовательского
  /// сообщения. Данные — сырой base64 БЕЗ префикса data:.
  static List<_AudioPart> audioParts(
    List<Map<String, dynamic>> messages,
  ) {
    for (final m in messages.reversed) {
      if (m['role'] != 'user') continue;
      final content = m['content'];
      if (content is! List) return const <_AudioPart>[];
      final out = <_AudioPart>[];
      for (final part in content) {
        if (part is! Map) continue;
        if (part['type'] != 'input_audio') continue;
        final ia = part['input_audio'];
        if (ia is! Map) continue;
        final data = (ia['data'] as String?) ?? '';
        final format = ((ia['format'] as String?) ?? '')
            .trim()
            .toLowerCase();
        if (data.isEmpty || format.isEmpty) continue;
        out.add(_AudioPart(data, format));
      }
      return out;
    }
    return const <_AudioPart>[];
  }

  /// Текст последнего пользовательского сообщения (промпт озвучки).
  static String lastUserText(List<Map<String, dynamic>> messages) {
    for (final m in messages.reversed) {
      if (m['role'] != 'user') continue;
      final content = m['content'];
      if (content is String) return content;
      if (content is List) {
        final buf = StringBuffer();
        for (final part in content) {
          if (part is Map && part['type'] == 'text') {
            final t = part['text'];
            if (t is String) buf.write(t);
          }
        }
        return buf.toString();
      }
      return '';
    }
    return '';
  }

  /// Сообщение ошибки из тела не-200 ответа (JSON error/message).
  /// L10-friendly-errors: секреты/сырые исключения вычищаются.
  static String errorDetails(String body) {
    final t = body.trim();
    try {
      final j = jsonDecode(t);
      if (j is Map && j['error'] is Map) {
        final m = (j['error'] as Map)['message'];
        if (m != null) {
          return FriendlyError.sanitizeProviderReason(m.toString());
        }
      }
      if (j is Map && j['message'] != null) {
        return FriendlyError.sanitizeProviderReason(
          j['message'].toString(),
        );
      }
    } catch (_) {}
    return FriendlyError.sanitizeProviderReason(t);
  }

  /// HTTP-статус -> типизированная [GenError] (доки RouterAI: ответы
  /// со статусом не 200 возвращают JSON с ошибкой, а не аудио).
  static GenError errorFor(int statusCode, String body) {
    final details = errorDetails(body);
    switch (statusCode) {
      case 401:
      case 403:
        return AuthError(details: details);
      case 402:
        return InsufficientFunds(details: details);
      case 429:
        return const RateLimited();
      case 404:
        return ModelNotFoundError(details: details);
      case 400:
      case 422:
        return BadRequestError(details: details);
    }
    if (statusCode >= 500) {
      return ServerError(statusCode: statusCode, details: details);
    }
    return UnknownGenError(details: details);
  }

  /// Фактическая стоимость генерации (в рублях) по X-Generation-Id:
  /// `GET {base}/generation?id=<id>` — документированное поле
  /// `total_cost` верхнего уровня JSON (доки RouterAI, рубли).
  ///
  /// L10-audio-result-cost:
  ///  * идентификатор кодируется как query-параметр (`queryParameters`)
  ///    — спецсимволы (`/`, `+`, `&`, пробел) не ломают URL;
  ///  * сумма принимается только числом, конечным и неотрицательным;
  ///    отрицательная/NaN/∞/нечисловая форма — стоимость неизвестна
  ///    (null), ноль не подставляется;
  ///  * ошибка/не-200/таймаут — null (результат остаётся доступен,
  ///    стоимость честно неизвестна);
  ///  * запрос несёт тот же `Authorization: Bearer <ключ>`, что POST.
  static Future<MessageCost?> fetchCost({
    required http.Client client,
    required String base,
    required String apiKey,
    required String genId,
  }) async {
    final id = genId.trim();
    if (id.isEmpty) return null;
    try {
      final endpoint = Uri.parse('$base/generation').replace(
        queryParameters: <String, String>{'id': id},
      );
      final request = http.Request('GET', endpoint)
        ..followRedirects = false
        ..headers.addAll(authHeaders(apiKey));
      final resp = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        developer.log(
          'RouterAI /generation -> HTTP ${resp.statusCode}',
          name: 'audio_cost',
        );
        return null;
      }
      final j = jsonDecode(resp.body);
      final amount = _findTotalCost(j, 0);
      if (amount == null) {
        // Диагностика формы ответа без значений/секретов: живой тест
        // #933 показал, что плоский {"total_cost": number} — не вся
        // правда (у /credits и /key RouterAI отвечает конвертом data.*).
        developer.log(
          'RouterAI /generation: total_cost не найден, ключи: '
          '${_shapeKeys(j)}',
          name: 'audio_cost',
        );
        return null;
      }
      if (!amount.isFinite || amount < 0) return null;
      return MessageCost(cost: amount, currency: 'RUB');
    } catch (e) {
      developer.log(
        'RouterAI /generation: ${e.runtimeType}',
        name: 'audio_cost',
      );
      return null;
    }
  }

  /// L13: total_cost может лежать плоско, в конверте data.* (как
  /// /credits и /key того же провайдера) или глубже (data.usage.*),
  /// числом или строкой ("0.42"/"0,42"). Ищем рекурсивно, как
  /// чатовый путь стоимости; отрицательные/NaN отбрасывает вызывающий.
  static double? _findTotalCost(dynamic node, int depth) {
    if (depth > 6) return null;
    if (node is Map) {
      final raw = node['total_cost'];
      final parsed = _asAmount(raw);
      if (parsed != null) return parsed;
      for (final v in node.values) {
        final found = _findTotalCost(v, depth + 1);
        if (found != null) return found;
      }
    } else if (node is List) {
      for (final v in node) {
        final found = _findTotalCost(v, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  static double? _asAmount(dynamic raw) {
    if (raw is num) return raw.toDouble();
    if (raw is String) {
      return double.tryParse(raw.trim().replaceAll(',', '.'));
    }
    return null;
  }

  static String _shapeKeys(dynamic j) {
    if (j is! Map) return j.runtimeType.toString();
    final keys = j.keys.map((e) => e.toString()).join(',');
    final data = j['data'];
    if (data is Map) {
      return '$keys; data: ${data.keys.map((e) => e.toString()).join(',')}';
    }
    return keys;
  }

  /// L12-routerai-tts-cost: повторные GET стоимости с нарастающей
  /// паузой. «Не готово» — null (ошибка/не-200/total_cost отсутствует
  /// или не число) либо total_cost == 0 (генерация ещё не посчитана;
  /// настоящий ноль после исчерпания повторов возвращается как есть —
  /// ноль не выдумывается и не прячется). Положительная сумма
  /// возвращается сразу. Оценка по символам для RouterAI НЕ
  /// выдумывается: в его каталоге tts_per_million_characters нет.
  static Future<MessageCost?> fetchCostWithRetries({
    required http.Client client,
    required String base,
    required String apiKey,
    required String genId,
    required List<Duration> delays,
    bool Function()? isCancelled,
  }) async {
    MessageCost? zeroCost;
    for (var attempt = 0; ; attempt++) {
      if (isCancelled?.call() ?? false) return zeroCost;
      final cost = await fetchCost(
        client: client,
        base: base,
        apiKey: apiKey,
        genId: genId,
      );
      if (cost != null && (cost.cost ?? 0) > 0) return cost;
      if (cost != null) zeroCost = cost;
      if (attempt >= delays.length) return zeroCost;
      await Future<void>.delayed(delays[attempt]);
    }
  }
}

/// Исполнитель озвучки (TTS) RouterAI (R-AUDIO-1):
/// POST {base}/audio/speech с {model, input, voice?, response_format,
/// input_references?} и заголовком Authorization: Bearer <ключ> (A2-1).
/// Ответ при 200 — СЫРЫЕ байты аудио (audio/mpeg или
/// audio/pcm), НЕ JSON; mp3 сохраняется как есть, pcm оборачивается
/// в 44-байтный WAV-контейнер (16 бит, mono; Gemini TTS — 24 кГц,
/// heygen-voice-1* — 44.1 кГц). Стоимость — по заголовку X-Generation-Id
/// через GET {base}/generation?id=... (total_cost, в рублях).
///
/// L10-audio-result-cost: GenCompleted с уже материализованным файлом
/// уходит НЕЗАВИСИМО от успеха/скорости GET стоимости. На быстром ответе
/// (в пределах [costGrace]) сумма включается сразу в GenCompleted для
/// совместимости; если GET задерживается, аудио доставляется сразу с
/// cost == null, а подтверждённая сумма приходит позже отдельным
/// GenCostUpdated (потребитель применяет её идемпотентно). При ошибке
/// GET/500/отсутствии ID аудио остаётся доступным, стоимость честно
/// неизвестна; повтор стоимости ([fetchGenerationCost]) делает только
/// GET и НИКОГДА не создаёт новую генерацию.
///
/// Клонирование голоса: при прикреплённом образце поле voice НЕ
/// отправляется — запрос с обоими полями отклоняется ошибкой 400
/// (доки RouterAI «Клонирование голоса по образцу»).
///
/// L10-voice-deadend: снимок выбора (voice, response_format, контракт
/// voice) приходит в request.parameters из GenerationRequest. Исполнитель
/// читает СНИМОК, а не изменяемую глобальную сессию AudioSelectionStore;
/// глобальная сессия остаётся только фоллбэком совместимости для старых
/// записей/вызовов без voice_contract. Контракт различает required /
/// optional / unknown: правило RouterAI не применяется ко всем
/// провайдерам — его передаёт каталог/модель в снимке.
///
/// Правило пользователя: локальная озвучка ответов чата идёт через
/// on-device TtsService и НИКОГДА не использует этот исполнитель.
class AudioSpeechExecutor extends GenerationExecutor {
  static const Duration _speechTimeout = Duration(seconds: 120);

  /// L10-audio-result-cost: сколько ждём быстрый GET стоимости, прежде
  /// чем доставить сохранённое аудио (не блокируя оплаченный результат
  /// ожиданием сети). На локальных/быстрых ответах сумма успевает войти
  /// прямо в GenCompleted; медленный GET догоняет отдельным событием.
  /// Публичные поля — тестовый шов (тест задаёт короткое окно).
  static Duration costGrace = const Duration(milliseconds: 800);

  /// Сколько ещё ждём позднюю стоимость после уже доставленного аудио,
  /// прежде чем честно оставить её неизвестной (поток закрывается).
  static Duration costLateWait = const Duration(seconds: 5);

  /// L12-routerai-tts-cost: паузы между повторными GET стоимости.
  /// Живой тест #928: единственный GET сразу после POST возвращался
  /// быстро с ещё не посчитанной стоимостью (total_cost null/0 или
  /// ошибка), исполнитель считал это финалом и карточка навсегда
  /// оставалась «стоимость неизвестна». Теперь GET повторяется с
  /// нарастающей паузой суммарно ~30 с; аудио при этом уже доставлено,
  /// факт догоняет отдельным GenCostUpdated. Публичное поле — тестовый
  /// шов (тест задаёт миллисекундные паузы).
  static List<Duration> costRetryDelays = const <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
  ];

  http.Client? _client;
  bool _cancelled = false;

  @override
  void cancel() {
    _cancelled = true;
    _client?.close();
    _client = null;
  }

  /// Повтор/ручной запрос стоимости по уже существующему X-Generation-Id:
  /// ТОЛЬКО `GET /generation?id=...`, без POST /audio/speech. Возвращает
  /// null при ошибке/некорректной сумме — новая генерация не создаётся.
  static Future<MessageCost?> fetchGenerationCost({
    required String baseUrl,
    required String apiKey,
    required String generationId,
    http.Client? client,
  }) async {
    final id = generationId.trim();
    if (id.isEmpty) return null;
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return null;
    final own = client == null;
    final c = client ?? http.Client();
    try {
      return await _AudioCommon.fetchCost(
        client: c,
        base: base,
        apiKey: apiKey,
        genId: id,
      );
    } finally {
      if (own) c.close();
    }
  }

  @override
  Stream<GenerationEvent> run(GenerationRequest request) async* {
    final client = _client = http.Client();
    try {
      final base = request.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      final model = _AudioCommon.outModelId(request.model);
      if (base.isEmpty || model.isEmpty) {
        yield const GenerationFailure(
          BadRequestError(
            details: 'Не указано подключение или модель озвучки.',
          ),
        );
        return;
      }
      final input = _AudioCommon.lastUserText(request.messages);
      if (input.trim().isEmpty) {
        yield const GenerationFailure(
          BadRequestError(
            details: 'Пустой текст для озвучки. Введите текст в поле ввода.',
          ),
        );
        return;
      }
      final refs = _inputReferences(request);
      final params = request.parameters;
      final contract = (params['voice_contract'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final legacyNoContract = contract.isEmpty;
      final paramVoice =
          params['voice'] is String ? (params['voice'] as String).trim() : '';
      final voice = paramVoice.isNotEmpty
          ? paramVoice
          : (legacyNoContract
              ? (AudioSelectionStore.voice ?? '').trim()
              : '');
      // L10-voice-deadend: голос обязателен только когда контракт это
      // подтверждает (каталог/документация выбранного провайдера).
      // optional — отправка без voice легальна; unknown — не выдаём
      // правило RouterAI за общее, а честно объясняем до POST.
      if (refs.isEmpty && voice.isEmpty) {
        if (contract == 'optional') {
          // ok: поле voice просто не отправляется.
        } else if (contract == 'required') {
          yield const GenerationFailure(
            BadRequestError(
              details: 'Выберите голос для озвучки: каталог/документация '
                  'модели требуют voice. Введите ID голоса из документации, '
                  'прикрепите образец клонирования или выберите другую модель.',
            ),
          );
          return;
        } else if (contract == 'unknown' || !legacyNoContract) {
          yield const GenerationFailure(
            BadRequestError(
              details: 'Не удалось подтвердить, обязателен ли голос для этой '
                  'модели. Укажите ID голоса из документации или выберите '
                  'модель с известным контрактом.',
            ),
          );
          return;
        } else {
          // Совместимость со старыми вызовами без снимка контракта:
          // прежняя локальная ошибка ДО отправки (A2-6-T-VOICE).
          yield const GenerationFailure(
            BadRequestError(
              details: 'Выберите голос для озвучки. Голос не выбран, '
                  'а образца голоса для клонирования нет.',
            ),
          );
          return;
        }
      }
      // L12-polza-tts-catalog: формат — только из снимка каталога.
      // Снимок есть (voice_contract), а response_format в нём нет —
      // каталог формат не дал (Polza Gemini/MAI/Deepgram): поле в
      // запрос НЕ отправляется, придуманные MP3/WAV не изобретаем.
      // Документированный контракт RouterAI сохраняется: его
      // google/gemini-*-tts и heygen-voice-1* отдают только pcm.
      // Старые вызовы без снимка — прежнее поведение совместимости.
      final provider = (params['audio_provider'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      final snapshotFormat =
          (params['response_format'] ?? '').toString().trim().toLowerCase();
      final String format;
      if (legacyNoContract) {
        format = _pcmOnlyModel(model)
            ? 'pcm'
            : _chooseFormat(request.parameters['response_format']);
      } else if (provider == 'routerai' && _pcmOnlyModel(model)) {
        format = 'pcm';
      } else {
        format = snapshotFormat;
      }
      final languageCode =
          (params['language_code'] ?? '').toString().trim();
      final body = <String, dynamic>{
        'model': model,
        'input': input,
        if (format.isNotEmpty) 'response_format': format,
        if (languageCode.isNotEmpty) 'language_code': languageCode,
        if (refs.isEmpty && voice.isNotEmpty) 'voice': voice,
        if (refs.isNotEmpty) 'input_references': refs,
      };
      if (_cancelled) return;
      // A2-1: Authorization: Bearer <ключ подключения> — без него
      // живой RouterAI отвечал 401. Префикс 'Bearer ' у ключа снимается.
      final req = http.Request('POST', Uri.parse('$base/audio/speech'))
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..headers.addAll(_AudioCommon.authHeaders(request.apiKey))
        ..body = jsonEncode(body);
      final resp = await client.send(req).timeout(_speechTimeout);
      final bytes = await resp.stream.toBytes();
      if (_cancelled) return;
      if (resp.statusCode != 200) {
        yield GenerationFailure(
          _AudioCommon.errorFor(
            resp.statusCode,
            utf8.decode(bytes, allowMalformed: true),
          ),
        );
        return;
      }

      // A2-6: пустое тело 200 проверяется ДО обёртки PCM в WAV.
      // Раньше пустой PCM проходил через wrapPcmInWav и превращался
      // в беззвучный 44-байтный WAV; mp3 проверялся корректно, но
      // теперь обе ветки дают одну и ту же честную ошибку.
      if (bytes.isEmpty) {
        yield const GenerationFailure(
          UnknownGenError(details: 'Провайдер вернул пустое аудио.'),
        );
        return;
      }

      var contentType =
          (resp.headers['content-type'] ?? '').toLowerCase();
      // L12-polza-tts-json: Polza /audio/speech отвечает НЕ сырыми
      // байтами, а JSON-конвертом {audio: base64, contentType,
      // usage:{cost_rub}} (доки Polza, POST Audio Speech). Раньше
      // тело трактовалось как аудио: JSON-текст заворачивался в
      // WAV-заголовок — отсюда шипение на живом тесте. RouterAI
      // отдаёт сырые байты, его путь не меняется.
      List<int> audioBytes = bytes;
      MessageCost? envelopeCost;
      final trimmed = utf8.decode(bytes, allowMalformed: true).trimLeft();
      if (contentType.contains('json') || trimmed.startsWith('{')) {
        Map<String, dynamic>? envelope;
        try {
          final decoded = jsonDecode(trimmed);
          if (decoded is Map) {
            envelope = decoded.cast<String, dynamic>();
          }
        } on FormatException {
          envelope = null;
        }
        final b64 = (envelope?['audio'] ?? '').toString().trim();
        if (envelope == null || b64.isEmpty) {
          yield const GenerationFailure(
            UnknownGenError(
              details: 'Провайдер вернул ответ без аудио.',
            ),
          );
          return;
        }
        final payload =
            b64.contains(',') ? b64.substring(b64.indexOf(',') + 1) : b64;
        try {
          audioBytes = base64Decode(payload.replaceAll(RegExp(r'\s'), ''));
        } on FormatException {
          yield const GenerationFailure(
            UnknownGenError(
              details: 'Провайдер вернул повреждённое аудио.',
            ),
          );
          return;
        }
        if (audioBytes.isEmpty) {
          yield const GenerationFailure(
            UnknownGenError(details: 'Провайдер вернул пустое аудио.'),
          );
          return;
        }
        final ct = (envelope['contentType'] ?? '')
            .toString()
            .trim()
            .toLowerCase();
        if (ct.isNotEmpty) contentType = ct;
        final usage = envelope['usage'];
        if (usage is Map) {
          final raw = usage['cost_rub'] ?? usage['cost'];
          final cost = raw is num
              ? raw.toDouble()
              : (raw is String ? double.tryParse(raw.trim()) : null);
          if (cost != null && cost.isFinite && cost >= 0) {
            envelopeCost = MessageCost(cost: cost, currency: 'RUB');
          }
        }
      }
      // L12-polza-tts-catalog: контейнер определяется по ФАКТУ ответа
      // (magic-байты, затем content-type, затем запрошенный формат
      // каталога), а не предположением приложения. Готовый WAV/MP3/
      // FLAC/OGG сохраняется как есть — раньше любой ответ при
      // «WAV (PCM)» заворачивался в WAV-заголовок поверх контейнера,
      // отсюда шипение; MP3-запрос модели без формата давал тишину.
      // Сырой PCM (нет контейнера) оборачивается в WAV: частота —
      // из content-type (rate=), иначе документированная для
      // Gemini TTS 24 кГц / heygen 44.1 кГц.
      // R-AUDIO-1-fix-analyze: явный тип List<int> (Uint8List и
      // WAV-контейнер — оба List<int>).
      List<int> data = audioBytes;
      var ext = _audioExtension(audioBytes, contentType, format);
      if (ext == 'pcm') {
        data = ArtifactMaterializer.wrapPcmInWav(
          audioBytes,
          sampleRate: _sampleRate(model, contentType),
        );
        ext = 'wav';
      }
      // Страховка после обёртки: для mp3 пустые байты уже отсечены
      // выше, для pcm пустой PCM тоже отсечён до wrapPcmInWav.
      if (data.isEmpty) {
        yield const GenerationFailure(
          UnknownGenError(details: 'Провайдер вернул пустое аудио.'),
        );
        return;
      }
      final path = await ArtifactMaterializer.materializeAudioBytes(
        data,
        ext: ext,
        prompt: input,
        modelId: model,
      );
      if (path == null) {
        yield const GenerationFailure(
          UnknownGenError(
            details: 'Не удалось сохранить синтезированное аудио.',
          ),
        );
        return;
      }
      final genId = (resp.headers['x-generation-id'] ??
              resp.headers['X-Generation-Id'] ??
              '')
          .trim();

      // Оценка по каталожной цене за символы (снимок запроса):
      // применяется ТОЛЬКО когда фактическую стоимость провайдер
      // не вернул, и помечается isEstimate — факт не подменяется.
      final estimatedCost = _estimatedCost(params, input);

      // L10-audio-result-cost: файл уже сохранён и оплачен. Без ID
      // фактической стоимости не будет — доставляем с оценкой по
      // каталогу, если цена за символы есть, иначе cost null.
      if (genId.isEmpty) {
        yield GenCompleted(
          jobId: '',
          localPath: path,
          kind: 'audio',
          cost: envelopeCost ?? estimatedCost,
        );
        return;
      }

      // Запускаем GET стоимости, но НЕ ждём его бесконечно до доставки:
      // быстрый ответ успевает войти в GenCompleted (совместимость),
      // медленный — догоняет после доставки отдельным GenCostUpdated.
      var costDone = false;
      MessageCost? firstCost;
      final costFuture = _AudioCommon.fetchCostWithRetries(
        client: client,
        base: base,
        apiKey: request.apiKey,
        genId: genId,
        delays: costRetryDelays,
        isCancelled: () => _cancelled,
      ).then((c) {
        costDone = true;
        firstCost = c;
        return c;
      });

      try {
        await costFuture.timeout(costGrace);
      } on TimeoutException {
        // GET ещё идёт — доставляем сохранённое аудио немедленно.
      }

      if (costDone) {
        yield GenCompleted(
          jobId: genId,
          localPath: path,
          kind: 'audio',
          // Факт провайдера приоритетен; нет факта — оценка по
          // каталожной цене за символы (isEstimate), если она есть.
          cost: firstCost ?? envelopeCost ?? estimatedCost,
        );
        return;
      }

      // Аудио доступно независимо от исхода GET стоимости.
      yield GenCompleted(
        jobId: genId,
        localPath: path,
        kind: 'audio',
      );

      // L12-routerai-tts-cost: ждём весь цикл повторов (~30 с), а не
      // прежние 5 с одного GET; карточка обновится GenCostUpdated,
      // «стоимость неизвестна» останется только после исчерпания
      // повторов. Поздний факт приоритетен; факта нет — оценка по
      // каталогу (Polza). costLateWait — тестовый шов совместимости.
      final lateCost = await costFuture;
      final deliveredCost = lateCost ?? envelopeCost ?? estimatedCost;
      if (deliveredCost != null && !_cancelled) {
        yield GenCostUpdated(jobId: genId, cost: deliveredCost);
      }
    } on TimeoutException {
      if (!_cancelled) {
        yield const GenerationFailure(
          JobTimeout(details: 'Озвучка не завершилась за отведённое время.'),
        );
      }
    } catch (e) {
      if (!_cancelled) {
        final friendly = FriendlyError.fromException(e);
        var gen = friendly.toGenError();
        // Сохраняем прежний контракт аудио-исполнителя: любой сетевой
        // сбой — NetworkError, но без сырого $e и секретов.
        if (gen is UnknownGenError) {
          gen = const NetworkError(details: '');
        }
        yield GenerationFailure(gen);
      }
    } finally {
      _client = null;
      client.close();
    }
  }

  /// Модели, отдающие только pcm: google/gemini-*-tts (24 кГц)
  /// и heygen/heygen-voice-1* (44.1 кГц) — доки RouterAI.
  static bool _pcmOnlyModel(String model) {
    final l = model.toLowerCase();
    if (l.contains('heygen')) return true;
    return (l.contains('google') || l.contains('gemini')) &&
        l.contains('tts');
  }

  /// Частота дискретизации сырого pcm-ответа: явный `rate=` из
  /// content-type приоритетен; иначе heygen — 44.1 кГц, остальные
  /// (Gemini TTS) — 24 кГц (документированные значения).
  static int _sampleRate(String model, [String contentType = '']) {
    final m = RegExp(r'rate=(\d+)').firstMatch(contentType);
    final rate = m == null ? null : int.tryParse(m.group(1)!);
    if (rate != null && rate > 0) return rate;
    return model.toLowerCase().contains('heygen') ? 44100 : 24000;
  }

  /// Расширение фактического контейнера ответа: magic-байты ->
  /// content-type -> запрошенный формат каталога. 'pcm' означает
  /// сырой PCM без контейнера (нужна WAV-обёртка).
  static String _audioExtension(
    List<int> bytes,
    String contentType,
    String requestedFormat,
  ) {
    bool startsWith(List<int> magic, [int offset = 0]) {
      if (bytes.length < offset + magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (bytes[offset + i] != magic[i]) return false;
      }
      return true;
    }

    // RIFF....WAVE — готовый WAV, заголовок повторно не добавляем.
    if (startsWith(const <int>[0x52, 0x49, 0x46, 0x46]) &&
        startsWith(const <int>[0x57, 0x41, 0x56, 0x45], 8)) {
      return 'wav';
    }
    if (startsWith(const <int>[0x49, 0x44, 0x33]) || // ID3
        (bytes.length >= 2 &&
            bytes[0] == 0xFF &&
            (bytes[1] & 0xE0) == 0xE0)) {
      return 'mp3';
    }
    if (startsWith(const <int>[0x4F, 0x67, 0x67, 0x53])) return 'ogg';
    if (startsWith(const <int>[0x66, 0x4C, 0x61, 0x43])) return 'flac';
    if (startsWith(const <int>[0x66, 0x74, 0x79, 0x70], 4)) return 'm4a';

    final ct = contentType;
    if (ct.contains('pcm') || ct.contains('l16')) return 'pcm';
    if (ct.contains('mpeg') || ct.contains('mp3')) return 'mp3';
    if (ct.contains('wav') || ct.contains('wave')) return 'wav';
    if (ct.contains('ogg') || ct.contains('opus')) return 'ogg';
    if (ct.contains('flac')) return 'flac';
    if (ct.contains('aac')) return 'aac';
    if (ct.contains('mp4') || ct.contains('m4a')) return 'm4a';

    final f = requestedFormat.trim().toLowerCase();
    if (f == 'pcm') return 'pcm';
    if (const <String>{'mp3', 'wav', 'flac', 'opus', 'aac', 'ogg', 'm4a'}
        .contains(f)) {
      return f == 'opus' ? 'ogg' : f;
    }
    // Формат каталог не дал и контейнер не опознан: ответ трактуем
    // как сырой PCM (Gemini TTS) и оборачиваем в WAV, а не сохраняем
    // беззаголовочный поток под чужим расширением.
    return 'pcm';
  }

  /// Оценка стоимости по снимку каталожной цены за миллион символов;
  /// null — цены в снимке нет (токенная цена Gemini и т.п.).
  static MessageCost? _estimatedCost(
    Map<String, dynamic> params,
    String input,
  ) {
    final raw = params['tts_per_million_characters'];
    final price = raw is num
        ? raw.toDouble()
        : (raw is String ? double.tryParse(raw.trim()) : null);
    if (price == null || !price.isFinite || price < 0) return null;
    final chars = input.runes.length;
    if (chars <= 0) return null;
    final currency =
        (params['tts_currency'] ?? '').toString().trim().toUpperCase();
    return MessageCost(
      cost: price * chars / 1000000,
      currency: currency.isEmpty ? 'RUB' : currency,
      isEstimate: true,
    );
  }

  /// Формат: снимок запроса (GenerationRequest.parameters) приоритетен;
  /// глобальный AudioSelectionStore — только совместимый фоллбэк, когда
  /// снимок не передал response_format. Только mp3/pcm.
  static String _chooseFormat(Object? param) {
    final fromParam = param is String ? param.trim().toLowerCase() : '';
    final stored = AudioSelectionStore.responseFormat?.trim().toLowerCase();
    final chosen = fromParam.isNotEmpty
        ? fromParam
        : ((stored != null && stored.isNotEmpty) ? stored : 'mp3');
    return chosen == 'pcm' ? 'pcm' : 'mp3';
  }

  /// Образцы голоса для клонирования: pass-through из
  /// parameters['input_references'] либо сборка из input_audio-частей
  /// сообщений — data URI С префиксом (формат доков RouterAI:
  /// "data:audio/wav;base64,..." / "data:audio/mpeg;base64,...").
  List<Map<String, dynamic>> _inputReferences(GenerationRequest request) {
    final out = <Map<String, dynamic>>[];
    final raw = request.parameters['input_references'];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) out.add(Map<String, dynamic>.from(item));
      }
    }
    if (out.isEmpty) {
      for (final part in _AudioCommon.audioParts(request.messages)) {
        out.add(<String, dynamic>{
          'type': 'input_audio',
          'input_audio': <String, dynamic>{
            'data': 'data:audio/${_AudioCommon.audioMime(part.format)};'
                'base64,${part.data}',
          },
        });
      }
    }
    return out;
  }
}

/// Исполнитель распознавания речи (STT) RouterAI (R-AUDIO-1):
/// POST {base}/audio/transcriptions, JSON {model, input_audio: {data
/// (сырой base64 БЕЗ префикса data:), format}} и заголовком
/// Authorization: Bearer <ключ> (A2-1). Ответ — JSON
/// {"text": ..., "usage": {"seconds", "cost" (рубли), ...}}; текст
/// уходит в чат как [GenerationDelta], фактическая стоимость — в
/// [GenCompleted] (usage.cost либо X-Generation-Id -> /generation).
class AudioTranscriptionExecutor extends GenerationExecutor {
  static const Duration _transcribeTimeout = Duration(seconds: 120);

  http.Client? _client;
  bool _cancelled = false;

  @override
  void cancel() {
    _cancelled = true;
    _client?.close();
    _client = null;
  }

  @override
  Stream<GenerationEvent> run(GenerationRequest request) async* {
    final client = _client = http.Client();
    try {
      final base = request.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
      final model = _AudioCommon.outModelId(request.model);
      if (base.isEmpty || model.isEmpty) {
        yield const GenerationFailure(
          BadRequestError(
            details: 'Не указано подключение или модель распознавания.',
          ),
        );
        return;
      }
      final audios = _AudioCommon.audioParts(request.messages);
      if (audios.isEmpty) {
        yield const GenerationFailure(
          BadRequestError(
            details: 'Прикрепите аудиофайл (wav, mp3, m4a, ogg, flac, '
                'aac, webm) для распознавания речи.',
          ),
        );
        return;
      }
      final language =
          (request.parameters['language'] ?? '').toString().trim();

      // A2-6: несколько прикреплённых аудио больше не выбрасываются
      // молча. Каждый файл распознаётся отдельным POST
      // /audio/transcriptions; тексты объединяются переводом строки,
      // фактическая стоимость суммируется из usage.cost (либо
      // дозапрашивается по X-Generation-Id, если usage.cost не пришёл).
      final transcripts = <String>[];
      final genIds = <String>[];
      var hasCost = false;
      var totalCost = 0.0;

      void addCost(num value) {
        hasCost = true;
        totalCost += value.toDouble();
      }

      for (var i = 0; i < audios.length; i++) {
        if (_cancelled) return;
        final part = audios[i];
        final body = <String, dynamic>{
          'model': model,
          'input_audio': <String, dynamic>{
            'data': part.data,
            'format': part.format,
          },
          if (language.isNotEmpty) 'language': language,
        };
        // A2-1: Authorization: Bearer <ключ подключения> — без него
        // живой RouterAI отвечал 401.
        final req = http.Request(
          'POST',
          Uri.parse('$base/audio/transcriptions'),
        )
          ..followRedirects = false
          ..headers['Content-Type'] = 'application/json'
          ..headers.addAll(_AudioCommon.authHeaders(request.apiKey))
          ..body = jsonEncode(body);
        final resp = await client.send(req).timeout(_transcribeTimeout);
        final bytes = await resp.stream.toBytes();
        if (_cancelled) return;
        final text = utf8.decode(bytes, allowMalformed: true);
        if (resp.statusCode != 200) {
          yield GenerationFailure(
            _AudioCommon.errorFor(resp.statusCode, text),
          );
          return;
        }

        String transcript = '';
        MessageCost? cost;
        try {
          final j = jsonDecode(text);
          if (j is Map) {
            transcript = (j['text'] as String?) ?? '';
            final usage = j['usage'];
            if (usage is Map) {
              final rawCost = usage['cost'];
              if (rawCost is num) {
                cost = MessageCost(
                  cost: rawCost.toDouble(),
                  currency: 'RUB',
                );
              }
            }
          }
        } catch (_) {}

        final genId = (resp.headers['x-generation-id'] ??
                resp.headers['X-Generation-Id'] ??
                '')
            .trim();
        if (genId.isNotEmpty) genIds.add(genId);

        final parsedAmount = cost?.cost;
        if (parsedAmount != null && parsedAmount.isFinite) {
          addCost(parsedAmount);
        } else if (genId.isNotEmpty) {
          // A2-6: usage.cost не пришёл — фактическая стоимость по
          // X-Generation-Id через GET /generation (доки RouterAI).
          final fetched = await _AudioCommon.fetchCost(
            client: client,
            base: base,
            apiKey: request.apiKey,
            genId: genId,
          );
          final fetchedAmount = fetched?.cost;
          if (fetchedAmount != null && fetchedAmount.isFinite) {
            addCost(fetchedAmount);
          }
        }

        if (transcript.trim().isEmpty) {
          if (audios.length == 1) {
            yield const GenerationFailure(
              UnknownGenError(
                details: 'Провайдер не вернул текст распознавания.',
              ),
            );
            return;
          }
          // Явное предупреждение вместо молчаливого пропуска файла.
          transcripts.add('Аудио ${i + 1}: не распознано.');
        } else {
          transcripts.add(transcript.trim());
        }
      }

      if (_cancelled) return;
      yield GenerationDelta(content: transcripts.join('\n'));
      if (hasCost && totalCost.isFinite) {
        yield GenCompleted(
          jobId: genIds.isEmpty ? '' : genIds.join(','),
          localPath: '',
          remoteUrl: '',
          kind: 'transcription',
          cost: MessageCost(cost: totalCost, currency: 'RUB'),
        );
      }
    } on TimeoutException {
      if (!_cancelled) {
        yield const GenerationFailure(
          JobTimeout(
            details: 'Распознавание не завершилось за отведённое время.',
          ),
        );
      }
    } catch (e) {
      if (!_cancelled) {
        final friendly = FriendlyError.fromException(e);
        var gen = friendly.toGenError();
        if (gen is UnknownGenError) {
          gen = const NetworkError(details: '');
        }
        yield GenerationFailure(gen);
      }
    } finally {
      _client = null;
      client.close();
    }
  }
}
