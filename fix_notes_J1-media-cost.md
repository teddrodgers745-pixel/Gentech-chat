НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

J1-media-cost (grep по agent @ 5215eb0, живые тесты 2026-11-29):
`ImagePart` и `VideoPart` физически не имели поля `MessageCost? cost` —
медиа-части не могли нести стоимость. `_costWidgets` в MessageView рисовал
строку стоимости только для `TextPart.cost != null`, а `GenCompleted`
несло только jobId/localPath/remoteUrl: usage из ответа задачи
GET /v1/media/{id} никто не читал (media_status_poller — только каркас
цикла, разбор у вызывающих исполнителей). Итог: ни видео (~13:04), ни
картинки (~13:21) не показывали потраченное.

Формат usage подтверждён по докам Polza (api-reference/media/status.md,
MediaUsagePresenter): `usage: {input_units, output_units, duration_seconds,
input_tokens, output_tokens, total_tokens, cost_rub, cost}` — сумма
в рублях, токены идут ключами input_tokens/output_tokens.

## Что изменено по слоям

1. Модель:
   - `lib/core/models/message_part.dart`: в `ImagePart` и `VideoPart`
     добавлено `final MessageCost? cost` (nullable-контракт R4: null —
     usage нет, ноль не подставляется), опциональный параметр в
     `.fromPath/.fromUrl`, copyWith, toJson/fromJson, equality/hashCode
     учитывают cost (как у TextPart). `MessageCost.fromUsage` читает
     запасные ключи `input_tokens`/`output_tokens` (медиа-ответы), прежний
     порядок для текстовых ответов не изменён. Добавлен
     `MessageCost.findUsageIn` — рекурсивный поиск usage-карты в JSON.
   - `lib/core/generation/generation_event.dart`: выбрано МЕНЬШЕЕ изменение
     — в `GenCompleted` добавлено новое поле `MessageCost? cost`
     (UsageReceived не вводился, чтобы не плодить второй механизм).
2. Сервис/исполнитель (оба пути):
   - `async_job_executor.dart` (`_watch` → GenCompleted): `_PollResult`
     получил `cost`, `_parsePollBody` разбирает usage из ответа задачи;
     usage из ответа создания учтён для мгновенной генерации (`_CreateResult.cost`,
     direct-путь). При отсутствии usage cost остаётся null.
   - `images_api_executor.dart` (`_pollMediaStatus` → GenCompleted):
     `_ImagePollState.cost` из usage ответа задачи; usage синхронного
     ответа создания (`_usageFromBody`); в GenCompleted — `cost: usageCost`.
3. UI:
   - `message_view.dart` `_costWidgets`: приоритет TextPart.cost (прежнее
     поведение F3), иначе cost из ImagePart/VideoPart; тот же контракт
     F3 — токены всегда, когда известны; сумма только при известной
     валюте И включённом showCost (showCost=false скрывает только сумму).
     Медиа-часть без cost → честная строка «Стоимость неизвестна»
     (не сумма, тумблером не гейтится), без падения.
   - `chat_screen.dart`: GenCompleted в `_generateVideo` (строка ~1429)
     и в `_handleRestoredEvent` (строка ~322) прикрепляет `ev.cost` к
     VideoPart (+ `_addKnownRub` для видео); в `_generateImage` GenCompleted
     захватывает cost, и фактический usage приоритетнее предварительной
     оценки каталога при формировании TextPart со стоимостью (оценка
     остаётся fallback'ом — оценка и списание раздельны, R4).
4. `media_status_poller.dart` не менялся: это каркас цикла (интервалы/
   повторы/отмена), разбор ответа по контракту остаётся у исполнителей
   (attemptFn возвращает их собственные типы) — изменений контракт не требует.
5. Тесты `test/f3_cost_line_widget_test.dart`: добавлены
   J1-T-IMAGE-COST (data-URL ImagePart → «≈ 1,875 ₽ · 30 ток.»),
   J1-T-VIDEO-COST (VideoPart → «≈ 2,5 ₽ · 30 ток.», video_player-канал
   замокан «висящим» ответом — контроллер не инициализируется, ошибок нет),
   J1-T-COST-OFF (медиа + showCost=false → «30 ток.» без «≈»),
   J1-T-COST-UNKNOWN (медиа без usage → «Стоимость неизвестна»).

## Как проверить живым тестом

1. Flutter: `flutter test test/f3_cost_line_widget_test.dart` — все 10 тестов
   зелёные (6 старых F3 + 4 новых J1).
2. Живой сценарий видео: сгенерировать видео Seedance с включённым
   showCost → после completed под видео появляется «≈ X ₽ · N ток.»
   из usage задачи (лог опроса `AsyncJobExecutor POLL ... usage: {...}`).
3. Живой сценарий картинки: сгенерировать изображение (Flux) → под
   картинкой строка с фактическим списанием (usage имеет приоритет над
   оценкой каталога).
4. Сетевой сбой/нет usage: провайдер вернул ответ без usage → «Стоимость
   неизвестна», приложение не падает.
5. Тумблер «Показывать стоимость» выкл → сумма скрыта, токены видны.

## Замечания / границы

- Сериализация частей сообщения живёт в `lib/models/chat_message.dart`
  (файл в блоке КОД не прислан — для round-trip стоимости в истории чата
  при её посчастовой сериализации достаточно добавить ключ `cost` через
  уже добавленные `ImagePart.toJson/fromJson` / `VideoPart.toJson/fromJson`;
  существующая запись/чтение не ломаются — поле опционально).
- Публичный опрос медиа-задачи инструмента (`pollMediaJob` → ToolMedia)
  cost пока не несёт: у ToolMedia нет поля стоимости — перенос фактического
  списания в модель-инструмент требует расширения ToolMedia и затрагивает
  ChatService/ModelToolStreamRunner; это отдельный follow-up (usage до
  события ToolCallFinished сейчас не доходит, открытый F3 follow-up
  по usage из пункта 3 evidence).
