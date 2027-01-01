import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note_approval/core/network/api_client.dart';
import 'package:note_approval/core/network/api_exception.dart';
import 'package:note_approval/core/theme/theme_provider.dart';
import 'package:note_approval/features/auth/providers/auth_provider.dart';
import 'package:note_approval/features/auth/screens/login_screen.dart';
import 'package:note_approval/features/shell/app_shell.dart';
import 'package:note_approval/main.dart';
import 'package:note_approval/shared/widgets/vistar_brand.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Answers as the module's own server does: 401 for an access token it does not
/// know, and refresh tokens that work once.
///
/// While [down] is set, the paths in [downFor] get that instead: an int is that
/// HTTP status, 'drop' a dropped connection, 'page' the sign-in page of a Wi-Fi
/// network, 'block' the 403 page of a company proxy, 'wait' no answer at all.
class _Server implements HttpClientAdapter {
  _Server({this.down, this.downFor = ''});
  Object? down;
  String downFor;

  String access = 'a1';
  String refresh = 'r1';

  /// The answer to GET /auth/me for a good token, when it is not the user.
  int? meStatus;

  /// Every call, as `path token`.
  final calls = <String>[];
  int count(String path) => calls.where((c) => c.startsWith('$path ')).length;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? body,
      Future<void>? cancel) async {
    calls.add('${options.path} ${options.headers['Authorization']}');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (down != null && options.path.contains(downFor)) {
      switch (down) {
        case 'drop':
          throw DioException.connectionError(
              requestOptions: options, reason: 'XMLHttpRequest onError');
        case 'wait':
          return Completer<ResponseBody>().future;
        case 'page':
          return _html(200);
        case 'block':
          return _html(403);
        default:
          return _json(down as int, {'success': false, 'error': 'no'});
      }
    }
    if (options.path == '/auth/refresh') {
      if ((options.data as Map)['refreshToken'] != refresh) {
        return _json(401, {
          'success': false,
          'error': 'Refresh token is invalid or expired. Please login again.',
          'code': 'INVALID_REFRESH_TOKEN',
        });
      }
      final next = int.parse(refresh.substring(1)) + 1;
      access = 'a$next';
      refresh = 'r$next';
      return _json(200, {
        'success': true,
        'data': {'accessToken': access, 'refreshToken': refresh},
      });
    }
    if (options.headers['Authorization'] != 'Bearer $access') {
      return _json(401, {
        'success': false,
        'error': 'Token expired. Please login again.',
        'code': 'TOKEN_EXPIRED',
      });
    }
    if (options.path == '/auth/me' && meStatus != null) {
      return _json(meStatus!, {
        'success': false,
        'error': 'Switched off for your organisation.',
        'code': 'ORG_INACTIVE',
      });
    }
    return _json(200, {
      'success': true,
      'data': options.path == '/auth/me'
          ? {
              'id': 'u1',
              'name': 'Asha Rao',
              'email': 'asha@example.test',
              'role': 'user',
              'is_active': true,
            }
          : <String, dynamic>{},
    });
  }

  ResponseBody _json(int status, Object body) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      });

  ResponseBody _html(int status) =>
      ResponseBody.fromString('<html>Plant Wi-Fi</html>', status, headers: {
        Headers.contentTypeHeader: ['text/html'],
      });

  @override
  void close({bool force = false}) {}
}

Future<Map<String, String>> _saved() => const FlutterSecureStorage().readAll();

/// The app with a session saved on the device, or none.
Future<ProviderContainer> _open(WidgetTester t, _Server server,
    {String? access = 'a1', String? refresh = 'r1'}) async {
  t.view.physicalSize = const Size(1400, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  FlutterSecureStorage.setMockInitialValues({
    if (access != null) 'access_token': access,
    if (refresh != null) 'refresh_token': refresh,
  });
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(overrides: [
    sharedPreferencesProvider
        .overrideWithValue(await SharedPreferences.getInstance()),
    apiClientProvider.overrideWithValue(ApiClient(adapter: server)),
  ]);
  addTearDown(container.dispose);
  await t.pumpWidget(UncontrolledProviderScope(
      container: container, child: const VistarApp()));
  return container;
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.pump(const Duration(milliseconds: 10));
  }
}

final _message = find.text('Cannot reach the server');

