```markdown
НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

`ParameterTranslator.toPolzaMediaInput` собирал `input.images` как список СТРОК
(URL / data-URI), хотя OpenAPI-схема Polza (api-reference/media/create.md,
`MediaFileDto`) требует список ОБЪЕКТОВ `{"type": "url"|"base64", "data": ...}`
с обоими обязательными полями. Комментарий над методом прямо утверждал неверное
(«список строк») — G2 неверно прочитал доку. Сервер не валидирует такие элементы
как файлы и молча их выбрасывает: модель получала только промпт, поэтому видео с
прикреплённым JPEG-кадром уходило «в другое» (живой симптом 2026-11-29 ~17:12–17:18),
при этом 400 не возвращался и счётчик «до семи» показывался (каталог при чём —
grok-imagine-video-1-5 parameters.images max=7 — проверен, лимит работает).

## Что изменено по слоям

1. **Транслятор** (`lib/core/generation/parameter_translator.dart`):
   - `toPolzaMediaInput` теперь отдаёт `out['images']` через новый хелпер
     `_mediaFileReferencesFrom` — список объектов `{type, data}`:
       - строка начинается с `http://`/`https://` → `{"type": "url", ...}`;
       - `data:`-URI или «голый» base64 → `{"type": "base64", ...}`
         (дока: base64 допустим с data URI и без; выбор зафиксирован в
         комментарии — «остальное» трактуется как base64, а не выбрасывается).
   - `_referenceImagesFrom` сохранён (промежуточный строковый формат внутри
     `translateWithCatalog` не менялся — все потребители продолжают работать),
     дополнительно принимает элементы-объекты `{type, data}` (берёт поле `data`).
   - Сохранены обрезка по `maxReferenceImages` (лимит каталога, 7 у Грока) и
     правило «референсов нет — ключа `images` нет».
   - Обновлены вводившие в заблуждение комментарии (строки 411–415 и комментарий
     в `translateWithCatalog`).
2. **Исполнители** (`async_job_executor.dart`, `images_api_executor.dart`):
   изменений НЕ потребовалось — оба кладут результат `toPolzaMediaInput` в тело
   POST /v1/media без перекодирования и фильтрации, объекты проходят как есть.
3. **Тесты** (`test/g2_media_references_test.dart`):
   - Ловушка F3 устранена: `G2-T-TRANSLATOR-IMAGES-IN-MEDIA-INPUT` больше НЕ
     утверждает строковый формат. Разбит на именованные кейсы по таблице приёмки:
     K1-T-VIDEO-OBJECTS, K1-T-IMAGE-OBJECTS (объекты {type,data} для data-URI),
     K1-T-URL (`https://example.com/photo.jpg` → `{"type":"url",...}`),
     K1-T-MAX (9 → 7 объектов, порядок сохранён, каждый с type+data),
     K1-T-NO-REFS (ключа `images` нет, в т.ч. для пустого списка).
   - Шапка-трассировка обновлена (объекты MediaFileDto вместо «списка строк»).
   - Импорты не «осиротели»: dart:convert/dart:io и все package-импорты
     по-прежнему используются (base64Decode/File, тесты композера сохранены).

## Как проверить живым тестом

`flutter test test/g2_media_references_test.dart --reporter expanded` — все пять
K1-кейсов и прежние G2-кейсы зеленеют. Для полного пути UI → API: прикрепить
JPEG к grok-imagine-video-1-5, в JSONL-логе видео-задачи (файл `file: ...` из
сниппетов) в `input.images` должны быть объекты `[{"type":"base64","data":"data:image/jpeg;base64,..."}]`
— и результат видео должен соответствовать референсу (поведенческая проверка
пользователя: модель продолжает именно этот кадр).

## Прочее

- TEMP-DIAG-UNMODIFIABLE не затронут.
- `flutter analyze`: новый код не вводит неиспользуемых импортов; unused_import
  риска нет.
```
