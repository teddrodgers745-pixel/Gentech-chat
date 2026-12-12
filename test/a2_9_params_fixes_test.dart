// A2-9: параметры — мёртвые ключи, молчаливая подмена, утечка между
// подключениями.
//
// Проверяется полный путь State/Service (ActiveModelController ->
// ParameterTranslator -> RouterAI-тело):
//  - A2-9-T-GIF: запрошенный output_format ('gif') доходит до тела
//    POST /images; ключи output_format/background создаются ТОЛЬКО когда
//    реально заданы (не «мёртвые» и не выдуманные);
//  - A2-9-T-SWITCH: значение модели А, не входящее в список модели Б,
//    НЕ подменяется первым значением каталога — ключ не отправляется
//    (модель Б использует собственный честный дефолт);
//  - A2-9-T-CONN: merged-параметры кэшируются по (connectionId, modelId) —
//    параметры одного подключения не утекают в другое, чипы/параметры
//    меняются при переключении подключения;
//  - A2-9-T-SIZE: пиксельные размеры из supported_image_sizes
//    ('1024x1024') идут в 'size' тела, а НЕ в 'resolution' (IM1-7);
//    тир image_size — только 1K/2K/4K/512 (IM1-8, проверка через
//    фикстуру каталога).

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ignore: avoid_relative_lib_imports
import '../lib/core/catalog/parsing/routerai_parser.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/active_model_controller.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/generation/parameter_translator.dart';
// ignore: avoid_relative_lib_imports
import '../lib/core/models/param_spec.dart';