void main() {
  group('at start', () {
    for (final down in ['drop', 500, 503, 429, 'page', 'block']) {
      testWidgets('no answer ($down): still signed in, and it says so',
          (t) async {
        await _open(t, _Server(down: down));
        await _settle(t);
        expect(_message, findsOneWidget);
        expect(find.byType(LoginScreen), findsNothing);
        expect(await _saved(), {'access_token': 'a1', 'refresh_token': 'r1'});
      });

      testWidgets('no answer to the renewal ($down): the same', (t) async {
        await _open(t, _Server(down: down, downFor: '/auth/refresh'),
            access: 'expired');
        await _settle(t);
        expect(_message, findsOneWidget);
        expect(find.byType(LoginScreen), findsNothing);
        expect(
            await _saved(), {'access_token': 'expired', 'refresh_token': 'r1'});
      });
    }

    testWidgets('a dead refresh token (401) signs out', (t) async {
      await _open(t, _Server(), access: 'expired', refresh: 'used');
      await _settle(t);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(await _saved(), isEmpty);
    });

    testWidgets('a refusal of the user (403) signs out', (t) async {
      await _open(t, _Server()..meStatus = 403);
      await _settle(t);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(await _saved(), isEmpty);
    });

    testWidgets('it opens by itself once the server answers', (t) async {
      final server = _Server(down: 'drop');
      final c = await _open(t, server, access: 'expired');
      await _settle(t);
      expect(_message, findsOneWidget);

      server.down = null;
      await t.pump(const Duration(seconds: 10));
      await _settle(t);
      expect(c.read(authProvider).user?.name, 'Asha Rao');
      expect(find.byType(AppShell), findsOneWidget);
      expect(await _saved(), {'access_token': 'a2', 'refresh_token': 'r2'});

      final asked = server.count('/auth/me');
      await t.pump(const Duration(minutes: 1));
      expect(server.count('/auth/me'), asked, reason: 'and stops asking');
      // The bell counts the waiting approvals once a minute: let it finish.
      await _settle(t);
    });

    testWidgets('it keeps asking for as long as it takes', (t) async {
      final server = _Server(down: 503);
      await _open(t, server);
      await _settle(t);
      for (var i = 2; i < 5; i++) {
        await t.pump(const Duration(seconds: 10));
        await _settle(t);
        expect(server.count('/auth/me'), i);
        expect(_message, findsOneWidget);
      }
    });

    testWidgets('Try again asks at once', (t) async {
      final server = _Server(down: 'drop');
      await _open(t, server);
      await _settle(t);
      server.down = null;
      await t.tap(find.text('Try again'));
      await _settle(t);
      expect(find.byType(AppShell), findsOneWidget);
    });

    testWidgets('someone else can sign in instead', (t) async {
      final server = _Server(down: 'drop');
      await _open(t, server);
      await _settle(t);
      await t.tap(find.text('Sign in as someone else'));
      await _settle(t);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(await _saved(), isEmpty);

      server.down = null;
      final asked = server.calls.length;
      await t.pump(const Duration(minutes: 1));
      expect(server.calls.length, asked);
      expect(find.byType(LoginScreen), findsOneWidget);
    });

    testWidgets('while it asks, a loader and not the sign-in page', (t) async {
      await _open(t, _Server(down: 'wait'));
      await _settle(t);
      expect(find.byType(SplashOrbitLoader), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      expect(_message, findsNothing);
    });

    testWidgets('without a saved session: the sign-in page, also offline',
        (t) async {
      final server = _Server(down: 'drop');
      await _open(t, server, access: null, refresh: null);
      await _settle(t);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(server.calls, isEmpty);
    });
  });

  group('in use', () {
    late _Server server;
    late ApiClient api;
    late int expired;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues(
          {'access_token': 'expired', 'refresh_token': 'r1'});
      server = _Server();
      expired = 0;
      api = ApiClient(adapter: server)..onSessionExpired = () => expired++;
    });

    Future<Object?> failure(Future<Object?> call) async {
      try {
        await call;
        return null;
      } catch (e) {
        return e;
      }
    }

    test('requests at the same time share one renewal', () async {
      await Future.wait([api.get('/notes'), api.get('/a'), api.get('/b')]);
      expect(server.count('/auth/refresh'), 1);
      expect(await _saved(), {'access_token': 'a2', 'refresh_token': 'r2'});
    });

    for (final down in ['drop', 500, 429, 'page', 'block']) {
      test('a renewal without an answer ($down) keeps the session', () async {
        server
          ..down = down
          ..downFor = '/auth/refresh';
        final failures = await Future.wait([
          failure(api.get('/notes')),
          failure(api.get('/a')),
          failure(api.getBytes('/notes/1/pdf')),
        ]);
        for (final f in failures) {
          expect(f, isA<ApiException>());
          expect((f as ApiException).isNetwork, isTrue);
          expect(f.message,
              'Cannot reach the server. Check your connection and try again.');
        }
        expect(server.count('/auth/refresh'), 1);
        expect(expired, 0);
        expect(
            await _saved(), {'access_token': 'expired', 'refresh_token': 'r1'});

        server.down = null;
        await api.get('/notes');
        expect(server.count('/auth/refresh'), 2);
        expect(await _saved(), {'access_token': 'a2', 'refresh_token': 'r2'});
        expect(server.calls.where((c) => !c.startsWith('/auth/refresh')),
            everyElement(contains(' Bearer ')));
      });
    }

    test('a refused renewal ends the session', () async {
      server.refresh = 'r9';
      final f = await failure(api.get('/notes'));
      expect((f as ApiException).statusCode, 401);
      expect(expired, 1);
      expect(await _saved(), isEmpty);
    });

    test('a renewal answered after the sign-out does not bring it back',
        () async {
      final call = failure(api.get('/notes'));
      while (server.count('/auth/refresh') == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await api.clearTokens();
      expect(await call, isNotNull);
      expect(await _saved(), isEmpty);
    });

    test('a refusal of the old session leaves the next one alone', () async {
      server.refresh = 'r9';
      final call = failure(api.get('/notes'));
      while (server.count('/auth/refresh') == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      await api.saveTokens('new', 'new');
      expect(await call, isNotNull);
      expect(expired, 0);
      expect(await _saved(), {'access_token': 'new', 'refresh_token': 'new'});
    });
  });
}
