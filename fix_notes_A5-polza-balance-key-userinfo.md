НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Причина бага

`PolzaAuthService.refreshAccountStatus` опрашивал 4 выдуманных пути
(`/auth/key`, `/credits`, `/billing/balance`, `/me` относительно
`https://polza.ai/api/v1`), которых нет в документации Polza. Все запросы
возвращали 404, и парсер (`_extractDouble` без ключей `available`/`amount`)
никогда не получал ни баланс, ни лимиты ключа, ни профиль пользователя —
секция аккаунта показывала пустые/кэшированные значения.

## Что изменено (lib/core/auth/polza_auth_service.dart, точечная правка)

1. **Константы** — добавлены три документированных эндпоинта:
   - `polzaBalanceV2Endpoint = 'https://polza.ai/api/v2/balance'` (v2, не v1);
   - `polzaKeyEndpoint = 'https://polza.ai/api/v1/key'`;
   - `polzaUserinfoEndpoint = 'https://polza.ai/api/auth/userinfo'`.
2. **`refreshAccountStatus`** переписан на три независимых запроса (каждый в
   собственном try/catch — неудача одного не роняет остальные):
   - **Баланс v2**: `available` (приоритет — «сколько можно потратить»),
     фоллбэк `amount`; `spentAmount` → `usedCredits` только если ключ не
     сообщил расход. Валюта фиксированная: `'RUB'` (суммы в рублях по докам).
   - **Ключ v1**: `limit` → `creditLimit`; при заданных `limit` + `limit_remaining`
     `usedCredits = limit - limit_remaining`, поэтому `remainingLimit`
     возвращает точный `limit_remaining` (74.5 при limit=100); иначе `usage` →
     `usedCredits`; `creator_user_id` → `userId` (если пуст), `label` (маска
     ключа) → `label` как фоллбэк до userinfo. Ответ без обёртки `data`, но
     разбор обёртки сохранён для устойчивости.
   - **Userinfo**: `id` → `userId` (если пуст), `email` → `email`,
     `name` → `label` (перекрывает маску ключа, scopes `user:name`/`user:email`
     опциональны — пустые значения игнорируются).
3. **Сериализация/нотификация** — как и раньше, `_tokenStore.saveAccount(updated)`
   + `notifyListeners()`; формат `PolzaAccountInfo.toJson/fromJson` не менялся,
   потребители (PolzaAuthSection) читают те же поля и после входа и после
   повторного refresh показывают баланс/лимит/имя.

## Ограничение вне файлов задачи (зафиксировано)

В `lib/services/chat_service.dart` при HTTP 401 безусловно вызывается
`polzaAuth.logout()`, даже если запрос шёл с ручным ключом пресета, а не с
OAuth-токеном. Файл не входит в блок задачи — не тронут; рекомендуется
отдельная задача с проверкой «токен запроса == polzaAuth.accessToken».

## Как проверить живым тестом

- **A5-2-T-BALANCE**: замокать `GET https://polza.ai/api/v2/balance` →
  `{"amount":"1234.56000000","available":"1200.06000000","updatedAt":"..."}`,
  вызвать `refreshAccountStatus()` → `account.balance == 1200.06`,
  `account.currency == 'RUB'`.
- **A5-2-T-KEY**: замокать `GET https://polza.ai/api/v1/key` →
  `{"creator_user_id":"usr_1","limit":100,"limit_remaining":74.5,"usage":250.0,...}`,
  вызвать `refreshAccountStatus()` → `creditLimit == 100.0`,
  `remainingLimit == 74.5`, `userId == 'usr_1'`.
- **A5-2-T-USERINFO**: замокать `GET https://polza.ai/api/auth/userinfo` →
  `{"id":"usr_1","name":"Иван","email":"ivan@example.com"}` →
  `email == 'ivan@example.com'`, `label == 'Иван'`, `userId == 'usr_1'`.
- Ручной живой тест: войти через OAuth → в PolzaAuthSection видны доступный
  баланс (₽), лимит/остаток ключа и имя/email; вывести ключ из лимита
  (полный расход) → `remainingLimit` стремится к 0 и UI показывает 402-состояние.
