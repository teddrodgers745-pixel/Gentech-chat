// L20: микрофон убран из композера (решение Tedd 2026-12-23:
// микрофон есть на клавиатурах). Точки входа в UI нет ни в чате,
// ни в медиа-режиме; код голосового ввода не вырезан.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('L20-NO-MIC: кнопки голосового ввода нет в композере', () {
    for (final path in <String>[
      'lib/widgets/inputs/text_chat_input.dart',
      'lib/features/composer/adaptive_chat_input_bar.dart',
    ]) {
      final src = File(path).readAsStringSync();
      expect(src.contains("tooltip: 'Голосовой ввод'"), isFalse,
          reason: path);
      expect(src.contains('Icons.mic,'), isFalse, reason: path);
    }
  });
}
