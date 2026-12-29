import 'dart:async';
import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/network/api_routes.dart';
import 'package:colmeia/core/network/auth_interceptor.dart';
import 'package:colmeia/core/network/auth_refresh_coordinator.dart';
import 'package:colmeia/core/network/auth_session_accessor.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/auth/data/datasources/auth_local_datasource.dart';
import 'package:colmeia/features/auth/data/datasources/auth_remote_datasource.dart';
import 'package:colmeia/features/auth/data/models/auth_session_model.dart';
import 'package:colmeia/features/auth/data/repositories/auth_repository_impl.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _Local extends Mock implements AuthLocalDataSource {}

class _Remote extends Mock implements AuthRemoteDataSource {}

class _Cache extends Mock implements AppCacheStore {}

class _Adapter extends Mock implements HttpClientAdapter {}

AuthSessionModel _session(String key, {DateTime? expiresAt}) =>
    AuthSessionModel(
      userId: 'same-user',
      email: 'user@example.test',
      accessToken: 'access-$key',
      refreshToken: 'refresh-$key',
      expiresAt: expiresAt ?? DateTime.utc(2099),
    );

ResponseBody _response({int status = 200, String key = 'renewed'}) =>
    ResponseBody.fromString(
      jsonEncode(_session(key).toJson()),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

void main() {
  late _Local local;
  late _Remote remote;
  late _Cache cache;
  late _Adapter refreshAdapter;
  late _Adapter apiAdapter;
  late AuthSessionModel? stored;
  late AuthSessionEvents events;
  late List<AuthSessionEventType> emitted;
  late AuthRepositoryImpl repository;
  late AuthRefreshCoordinator coordinator;
  late Dio api;
  late Completer<void> started;
  late Completer<ResponseBody> response;
  late int refreshCalls;

  setUpAll(() {
    registerFallbackValue(_session('fallback'));
    registerFallbackValue(RequestOptions());
  });

  setUp(() {
    local = _Local();
    remote = _Remote();
    cache = _Cache();
    stored = _session('original');
    when(local.readSession).thenAnswer((_) async => stored);
    when(() => local.saveSession(any())).thenAnswer((call) async {
      stored = call.positionalArguments.single as AuthSessionModel;
    });
    when(local.clearSession).thenAnswer((_) async => stored = null);
    when(cache.clearAll).thenAnswer((_) async {});
    when(() => remote.logout(refreshToken: any(named: 'refreshToken')))
        .thenAnswer((_) async {});
    events = AuthSessionEvents();
    emitted = [];
    final subscription = events.stream.listen(
      (event) => emitted.add(event.type),
    );
    addTearDown(subscription.cancel);
    addTearDown(events.dispose);
    repository = AuthRepositoryImpl(
      localDataSource: local,
      remoteDataSource: remote,
      appCacheStore: cache,
      sessionEvents: events,
    );
    refreshCalls = 0;
    started = Completer<void>();
    response = Completer<ResponseBody>();
    refreshAdapter = _Adapter();
    when(() => refreshAdapter.fetch(any(), any(), any())).thenAnswer((_) {
      refreshCalls++;
      if (!started.isCompleted) started.complete();
      return response.future;
    });
    final accessor = AuthSessionAccessor(local);
    coordinator = AuthRefreshCoordinator(
      refreshDio: Dio()..httpClientAdapter = refreshAdapter,
      sessionAccessor: accessor,
      sessionEvents: events,
    );
    apiAdapter = _Adapter();
    api = Dio()..httpClientAdapter = apiAdapter;
    api.interceptors.add(
      AuthInterceptor(
        dio: api,
        sessionAccessor: accessor,
        refreshCoordinator: coordinator,
        clock: () => DateTime.utc(2026),
      ),
    );
  });

  Future<void> login(AuthSessionModel session) async {
    when(() => remote.login(email: session.email, password: 'test'))
        .thenAnswer((_) async => session);
    final result = await repository.login(
      email: session.email,
      password: 'test',
    );
    expect(result.isSuccess(), isTrue);
  }

  test('a late HTTP refresh cannot restore a logged out session', () async {
    final pending = coordinator.refreshAccessToken();
    await started.future;
    expect((await repository.logout()).isSuccess(), isTrue);
    response.complete(_response());
    expect(await pending, isNull);
    expect(stored, isNull);
    expect((await repository.restoreSession()).isError(), isTrue);
    verifyNever(() => local.saveSession(any()));
    await pumpEventQueue();
    expect(emitted, [AuthSessionEventType.invalidated]);
  });

  test(
    'logout clears an in-progress credential write once it finishes',
    () async {
      final saving = Completer<void>();
      final resume = Completer<void>();
      when(() => local.saveSession(any())).thenAnswer((call) async {
        saving.complete();
        await resume.future;
        stored = call.positionalArguments.single as AuthSessionModel;
      });
      final pending = coordinator.refreshAccessToken();
      response.complete(_response());
      await saving.future;
      final logout = repository.logout();
      await pumpEventQueue();
      resume.complete();
      expect((await logout).isSuccess(), isTrue);
      expect(await pending, isNull);
      expect(stored, isNull);
      await pumpEventQueue();
      expect(emitted, [AuthSessionEventType.invalidated]);
    },
  );

  for (final status in [200, 401]) {
    test(
      'a late $status cannot replace or invalidate a newer login with identical credentials',
      () async {
        final pending = coordinator.refreshAccessToken();
        await started.future;
        final next = _session('original');
        await login(next);
        response.complete(_response(status: status));
        expect(await pending, isNull);
        expect(stored, same(next));
        await pumpEventQueue();
        expect(emitted, isEmpty);
      },
    );
  }

  for (final status in [200, 401]) {
    test(
      'a late $status preserves credentials rotated outside this tab',
      () async {
        final pending = coordinator.refreshAccessToken();
        await started.future;
        final rotated = _session('rotated');
        stored = rotated;
        response.complete(_response(status: status));
        expect(await pending, isNull);
        expect(stored, same(rotated));
        await pumpEventQueue();
        expect(emitted, isEmpty);
      },
    );
  }

  test('a delayed logout error leaves the next login active', () async {
    final loggingOut = Completer<void>();
    final finish = Completer<void>();
    when(() => remote.logout(refreshToken: 'refresh-original')).thenAnswer((_) {
      loggingOut.complete();
      return finish.future;
    });
    final pending = repository.logout();
    await loggingOut.future;
    expect(stored, isNull);
    await login(_session('new'));
    finish.completeError(
      DioException(
        requestOptions: RequestOptions(path: ClientAuthApiRoutes.logout),
        type: DioExceptionType.connectionError,
      ),
    );
    expect((await pending).isSuccess(), isTrue);
    expect(stored?.accessToken, 'access-new');
    response.complete(_response());
    expect(await coordinator.refreshAccessToken(), 'access-renewed');
    await pumpEventQueue();
    expect(emitted, [
      AuthSessionEventType.invalidated,
      AuthSessionEventType.sessionRenewed,
    ]);
  });

  test('cache cleanup failure still revokes the signed-out session', () async {
    when(cache.clearAll).thenThrow(StateError('cache unavailable'));
    final result = await repository.logout();
    expect(result.isError(), isTrue);
    expect(stored, isNull);
    verify(() => remote.logout(refreshToken: 'refresh-original')).called(1);
    expect(await coordinator.refreshAccessToken(), isNull);
  });

  test('a pending sign-in cannot persist credentials after logout', () async {
    final signIn = Completer<AuthSessionModel>();
    final next = _session('new');
    when(() => remote.login(email: next.email, password: 'test'))
        .thenAnswer((_) {
          started.complete();
          return signIn.future;
        });
    final pending = repository.login(email: next.email, password: 'test');
    await started.future;
    await repository.logout();
    signIn.complete(next);
    expect((await pending).isError(), isTrue);
    expect(stored, isNull);
    verifyNever(() => local.saveSession(any()));
  });

  test('a new login can renew without joining the old refresh', () async {
    final old = coordinator.refreshAccessToken();
    await started.future;
    await login(_session('new'));
    final oldResponse = response;
    response = Completer<ResponseBody>();
    final next = coordinator.refreshAccessToken();
    oldResponse.complete(_response());
    expect(await old, isNull);
    final joined = coordinator.refreshAccessToken();
    response.complete(_response(key: 'current'));
    expect(await Future.wait([next, joined]), [
      'access-current',
      'access-current',
    ]);
    expect(refreshCalls, 2);
    expect(stored?.accessToken, 'access-current');
    await pumpEventQueue();
    expect(emitted, [AuthSessionEventType.sessionRenewed]);
  });

  test(
    'invalidation from another tab blocks pending and subsequent refreshes',
    () async {
      final pending = coordinator.refreshAccessToken();
      await started.future;
      events.notifyInvalidated();
      response.complete(_response());
      expect(await pending, isNull);
      expect(await coordinator.refreshAccessToken(), isNull);
      expect(refreshCalls, 1);
      verifyNever(() => local.saveSession(any()));
    },
  );

  test('boot refresh cannot restore credentials after logout', () async {
    stored = _session('expired', expiresAt: DateTime.utc(2000));
    final refresh = Completer<AuthSessionModel>();
    when(() => remote.refreshSession(currentSession: stored!)).thenAnswer((_) {
      started.complete();
      return refresh.future;
    });
    final restore = repository.restoreSession();
    await started.future;
    await repository.logout();
    refresh.complete(_session('restored'));
    expect((await restore).isError(), isTrue);
    expect(stored, isNull);
  });

  test('an obsolete boot refresh failure cannot clear a new login', () async {
    stored = _session('expired', expiresAt: DateTime.utc(2000));
    final refresh = Completer<AuthSessionModel>();
    when(() => remote.refreshSession(currentSession: stored!)).thenAnswer((_) {
      started.complete();
      return refresh.future;
    });
    final restore = repository.restoreSession();
    await started.future;
    final next = _session('new');
    await login(next);
    refresh.completeError(StateError('rejected'));
    expect((await restore).isError(), isTrue);
    expect(stored, same(next));
    await pumpEventQueue();
    expect(emitted, isEmpty);
  });

  test(
    'logout during proactive refresh prevents sending the original bearer',
    () async {
      stored = _session(
        'original',
        expiresAt: DateTime.utc(2026, 1, 1, 0, 0, 10),
      );
      when(() => apiAdapter.fetch(any(), any(), any()))
          .thenAnswer((_) async => _response());
      final pending = api.get<void>(ClientAuthApiRoutes.me);
      await started.future;
      await repository.logout();
      response.complete(_response());
      await expectLater(pending, throwsA(isA<DioException>()));
      verifyNever(() => apiAdapter.fetch(any(), any(), any()));
    },
  );

  test('logout during a 401 refresh prevents a second HTTP request', () async {
    when(() => apiAdapter.fetch(any(), any(), any()))
        .thenAnswer((_) async => _response(status: 401));
    final pending = api.get<void>(ClientAuthApiRoutes.me);
    await started.future;
    await repository.logout();
    response.complete(_response());
    await expectLater(
      pending,
      throwsA(
        isA<DioException>().having(
          (error) => error.response?.statusCode,
          'original status',
          401,
        ),
      ),
    );
    verify(() => apiAdapter.fetch(any(), any(), any())).called(1);
    expect(stored, isNull);
  });

  test(
    'a rejected proactive refresh never sends the still unexpired token',
    () async {
      stored = _session(
        'original',
        expiresAt: DateTime.utc(2026, 1, 1, 0, 0, 10),
      );
      response.complete(_response(status: 403));
      await expectLater(
        api.get<void>(ClientAuthApiRoutes.me),
        throwsA(
          isA<DioException>().having(
            (error) => error.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(stored, isNull);
      verifyNever(() => apiAdapter.fetch(any(), any(), any()));
    },
  );

  test(
    'a late 401 cannot retry the previous request as the new login',
    () async {
      final sent = Completer<void>();
      final unauthorized = Completer<ResponseBody>();
      var calls = 0;
      when(() => apiAdapter.fetch(any(), any(), any())).thenAnswer((_) async {
        if (++calls > 1) return _response();
        sent.complete();
        return unauthorized.future;
      });
      final pending = api.get<void>(ClientAuthApiRoutes.me);
      await sent.future;
      await login(_session('new'));
      response.complete(_response());
      unauthorized.complete(_response(status: 401));
      await expectLater(pending, throwsA(isA<DioException>()));
      expect(calls, 1);
      expect(refreshCalls, 0);
    },
  );
}
