# gentech_downloads

Локальный плагин GenTech Chat: сохранение файла в публичную папку
`Download/GenTech` через MediaStore Downloads.

- Android 10+ (API 29): `MediaStore.Downloads` с
  `RELATIVE_PATH = Download/GenTech`, разрешений не нужно, файл
  виден в файловом менеджере. Дубль имени MediaStore переименовывает
  сам, плагин возвращает фактическое имя.
- Android ниже 10 и прочие платформы: `null`, вызывающий код
  сохраняет в папку приложения и честно показывает путь.
  `WRITE_EXTERNAL_STORAGE` ради этого не запрашиваем.

Канал: `app.gentech/downloads`, метод `saveToDownloads`
(`fileName`, `mimeType`, `bytes`) -> `{path: "Download/GenTech/..."}`.
