// L55: Android 15 onTimeout(startId, fgsType) и честное уведомление.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('служба: обе сигнатуры onTimeout, текст без обещания', () {
    final src = File(
            'packages/gentech_downloads/android/src/main/kotlin/app/gentech/gentech_downloads/GenerationForegroundService.kt')
        .readAsStringSync();
    expect(src, contains('override fun onTimeout(startId: Int, fgsType: Int)'));
    expect(src, contains('GenTech продолжает создавать ответ. Прогресс сохраняется.'));
    expect(src, isNot(contains('ответ не прервётся')));
    expect(src, isNot(contains('ответы не прервутся')));
  });

  test('продолжение помечено новым платным запросом', () {
    final src = File('lib/screens/chat_screen.dart').readAsStringSync();
    expect('новым платным запросом'.allMatches(src).length,
        greaterThanOrEqualTo(2));
  });
}
