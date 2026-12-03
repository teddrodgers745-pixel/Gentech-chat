НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага
Сервер i2-теста (`_I2MediaServer._handle`) матчит пути С префиксом `/v1`
(`POST .../v1/media`, `GET .../v1/media/aig_i2stuck1`), а исполнитель
`ImagesApiExecutor` по фактическому контракту Polza опрашивает
`{baseUrl}/media/{id}` БЕЗ `/v1`. Base URL в тесте —
`http://127.0.0.1:PORT` (без `/v1` в пути), поэтому реальный poll шёл как
`/media/aig_i2stuck1`, не попадал ни в одну ветку сервера → 404 →
`GenerationFailure` (не `JobStatusUnknown`) → PendingPart снят, ImagePart
не поставлен, `expect(server.statusGets, greaterThanOrEqualTo(1))` падал
с «Actual: 0». Зелёный образец — i1-тест (`req.uri.path.contains('/media/')`,
без /v1). Продакшен (`handleRestoredJobEvent`, кнопка «Повторить»)
проверен и не виноват — не тронут.

## Что изменено (только test-harness, файл test/i2_image_restore_chat_test.dart)
1. Матчеры веток `_handle` приведены к фактическому контракту исполнителя:
   POST — `path.endsWith('/media')` (было `'/v1/media'`); GET статуса —
   `path.contains('/media/aig_i2stuck1')` (было `'/v1/media/aig_i2stuck1'`).
   Ветку файлов (`/files/i2-final.png`) не трогал — она без /v1 и в порядке.
2. Собственные проверки путей в тесте приведены туда же:
   `'GET' + '/media/aig_i2stuck1'` в `server.paths.any(...)`, POST {base}/media — 0.
3. Все комментарии с `/v1` (шапка, доккомментарии `createPosts`/`statusGets`,
   инлайн у веток и проверок) исправлены на `{base}/media` / `/media/{id}`,
   чтобы следующий читатель не вернул /v1 обратно. Проверки приёмки
   сохранены ДОСЛОВНО (смысл/числа не менялись — только литерал пути и
   формулировки reason'ов под фактический контракт).
4. Продакшен (lib/) не тронут. Импорты не менялись — неиспользуемых нет.

## Как проверить живым тестом
- Локальный HttpServer на loopback + `HttpOverrides.runWithHttpOverrides`
  (реальный dart:io-клиент, паттерн i1/f1 из heal2) → `resumePendingJobById('aig_i2stuck1')`.
- Ожидаемо: POST {base}/media — 0 вызовов (задача не создаётся заново);
  statusGets ≥ 1 по GET /media/aig_i2stuck1 (первый опрос — completed);
  после completed PendingPart заменён на ImagePart, VideoPart отсутствует.
- `flutter test test/i2_image_restore_chat_test.dart` — зелёный;
  полный набор `flutter test` в CI — все остальные I2-T-* и остальные
  файлы не задеты (изменён только этот тест-harness).
