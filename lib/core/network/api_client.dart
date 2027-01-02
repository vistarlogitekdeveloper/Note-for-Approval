import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../telemetry/telemetry.dart';
import 'api_exception.dart';

/// A release build has to be told its server. Without
/// `--dart-define=API_BASE_URL=...` it does not compile; before, it quietly
/// used production. Debug runs and tests keep the default below.
class ReleaseNeedsAddress {
  const ReleaseNeedsAddress()
    : assert(
        !const bool.fromEnvironment('dart.vm.product') ||
            const String.fromEnvironment('API_BASE_URL') != '',
        'No server address. Build with build.sh, or add '
        '--dart-define=API_BASE_URL=https://<host>/api/v1/note-for-approval',
      );
}

const releaseNeedsAddress = ReleaseNeedsAddress();

/// Override for local work:
///   flutter run --dart-define=API_BASE_URL=http://localhost:3000/api/v1/note-for-approval
const _baseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'https://api.vistarlogitek.com/api/v1/note-for-approval',
);

/// The API base URL this build talks to (usage analytics reports to its host).
const apiBaseUrl = _baseUrl;

const _kAccessToken = 'access_token';
const _kRefreshToken = 'refresh_token';

const _storage = FlutterSecureStorage();

final apiClientProvider = Provider<ApiClient>((ref) => ApiClient());

/// One decoded API response. The server wraps every JSON reply as
/// `{success, data, meta?}`; [data] is the unwrapped payload and [meta] carries
/// pagination, or the post-commit email/PDF outcome on approve.
class ApiResult {
  const ApiResult(this.data, this.meta);
  final dynamic data;
  final Map<String, dynamic>? meta;

  Map<String, dynamic> get asMap => (data as Map).cast<String, dynamic>();
  List<Map<String, dynamic>> get asList =>
      (data as List).map((e) => (e as Map).cast<String, dynamic>()).toList();
}

enum _Renewal { done, refused, noAnswer }