ModelParameters _spec({
  String type = 'image',
  List<String> aspectRatios = const <String>[],
  DurationRange? durations,
  List<String> resolutions = const <String>[],
  List<String> sizes = const <String>[],
  List<String> qualities = const <String>[],
}) {
  return ModelParameters(
    type: type,
    aspectRatios: List<String>.of(aspectRatios),
    durations: durations,
    resolutions: List<String>.of(resolutions),
    sizes: List<String>.of(sizes),
    qualities: List<String>.of(qualities),
    constraints: const <String>[],
    confidence: 'connection',
    isUserDefined: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues(<String, Object>{});

  setUp(() {
    ActiveModelController.debugResetPublishedParams();
  });

  test('A2-9-T-GIF: запрошенный GIF доходит до тела POST /images',
      () async {
    ActiveModelController.debugPublishFor(
      'routerai',
      'flare/gpt-image-2.6-flare',
      _spec(aspectRatios: <String>['1:1']),
    );

    final translated = await ParameterTranslator.translateWithCatalog(
      modelId: 'flare/gpt-image-2.6-flare',
      rawParams: <String, dynamic>{'output_format': 'gif'},
      fallback: () => <String, dynamic>{},
    );
    expect(translated['output_format'], 'gif');

    // Полный путь до RouterAI-тела POST /images (R-MEDIA-1).
    final body = ParameterTranslator.toRouterAiImageBody(
      'flare/gpt-image-2.6-flare',
      'нарисуй кота',
      translated,
    );
    expect(body['output_format'], 'gif');
    expect(body['model'], 'flare/gpt-image-2.6-flare');
  });

  test('A2-9-T-GIF (мёртвый ключ): без запроса output_format/background '
      'ключи в тело не создаются', () async {
    ActiveModelController.debugPublishFor(
      'routerai',
      'flare/gpt-image-2.6-flare',
      _spec(aspectRatios: <String>['1:1']),
    );
    final translated = await ParameterTranslator.translateWithCatalog(
      modelId: 'flare/gpt-image-2.6-flare',
      rawParams: <String, dynamic>{},
      fallback: () => <String, dynamic>{},
    );
    expect(translated.containsKey('output_format'), isFalse,
        reason: 'каталог/запрос не объявили output_format — ключа нет');
    expect(translated.containsKey('background'), isFalse);
  });

  test('A2-9-T-SWITCH: 16:9 модели А не подменяется первым значением '
      'у модели Б', () async {
    ActiveModelController.debugPublishFor(
      'polza',
      'family/model-b',
      _spec(aspectRatios: <String>['1:1', '4:3']),
    );
    // Спецификация опубликована под подключением 'polza' — активным
    // подключением тоже делаем 'polza', иначе mergedParamsFor ищет
    // с префиксом '__none__' и промахивается (транслятор уходит в ветку
    // «без каталога» и не отбрасывает 16:9).
    ActiveModelController.debugSetConnectionId('polza');

    final translated = await ParameterTranslator.translateWithCatalog(
      modelId: 'family/model-b',
      rawParams: <String, dynamic>{'aspect_ratio': '16:9'},
      fallback: () => <String, dynamic>{},
    );
    expect(
      translated.containsKey('aspect_ratio'),
      isFalse,
      reason: '16:9 не входит в список модели Б: ключ не отправляется '
          '(честный дефолт модели Б), без молчаливой подмены первым '
          'значением каталога',
    );

    // Валидное значение модели Б доходит как есть.
    final ok = await ParameterTranslator.translateWithCatalog(
      modelId: 'family/model-b',
      rawParams: <String, dynamic>{'aspect_ratio': '4:3'},
      fallback: () => <String, dynamic>{},
    );
    expect(ok['aspect_ratio'], '4:3');

    // Видео-путь: то же правило в toVideoBody.
    final videoBody = ParameterTranslator.toVideoBody(
      const UniversalParams(aspectRatio: '16:9', duration: 5),
      _spec(
        type: 'video',
        aspectRatios: <String>['1:1'],
        durations: DurationRange(min: 4, max: 10),
      ),
    );
    expect(videoBody.containsKey('aspect_ratio'), isFalse);
    expect(videoBody['duration'], 5);

    // Качество: явно выбранное значение вне списка тоже не подменяется.
    final qualityBody = ParameterTranslator.toImageBody(
      const UniversalParams(quality: 'hdr'),
      _spec(qualities: <String>['standard']),
    );
    expect(qualityBody.containsKey('quality'), isFalse);
  });

  test('A2-9-T-CONN: параметры одного подключения не утекают в другое',
      () {
    ActiveModelController.debugPublishFor(
      'polza',
      'shared/model-x',
      _spec(aspectRatios: <String>['1:1', '16:9']),
    );
    ActiveModelController.debugPublishFor(
      'routerai',
      'shared/model-x',
      _spec(aspectRatios: <String>['21:9']),
    );

    // Активное подключение — Polza: параметры (чипы панели) ползовские.
    ActiveModelController.debugSetConnectionId('polza');
    expect(
      ActiveModelController.mergedParamsFor('shared/model-x')!.aspectRatios,
      <String>['1:1', '16:9'],
    );

    // «Переключили подключение» на RouterAI — параметры меняются на
    // параметры текущего подключения.
    ActiveModelController.debugSetConnectionId('routerai');
    expect(
      ActiveModelController.mergedParamsFor('shared/model-x')!.aspectRatios,
      <String>['21:9'],
    );

    // Подключение без публикации этой модели — параметров нет (утечки
    // из другого подключения нет).
    ActiveModelController.debugSetConnectionId('other-conn');
    expect(ActiveModelController.mergedParamsFor('shared/model-x'), isNull);

    // Обратный переключение обратно — Polza-параметры на месте.
    ActiveModelController.debugSetConnectionId('polza');
    expect(
      ActiveModelController.mergedParamsFor('shared/model-x')!.aspectRatios,
      contains('16:9'),
    );
  });

  test('A2-9-T-CONN: до переключения подключения кэш пуст — '
      'параметры не читаются вовсе', () {
    ActiveModelController.debugPublishFor(
      'polza',
      'shared/model-y',
      _spec(aspectRatios: <String>['1:1']),
    );
    // Активное подключение ещё не определено.
    expect(ActiveModelController.mergedParamsFor('shared/model-y'), isNull);
  });

  test('A2-9-T-SWITCH (защита фоллбэка): выбранные параметры одной модели '
      'не подставляются другой', () {
    // Никакой резолв не выполнялся — статические выборы не считаются
    // принадлежащими модели.
    expect(
      ActiveModelController.fallbackSelectionsBelongTo('any/model'),
      isFalse,
    );
  });

  test('A2-9-T-SIZE: supported_image_sizes — это size, а не resolution',
      () {
    // Фикстура каталога RouterAI: пиксельные размеры + тиры разрешения.
    final entry = RouterAiParser.parseEntry(
      <String, dynamic>{
        'id': 'test/px-model',
        'architecture': <String, dynamic>{
          'input_modalities': <String>['text'],
          'output_modalities': <String>['image'],
        },
        'supported_image_sizes': <String>['1024x1024'],
        'supported_resolutions': <String>['1K', '2K'],
      },
      'routerai',
    )!;
    // Парсер (IM1-7): пиксельные размеры — в mediaParams['sizes'],
    // тиры — в resolutions.
    expect(entry.resolutions, <String>['1K', '2K']);
    expect(entry.mediaParams['sizes'], <String>['1024x1024']);

    // Контроллер: mediaParams['sizes'] -> ModelParameters.sizes.
    final params = ActiveModelController.paramsFromCatalogForTest(entry);
    expect(params, isNotNull);
    expect(params!.sizes, <String>['1024x1024']);
    expect(params.resolutions, <String>['1K', '2K']);

    // Транслятор: тело несёт size: '1024x1024', а НЕ resolution.
    final body = ParameterTranslator.toImageBody(
      const UniversalParams(),
      _spec(
        resolutions: <String>['1K', '2K'],
        sizes: <String>['1024x1024'],
      ),
    );
    expect(body['size'], '1024x1024');
    expect(body['resolution'], isNot('1024x1024'));

    // Пиксельный размер, пришедший под ключом resolution, перекладывается
    // в size при чтении сырых параметров.
    final raw = UniversalParams.fromRaw(<String, dynamic>{
      'resolution': '1024x1024',
    });
    expect(raw.size, '1024x1024');
    expect(raw.resolution, isNull);
  });

  test('A2-9-T-SIZE (полный путь): resolution-пиксели уходят в size тела',
      () async {
    ActiveModelController.debugPublishFor(
      'routerai',
      'test/px-model',
      _spec(resolutions: <String>['1K', '2K'], sizes: <String>['1024x1024']),
    );
    final translated = await ParameterTranslator.translateWithCatalog(
      modelId: 'test/px-model',
      rawParams: <String, dynamic>{'resolution': '1024x1024'},
      fallback: () => <String, dynamic>{},
    );
    expect(translated['size'], '1024x1024');
    expect(translated['resolution'], isNot('1024x1024'));
  });
}
