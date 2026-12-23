// L19: классификация сетевой ошибки с причиной и HTTP-ошибки
// провайдера не маскируются под «проблему с сетью».
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:gentech_chat/core/errors/friendly_error.dart';
import 'package:gentech_chat/core/models/gen_error.dart';
import 'package:gentech_chat/core/models/gen_error_mapper.dart';
import 'package:gentech_chat/services/chat_service.dart';

void main() {
  test('L19-T-NETWORK-DETAILS: причина соединения сохраняется', () {
    final e = GenErrorMapper.fromException(
      const SocketException('Connection reset by peer'),
    );
    expect(e, isA<NetworkError>());
    expect((e as NetworkError).details, contains('Connection reset'));
  });

  test('L19-T-HTTP-NOT-NETWORK: 400 провайдера не сеть', () {
    final e = GenErrorMapper.fromException(
      ChatServiceException(
        'Запрос отклонён провайдером (400). max_uses invalid',
        statusCode: 400,
      ),
    );
    expect(e, isA<BadRequestError>());
    expect(e, isNot(isA<NetworkError>()));
  });

  test('L19-T-HTTP-503: сервер провайдера не сеть', () {
    final f = FriendlyError.fromStatus(503, '{"error":{"message":"down"}}');
    expect(f.kind, FriendlyErrorKind.server);
  });
}
