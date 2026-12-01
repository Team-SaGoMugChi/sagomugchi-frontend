import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/app_config_provider.dart';
import '../error/app_exception.dart';

/// HTTP client used by remote data sources (the FastAPI AI server).
///
/// Implementations throw [AppException] subtypes only — repositories catch
/// those and map them to [Failure]s, so the UI never sees raw dio errors.
abstract interface class ApiClient {
  Future<Map<String, dynamic>> get(String path, {Map<String, dynamic>? query});

  Future<Map<String, dynamic>> post(String path, {Object? body});

  /// multipart/form-data POST — 음성/얼굴 파일 업로드용(baseline, 일기 Step1 등).
  /// [filePaths]의 값은 로컬 파일 경로이고, 필드명은 FastAPI 쪽 `File(...)` 파라미터
  /// 이름과 맞춰야 한다.
  Future<Map<String, dynamic>> postMultipart(
    String path, {
    Map<String, String> fields,
    Map<String, String> filePaths,
    Map<String, List<String>> fileListPaths,
    Duration? receiveTimeout,
  });
}

/// Returns the bearer token to attach to requests, or null for none.
/// 실서비스에서는 [firebaseIdToken] — AI 서버(app/core/auth.py)가 이 토큰을 확인한다.
typedef AuthTokenProvider = Future<String?> Function();

/// 로그인한 사용자의 Firebase ID 토큰. 로그아웃 상태면 null.
/// 토큰은 1시간이면 만료되는데, `getIdToken()`이 만료됐으면 알아서 새로 받아 온다.
Future<String?> firebaseIdToken() async =>
    FirebaseAuth.instance.currentUser?.getIdToken();

/// dio-backed [ApiClient]. Base URL comes from [AppConfig.apiBaseUrl];
/// an optional [AuthTokenProvider] attaches `Authorization: Bearer <token>`.
class DioApiClient implements ApiClient {
  DioApiClient({
    required String baseUrl,
    AuthTokenProvider? tokenProvider,
    Dio? dio,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               baseUrl: baseUrl,
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: const Duration(seconds: 60),
               contentType: Headers.jsonContentType,
             ),
           ) {
    if (tokenProvider != null) {
      _dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            final String? token;
            try {
              token = await tokenProvider();
            } catch (e) {
              // 토큰 갱신은 네트워크가 필요하다 — 실패하면 네트워크 오류로 돌려
              // 화면이 raw FirebaseAuthException 대신 [NetworkException]을 받게 한다.
              handler.reject(
                DioException(
                  requestOptions: options,
                  error: e,
                  type: DioExceptionType.connectionError,
                  message: 'Could not get auth token',
                ),
              );
              return;
            }
            if (token != null) {
              options.headers['Authorization'] = 'Bearer $token';
            }
            handler.next(options);
          },
        ),
      );
    }
  }

  final Dio _dio;

  @override
  Future<Map<String, dynamic>> get(
    String path, {
    Map<String, dynamic>? query,
  }) => _request(
    () => _dio.get<Map<String, dynamic>>(path, queryParameters: query),
  );

  @override
  Future<Map<String, dynamic>> post(String path, {Object? body}) =>
      _request(() => _dio.post<Map<String, dynamic>>(path, data: body));

  @override
  Future<Map<String, dynamic>> postMultipart(
    String path, {
    Map<String, String> fields = const {},
    Map<String, String> filePaths = const {},
    Map<String, List<String>> fileListPaths = const {},
    Duration? receiveTimeout,
  }) => _request(() async {
    final formData = FormData.fromMap({
      ...fields,
      for (final entry in filePaths.entries)
        entry.key: await MultipartFile.fromFile(entry.value),
    });
    for (final entry in fileListPaths.entries) {
      for (final filePath in entry.value) {
        formData.files.add(
          MapEntry(entry.key, await MultipartFile.fromFile(filePath)),
        );
      }
    }
    return _dio.post<Map<String, dynamic>>(
      path,
      data: formData,
      options: Options(receiveTimeout: receiveTimeout),
    );
  });

  /// Runs [send] and normalizes every failure mode into an [AppException].
  Future<Map<String, dynamic>> _request(
    Future<Response<Map<String, dynamic>>> Function() send,
  ) async {
    try {
      final response = await send();
      return response.data ?? const {};
    } on DioException catch (e) {
      throw switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.connectionError => NetworkException(
          'Network error: ${e.message}',
          e,
        ),
        DioExceptionType.badResponse => ServerException(
          'Server responded ${e.response?.statusCode}',
          e,
        ),
        _ => ServerException('Request failed: ${e.message}', e),
      };
    }
  }
}

/// App-wide [ApiClient], pointed at [AppConfig.apiBaseUrl].
///
/// Remote data sources read this instead of constructing their own client, so
/// auth headers/logging stay in one place.
///
/// 요청마다 Firebase ID 토큰을 `Authorization: Bearer`로 붙인다. 서버가 토큰 없는
/// 요청을 401로 막기 때문이다(영상 파일·썸네일·자막 GET은 플레이어가 직접 불러서 서버가
/// 토큰 없이 열어 둠). 더미 모드(테스트)는 Firebase를 초기화하지 않으므로 붙이지 않는다.
final apiClientProvider = Provider<ApiClient>((ref) {
  final config = ref.watch(appConfigProvider);
  return DioApiClient(
    baseUrl: config.apiBaseUrl,
    tokenProvider: config.useDummyData ? null : firebaseIdToken,
  );
});
