# gentech_ocr — локальный OCR сканов PDF

PaddleOCR **PP-OCRv5** на устройстве через ONNX Runtime Android
1.22.0 (Maven `com.microsoft.onnxruntime:onnxruntime-android`, пин в
`android/build.gradle`). Сеть не нужна, документ провайдеру не уходит.
ML Kit Text Recognition v2 не используется: кириллицы в нём нет
(только Latin/Chinese/Devanagari/Japanese/Korean).

## Модели: происхождение и хэши

Официальные веса PaddlePaddle с Hugging Face (Apache 2.0), скачаны
2026-12-24. Официальный ONNX PaddlePaddle для этих моделей не
публикует, поэтому конвертация в ONNX сделана нами из официальных
весов: `paddle2onnx` (paddlepaddle 3.0.0), opset 11, onnx checker
включён. Чужие дообучения (Metrika PP-OCRv6 и т.п.) не вшиваются.

Детектор `PP-OCRv5_mobile_det`:

- Источник: https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det/resolve/main/inference.json
  (229 777 байт, sha256 `05feef1acb00aa4cd7362b15f7f501fc4f99d7b1fa73c1c871e0c7b1504b0f5c`)
- Источник: https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det/resolve/main/inference.pdiparams
  (4 692 937 байт, sha256 `afa1820cb16c1fd0dad589d0f8b389139061c1ef6d68019685fd07be997dda5b`)
- В репозитории: `android/src/main/assets/ocr/det.onnx`
  (4 826 518 байт, sha256 `a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d`)

Распознаватель `eslav_PP-OCRv5_mobile_rec` (русский, украинский,
белорусский):

- Источник: https://huggingface.co/PaddlePaddle/eslav_PP-OCRv5_mobile_rec/resolve/main/inference.json
  (217 712 байт, sha256 `3fb6e2e658f5139ff16e35260de8f0577f106a9505c902e1dfc1f4f1d03cc9cb`)
- Источник: https://huggingface.co/PaddlePaddle/eslav_PP-OCRv5_mobile_rec/resolve/main/inference.pdiparams
  (7 811 519 байт, sha256 `f11057b05d8517868bca505271278973d706600d9dcc184cbcf5c4512091c32b`)
- В репозитории: `android/src/main/assets/ocr/rec_eslav.onnx`
  (7 915 258 байт, sha256 `e9cfb337aac248b580bc5387f445c692677e6e4ed040380008e5f8d7892ed97f`)
- Словарь `assets/eslav_dict.txt` — `character_dict` из официального
  `inference.yml` той же модели (517 символов, sha256 файла
  `3e95f1581557162870cacdba5af91a4c6be2890710d395b0c3c7578e7ee5e6eb`);
  индекс CTC 0 — blank, 518 — пробел.

Параметры пайплайна — из официальных `inference.yml`: детектор
resize_long 960, NormalizeImage BGR mean [0.485, 0.456, 0.406] std
[0.229, 0.224, 0.225], DBPostProcess thresh 0.3, box_thresh 0.6,
unclip_ratio 1.5; распознаватель вход высотой 48, нормализация
(x/255 − 0.5)/0.5 BGR, CTCLabelDecode.

Проверка конвертации до встраивания: синтетическая русская страница
(4 строки, DejaVu Serif) через onnxruntime на VM — детектор нашёл
4 полосы строк, распознаватель прочитал текст с уверенностью
0.82–1.00. Настоящий скан проверяется только вживую на телефоне.

## Устройство

Kotlin (`GentechOcrPlugin.kt`): PdfRenderer ~200 dpi (кап длинной
стороны 2400 px, одна страница в памяти), детектор отдаёт карту
вероятностей, распознаватель по кропам строк отдаёт argmax CTC и
вероятности. Dart (`lib/gentech_ocr.dart`): порог и связные
компоненты, unclip, слияние боксов, колонки и порядок чтения,
CTC-декодирование, прогресс и отмена по страницам. Лимит — 30
страниц OCR на документ, хвост помечается обрезкой вызывающим кодом.

Границы: кроп строки axis-aligned с паддингом (без перспективной
коррекции и OpenCV); рукописное, таблицы и печати распознаются
слабо; страница вверх ногами не читается; вертикальные строки
поворачиваются на 90° перед распознаванием.
