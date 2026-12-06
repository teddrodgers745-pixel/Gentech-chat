НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## L3-fix-runtests-heal2 — единственная правка по логу CI run 47708064897

**Ошибка (единственный `error` в логе анализа):**
`unchecked_use_of_nullable_value • test/r_media_1_routerai_media_test.dart:901:27`
— «The property 'path' can't be unconditionally accessed because the receiver can be 'null'».

**Причина:** правка heal1 обернула `Directory.systemTemp.createTemp` в `tester.runAsync(...)`.
`tester.runAsync<T>` объявлен как `Future<T?>` — результат компилятор считает nullable,
поэтому `dir.path` в интерполяции `'${dir.path}/vid_l3_local.mp4'` стал ошибкой
null-безопасности. Остальные 18 пунктов лога — `info • prefer_const_constructors`:
они существовали и в предыдущих зелёных прогонах (шаг Analyze Code — success),
нефатальны и правкой не затрагиваются.

**Фикс (минимальный, только строка из лога):**
`final f = File('${dir!.path}/vid_l3_local.mp4');`
В реальном запуске `runAsync` не завершается null (колбэк завершается мгновенно,
таймаут — 10 минут), поэтому `!` безопасен. Тест, проверяемые утверждения,
продакшен-код и остальные файлы не изменялись.
