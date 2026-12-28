// Copyright (c) 2026 Minkail. All rights reserved.

// L61-presentation-formats: честный просмотр PPTX внутри
// приложения. Рендера PPTX в приложении нет и не фейкается:
// слайды показываются текстом карточками 16:9 в теме презентации
// (тёплый графит/медь), заметка докладчика — подписью под
// слайдом, а не на нём. Настоящий вид слайдов — в PDF сменой
// формата или во внешнем приложении после сохранения.
//
// L62 (Tedd, живой тест #1082): презентация листается слева
// направо, как слайды, а не вертикальной лентой: свайп влево —
// следующий слайд, вправо — предыдущий, один слайд на экран,
// номер слайда виден всегда.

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
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              key: ValueKey('presentation_slide_$i'),
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
              decoration: BoxDecoration(
                color: const Color(0xFF211D1A),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    slide.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: slide.isTitle ? 22 : 19,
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
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final bullet in slide.bullets)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                slide.isTitle ? bullet : '•  $bullet',
                                style: TextStyle(
                                  fontSize: 14.5,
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
              ),
            ),
          ),
          if (slide.notes.trim().isNotEmpty)
            Expanded(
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