class ApiClient {
  /// [adapter] stands in for the network in tests.
  ApiClient({HttpClientAdapter? adapter}) {
    final options = BaseOptions(
      baseUrl: _baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
    );

    _dio = Dio(options);
    // Deliberately interceptor-free: refreshing through _dio would recurse
    // through the 401 handler below.
    _refreshDio = Dio(options);
    if (adapter != null) {
      _dio.httpClientAdapter = adapter;
      _refreshDio.httpClientAdapter = adapter;
    }

    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) async {
        final token = await _storage.read(key: _kAccessToken);
        if (token != null) {
          options.headers['Authorization'] = 'Bearer $token';
        }
        return handler.next(options);
      },
      onError: (error, handler) async {
        final retried = error.requestOptions.extra[_retryFlag] == true;
        if (error.response?.statusCode != 401 ||
            retried ||
            _isAuthRoute(error.requestOptions.path)) {
          return handler.next(error);
        }

        final renewal = await _refreshOnce();
        if (renewal == _Renewal.noAnswer) {
          // Not the 401: that would tell the user the session has expired.
          return handler.next(DioException.connectionError(
            requestOptions: error.requestOptions,
            reason: 'the session could not be renewed',
          ));
        }
        if (renewal == _Renewal.refused) {
          onSessionExpired?.call();
          return handler.next(error);
        }

        // A consumed multipart stream cannot be replayed, so uploads surface
        // the 401 instead of silently sending an empty body. The refresh above
        // still ran, so the caller's retry will succeed.
        if (error.requestOptions.data is FormData) {
          return handler.next(error);
        }

        try {
          return handler.resolve(await _retry(error.requestOptions));
        } on DioException catch (e) {
          return handler.next(e);
        }
      },
    ));
    // Usage analytics: named actions and failed calls. Changes nothing about
    // the request or its handling (core/telemetry/telemetry.dart).
    _dio.interceptors.add(TelemetryInterceptor());
  }

  late final Dio _dio;
  late final Dio _refreshDio;

  static const _retryFlag = '__nfa_retried';

  /// Fired when the server refuses a refresh: the session cannot be recovered.
  void Function()? onSessionExpired;

  Dio get dio => _dio;

  bool _isAuthRoute(String path) =>
      path.contains('/auth/login') || path.contains('/auth/refresh');

  Future<Response<dynamic>> _retry(RequestOptions options) async {
    final token = await _storage.read(key: _kAccessToken);
    options.headers['Authorization'] = 'Bearer $token';
    options.extra[_retryFlag] = true;
    return _dio.fetch(options);
  }

  // ── Token refresh ─────────────────────────────────────────────────────────
  //
  // The server revokes the presented refresh token and issues a new one on
  // every call. Two concurrent refreshes would each rotate, and whichever
  // landed second would revoke the winner's token — logging the user out. So
  // refreshes are single-flighted: parallel 401s await one in-flight attempt.

  Completer<_Renewal>? _refreshInFlight;

  Future<_Renewal> _refreshOnce() {
    final existing = _refreshInFlight;
    if (existing != null) return existing.future;

    final completer = Completer<_Renewal>();
    _refreshInFlight = completer;

    _performRefresh().then((renewal) {
      _refreshInFlight = null;
      completer.complete(renewal);
    }).catchError((_) {
      _refreshInFlight = null;
      completer.complete(_Renewal.noAnswer);
    });

    return completer.future;
  }

  /// Only a refusal ends the session. No answer, or one that is not the API's
  /// (weak Wi-Fi, a deploy, a proxy), says nothing about it: the tokens stay
  /// and the next request tries again.
  Future<_Renewal> _performRefresh() async {
    final refreshToken = await _storage.read(key: _kRefreshToken);
    if (refreshToken == null) return _Renewal.refused;

    // Signed out, or someone else signed in, while this was asked: the answer
    // is about a session that is no longer the one on the device.
    Future<bool> outdated() async => await readRefreshToken() != refreshToken;

    try {
      final res = await _refreshDio.post(
        '/auth/refresh',
        data: {'refreshToken': refreshToken},
      );
      final data = (res.data['data'] as Map).cast<String, dynamic>();
      final access = data['accessToken'] as String;
      final refresh = data['refreshToken'] as String;
      if (await outdated()) return _Renewal.noAnswer;
      // Both tokens must be stored: the old refresh token is already revoked.
      await saveTokens(access, refresh);
      return _Renewal.done;
    } on DioException catch (e) {
      if (!ApiException.fromDio(e).endsSession || await outdated()) {
        return _Renewal.noAnswer;
      }
      await clearTokens();
      return _Renewal.refused;
    } catch (_) {
      return _Renewal.noAnswer;
    }
  }

  // ── Token storage ─────────────────────────────────────────────────────────

  Future<void> saveTokens(String access, String refresh) async {
    await _storage.write(key: _kAccessToken, value: access);
    await _storage.write(key: _kRefreshToken, value: refresh);
  }

  Future<void> clearTokens() async {
    await _storage.delete(key: _kAccessToken);
    await _storage.delete(key: _kRefreshToken);
  }

  Future<String?> readAccessToken() => _storage.read(key: _kAccessToken);
  Future<String?> readRefreshToken() => _storage.read(key: _kRefreshToken);
  Future<bool> get hasSession async => await readAccessToken() != null;

  // ── Verbs ─────────────────────────────────────────────────────────────────

  Future<ApiResult> get(String path, {Map<String, dynamic>? params}) =>
      _send(() => _dio.get(path, queryParameters: _clean(params)));

  Future<ApiResult> post(String path, {dynamic data}) =>
      _send(() => _dio.post(path, data: data));

  Future<ApiResult> patch(String path, {dynamic data}) =>
      _send(() => _dio.patch(path, data: data));

  Future<ApiResult> put(String path, {dynamic data}) =>
      _send(() => _dio.put(path, data: data));

  Future<ApiResult> delete(String path) => _send(() => _dio.delete(path));

  /// Uploads get their own, long timeouts. On the web the whole request is
  /// bounded by connect + receive (45 s by default), which a 20 MB file on a
  /// slow uplink cannot meet.
  Future<ApiResult> upload(String path, FormData data) => _send(() => _dio.post(
        path,
        data: data,
        options: Options(
          sendTimeout: const Duration(minutes: 10),
          receiveTimeout: const Duration(minutes: 10),
        ),
      ));

  /// For the PDF and attachment downloads, which stream raw bytes rather than
  /// the JSON envelope. Both require the Bearer token, so a bare browser link
  /// to these paths will not work.
  Future<Uint8List> getBytes(String path) async {
    try {
      final res = await _dio.get<List<int>>(
        path,
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(res.data ?? const []);
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Future<ApiResult> _send(Future<Response> Function() request) async {
    try {
      return _unwrap(await request());
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  ApiResult _unwrap(Response res) {
    final body = res.data;
    if (body is Map && body.containsKey('success')) {
      if (body['success'] == false) {
        throw ApiException.fromDio(DioException(
          requestOptions: res.requestOptions,
          response: res,
        ));
      }
      return ApiResult(
          body['data'], (body['meta'] as Map?)?.cast<String, dynamic>());
    }
    // Nothing else on this API is un-enveloped; pass it through rather than
    // guess.
    return ApiResult(body, null);
  }

  /// Joi runs with `stripUnknown`, but nulls would still fail type checks —
  /// drop them client-side so optional filters can be passed inline.
  Map<String, dynamic>? _clean(Map<String, dynamic>? params) {
    if (params == null) return null;
    final cleaned = <String, dynamic>{};
    params.forEach((k, v) {
      if (v != null) cleaned[k] = v;
    });
    return cleaned.isEmpty ? null : cleaned;
  }
}
