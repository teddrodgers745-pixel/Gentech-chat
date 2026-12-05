НЕДОСТАЮЩИЕ ФАЙЛЫ: нет

## Ошибка из лога (сборка 47569970964, шаг 9 Analyze Code)

Фатальных диагностик две (infos при `--no-fatal-infos` не мешают, error и warning — мешают):

1. **error** `lib/core/generation/audio_executors.dart:249:16` —
   `A value of type 'List<int>' can't be assigned to a variable of type 'Uint8List'` (invalid_assignment).
   Причина: в `AudioSpeechExecutor.run` было `var data = bytes;`, где `bytes` — `Uint8List` (результат `resp.stream.toBytes()`); выведенный тип `data` — `Uint8List`, а ветка PCM присваивала `data = ArtifactMaterializer.wrapPcmInWav(...)` типа `List<int>`.

2. **warning** `lib/core/generation/artifact_materializer.dart:474:17` —
   `The ability to import 'BytesBuilder' indirectly is deprecated` (deprecated_export_use).
   Причина: `BytesBuilder` в `wrapPcmInWav` резолвился через неявный экспорт dart:io вместо явного `dart:typed_data`.

## Что изменено (минимально, только строки из лога)

- `lib/core/generation/audio_executors.dart`: `var data = bytes;` → `List<int> data = bytes;` (+ комментарий-обоснование). Логика не изменена: и `Uint8List`, и WAV-контейнер — `List<int>`, оба корректно проходят в `materializeAudioBytes`.
- `lib/core/generation/artifact_materializer.dart`: добавлен `import 'dart:typed_data';` — `BytesBuilder` теперь импортируется явно, deprecated-путь через dart:io не используется. Новый импорт используется (не unused).

Тесты (`test/r_audio_1_routerai_audio_test.dart`) не тронуты — приёмка R-AUDIO-1 (T-TTS, T-TTS-PCM, T-CLONE, T-STT, T-TTS-ERROR, T-LOCAL, T-CHAT-INPUT-AUDIO, T-GREEN) сохранена дословно. Infos `prefer_const_constructors` в старых тестах не фатальны и не чинились (правило минимального хила).

## Как проверить живым тестом

`flutter analyze --no-fatal-infos` — 0 фатальных диагностик; затем `flutter test test/r_audio_1_routerai_audio_test.dart` — все 7 тестов R-AUDIO-1 зелёные (T-TTS-PCM особенно: WAV-заголовок RIFF, sampleRate 24000, исходный PCM внутри), затем полный `flutter test` — шаг Run tests зелёный.
