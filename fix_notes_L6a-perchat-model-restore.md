НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

Причина бага
Класс Chat (lib/models/chat.dart) не хранил модель: у него были только id/title/createdAt/updatedAt/messages/totalCost. При открытии чата из истории (HistoryDrawer.onTap → store.open) активная модель приложения никак не менялась — шапка быстрого доступа (effectiveConfig().model) продолжала показывать модель предыдущего чата.

Что изменено (по слоям)
1. Storage (lib/models/chat.dart): добавлено поле `String modelId` (по умолчанию '') в конструктор, toJson и fromJson. Миграция: чаты, сохранённые до появления поля, читаются без падения и получают '' — активная модель при их открытии сохраняется (затем при активации на чат фиксируется текущая модель — «чаты без поля по умолчанию берут текущую глобальную модель»).
2. State/Service (lib/screens/chat_screen.dart):
   - публичная функция `applyChatModel(chat, activeModel)`: восстанавливает активную модель через тот же путь, что и выбор в «Быстром доступе» — `ActiveModelController.setModel` (PresetStore — источник истины, запись через updateActivePresetModel). Возвращает false для чата без модели или когда модель уже активна (никаких лишних перезаписей).
   - `_chatForGeneration()`: заменяет `store.current ?? store.createChat()` во ВСЕХ маршрутах отправки (текст, картинка, видео, озвучка, STT, карточка ошибки) и записывает на чат активную модель — «модель-как-использованный чат».
   - `_onChatActivated(chat)`: чат с моделью → восстановление; чат без модели ('' — новый или старый) → фиксация текущей модели на чате (миграция).
   - кнопка «Новый чат» в AppBar тоже фиксирует модель на новом чате.
3. UI (lib/screens/history_drawer.dart): новый опциональный колбэк `onChatOpening(Chat)` — вызывается до `store.open(c)` при открытии чата из истории и после `store.startNew()` для нового чата; ChatScreen передаёт в него `_onChatActivated`. Шапка быстрого доступа, тип модели и чипы/параметры панели ввода обновляются автоматически: PresetStore уведомляет слушателей → `_onConfigChanged` (сброс медиа-параметров, _resolveType) → `_syncActiveModel` → ListenableBuilder шапки и AdaptiveChatInputBar (key = normalizedId+effType) перестраиваются — восстановленная модель видна сразу, без лишнего тапа.

Живой тест
test/l6a_perchat_model_restore_test.dart: L6a-T-SERIAL (round-trip modelId), L6a-T-OLD-CHAT (JSON без поля modelId читается без падения, modelId=''), L6a-T-RESTORE (chat B/Flux Klein → applyChatModel → preset+effectiveConfig == flux-klein), L6a-T-SWITCH-BACK (обратно chat A/DeepSeek), L6a-T-OLD-CHAT-ACTIVATE (старый чат не меняет текущую модель), L6a-T-NO-OP (повторный вызов для активной модели — no-op).

Живая проверка руками
1. В чате A выберите DeepSeek, отправьте сообщение. 2. В чате B выберите Flux Klein, сгенерируйте картинку. 3. Откройте историю → чат A: вверху DeepSeek; откройте чат B: вверху сразу Flux Klein (и чипы пропорций из каталога), без лишнего тапа. 4. Чат, созданный до обновления, открывается без падения и сохраняет текущую модель.
