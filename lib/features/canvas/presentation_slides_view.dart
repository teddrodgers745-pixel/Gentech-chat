// Copyright (c) 2026 Minkail. All rights reserved.

// L61-presentation-formats: честный просмотр PPTX внутри
// приложения. Рендера PPTX в приложении нет и не фейкается:
// слайды показываются текстом в теме презентации (тёплый
// графит/медь), заметка докладчика — подписью под слайдом, а не
// на нём. Настоящий вид слайдов — в PDF сменой формата или во
// внешнем приложении после сохранения.
//
// L62 (Tedd, живой тест #1082): презентация листается слева
// направо, как слайды, а не вертикальной лентой: свайп влево —
// следующий слайд, вправо — предыдущий, один слайд на экран,
// номер слайда виден всегда.
//
// L63 (Tedd, живой тест #1084): слайд целиком на экран. Раньше
// окошко 16:9 на портретном телефоне показывало первый тезис, а
// остальные прятались во внутреннем листании вверх-вниз внутри
// окошка. Теперь карточка слайда занимает всю доступную высоту
// (заметка — под ней), внутреннего скролла у слайда нет, а шрифт
// тезисов уплотняется по измерению текста в пределах читаемости,
// пока все тезисы не влезут целиком.

import 'package:flutter/material.dart';

import '../../theme.dart';
import 'presentation_slides.dart';

class PresentationSlidesView extends StatefulWidget {
  final List<PresentationSlide> slides;
  final Palette palette;

  const PresentationSlidesView({
    super.key,
    required this.slides,
    required this.palette,
  });

  @override
  State<PresentationSlidesView> createState() =>
      _PresentationSlidesViewState();
}

class _PresentationSlidesViewState extends State<PresentationSlidesView> {
  final PageController _controller = PageController();
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slides = widget.slides;
    if (slides.isEmpty) return const SizedBox.shrink();
    final current = _page.clamp(0, slides.length - 1);
    return Column(
      children: [
        Expanded(
          child: PageView.builder(
            key: const ValueKey('presentation_slides_view'),
            controller: _controller,
            scrollDirection: Axis.horizontal,
            itemCount: slides.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (context, i) => _slidePage(slides[i], i),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Text(
            '${current + 1} / ${slides.length}',
            key: const ValueKey('presentation_slide_indicator'),
            style: TextStyle(fontSize: 12.5, color: widget.palette.muted),
          ),
        ),
      ],
    );
  }

  Widget _slidePage(PresentationSlide slide, int i) {
    final slides = widget.slides;
    final hasNotes = slide.notes.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // L63: слайд — вся доступная высота экрана, а не окошко
          // 16:9 с внутренним скроллом: все тезисы видны сразу.
          Expanded(
            child: Container(
              key: ValueKey('presentation_slide_$i'),
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
              decoration: BoxDecoration(
                color: const Color(0xFF211D1A),
                borderRadius: BorderRadius.circular(12),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final fit = _fitSlideText(
                    slide,
                    width: constraints.maxWidth,
                    height: constraints.maxHeight,
                  );
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        slide.title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: fit.titleSize,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                          color: const Color(0xFFF7F2EA),
                        ),
                      ),
                      Container(
                        width: 44,
                        height: 3,
                        margin: const EdgeInsets.symmetric(vertical: 10),
                        color: const Color(0xFFD99A5C),
                      ),
                      Expanded(
                        // Страховка от переполнения, если реальный
                        // шрифт шире измеренного: масштаб вниз,
                        // а не обрезка и не внутренний скролл.
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.topLeft,
                          child: SizedBox(
                            width: constraints.maxWidth,
                            child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final bullet in slide.bullets)
                              Padding(
                                padding:
                                    EdgeInsets.only(bottom: fit.bulletGap),
                                child: Text(
                                  slide.isTitle ? bullet : '•  $bullet',
                                  style: TextStyle(
                                    fontSize: fit.bulletSize,
                                    height: 1.35,
                                    color: slide.isTitle
                                        ? const Color(0xFFD99A5C)
                                        : const Color(0xFFE8DED2),
                                  ),
                                ),
                              ),
                          ],
                            ),
                          ),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          '${i + 1} / ${slides.length}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFFB8AFA3),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          // Заметка докладчика — под слайдом, не на нём; длинная
          // заметка листается сама и слайд не сжимает ниже меры.
          if (hasNotes)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 110),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                child: Text(
                  'Заметка докладчика: ${slide.notes}',
                  key: ValueKey('presentation_slide_note_$i'),
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: widget.palette.muted,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Подбор шрифта слайда: самый крупный размер тезисов, при котором
/// заголовок и ВСЕ тезисы целиком влезают в карточку. Измерение —
/// настоящим TextPainter по ширине карточки, а не оценкой по числу
/// символов: длинные тезисы уплотняются сильнее коротких.
({double titleSize, double bulletSize, double bulletGap}) _fitSlideText(
  PresentationSlide slide, {
  required double width,
  required double height,
}) {
  const numberRowHeight = 16.0;
  const accentHeight = 23.0; // полоса 3 + отступы 10+10
  double textHeight(String text, double size) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: size, height: 1.35),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 100,
    )..layout(maxWidth: width);
    return painter.height;
  }

  // Кандидаты от крупного к мелкому; нижняя граница читаемости.
  for (final bulletSize in const <double>[
    17, 16, 15, 14.5, 14, 13.5, 13, 12.5, 12, 11.5, 11, 10.5,
  ]) {
    final titleSize = (slide.isTitle
            ? (bulletSize + 7).clamp(18.0, 26.0)
            : (bulletSize + 4.5).clamp(16.0, 22.0))
        .toDouble();
    final gap = bulletSize >= 14 ? 8.0 : 5.0;
    var total = accentHeight + numberRowHeight;
    final titlePainter = TextPainter(
      text: TextSpan(
        text: slide.title,
        style: TextStyle(
            fontSize: titleSize, fontWeight: FontWeight.w700, height: 1.2),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 3,
    )..layout(maxWidth: width);
    total += titlePainter.height;
    for (final bullet in slide.bullets) {
      total +=
          textHeight(slide.isTitle ? bullet : '•  $bullet', bulletSize) +
              gap;
    }
    if (total <= height) {
      return (
        titleSize: titleSize,
        bulletSize: bulletSize,
        bulletGap: gap,
      );
    }
  }
  // Совсем много текста: самый мелкий читаемый размер, карточка
  // на весь экран — тезисы не прячутся во внутренний скролл.
  return (
    titleSize: slide.isTitle ? 18 : 16,
    bulletSize: 10.5,
    bulletGap: 4,
  );
}
