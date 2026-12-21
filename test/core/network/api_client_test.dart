import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oddo/core/error/app_exception.dart';
import 'package:oddo/core/network/api_client.dart';

/// 실제 네트워크 대신 마지막 요청을 기록하고 200을 돌려주는 어댑터.
class _RecordingAdapter implements HttpClientAdapter {
  RequestOptions? last;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    last = options;
    return ResponseBody.fromString(
      '{"ok":true}',
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late _RecordingAdapter adapter;

  DioApiClient clientWith(AuthTokenProvider? tokenProvider) {
    adapter = _RecordingAdapter();
    final dio = Dio(BaseOptions(baseUrl: 'https://api.test'))
      ..httpClientAdapter = adapter;
    return DioApiClient(
      baseUrl: 'https://api.test',
      tokenProvider: tokenProvider,
      dio: dio,
    );
  }

  test('토큰이 있으면 Authorization: Bearer로 붙인다', () async {
    final client = clientWith(() async => 'id-token-123');

    await client.post('/diary/interview/turn', body: {'text': 'hi'});

    expect(adapter.last?.headers['Authorization'], 'Bearer id-token-123');
  });

  test('multipart 업로드에도 토큰을 붙인다', () async {
    final client = clientWith(() async => 'id-token-123');

    await client.postMultipart('/baseline', fields: {'user_id': 'u1'});

    expect(adapter.last?.headers['Authorization'], 'Bearer id-token-123');
  });

  test('로그아웃 상태(null)면 헤더를 붙이지 않는다', () async {
    final client = clientWith(() async => null);

    await client.get('/health');

    expect(adapter.last?.headers.containsKey('Authorization'), isFalse);
  });

  test('tokenProvider가 없으면(더미 모드) 헤더를 붙이지 않는다', () async {
    final client = clientWith(null);

    await client.get('/health');

    expect(adapter.last?.headers.containsKey('Authorization'), isFalse);
  });

  test('토큰을 못 받으면 요청을 보내지 않고 NetworkException', () async {
    final client = clientWith(() async => throw Exception('offline'));

    await expectLater(
      client.post('/counsel/turn', body: const {}),
      throwsA(isA<NetworkException>()),
    );
    expect(adapter.last, isNull);
  });
}
