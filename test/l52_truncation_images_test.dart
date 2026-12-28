// L52: пометка обрезки пользователю и политика картинок markdown.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gentech_chat/services/document_extractor.dart';
import 'package:gentech_chat/widgets/markdown_image_policy.dart';
import 'package:gentech_chat/widgets/message_view.dart';
import 'package:gentech_chat/models/chat_message.dart';

void main() {
  test('большой документ: плитка и пометка обрезки с лимитом', () {
    final doc = ExtractedDocument(
      kind: DocumentKind.pdf,
      sections: [DocumentSection('Страница 1', 'а' * 150000)],
      totalUnits: 1,
      unitName: 'страниц',
    );
    expect(doc.willTruncate, isTrue);
    expect(doc.tileLabel, contains('обрезан'));
    expect(doc.truncationNotice, contains('100 000'));
    expect(doc.truncationNotice, contains('150 000'));
    final formatted = formatDocumentForModel('x.pdf', doc, 100000);
    expect(formatted.omittedChars, 50000);
    expect(formatted.text, contains('обрезано по лимиту'));
  });

  test('малый документ без пометки', () {
    const doc = ExtractedDocument(
      kind: DocumentKind.docx,
      sections: [DocumentSection('', 'коротко')],
      totalUnits: 1,
      unitName: '',
    );
    expect(doc.willTruncate, isFalse);
    expect(doc.truncationNotice, isNull);
    expect(doc.tileLabel, 'прочитано');
  });

  test('локальные картинки только из папок приложения', () {
    expect(
        isRegisteredLocalImagePath(
            '/data/user/0/app/files/GenTech/images/a.png'),
        isTrue);
    expect(isRegisteredLocalImagePath('/sdcard/Download/a.png'), isFalse);
    expect(isRegisteredLocalImagePath('/etc/passwd'), isFalse);
  });

  testWidgets('внешняя картинка не грузится без нажатия', (tester) async {
    final msg = ChatMessage(
      id: 'l52',
      role: 'assistant',
      content: '![кот](https://example.com/cat.png)',
    );
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: MessageView(message: msg)))));
    await tester.pump();
    expect(find.text('example.com'), findsOneWidget);
    expect(find.byKey(const ValueKey('external_image_load')), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('чужой file:// не открывается', (tester) async {
    final msg = ChatMessage(
      id: 'l52f',
      role: 'assistant',
      content: '![x](file:///sdcard/secret.png)',
    );
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(child: MessageView(message: msg)))));
    await tester.pump();
    expect(find.byType(Image), findsNothing);
    expect(find.text('Не удалось загрузить изображение'), findsOneWidget);
  });
}
