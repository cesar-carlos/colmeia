import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/data/facts/hive_agent_query_facts_store.dart';
import 'package:colmeia/features/auth/data/datasources/auth_local_datasource.dart';
import 'package:colmeia/features/auth/data/datasources/auth_remote_datasource.dart';
import 'package:colmeia/features/auth/data/models/auth_session_model.dart';
import 'package:colmeia/features/auth/data/repositories/auth_repository_impl.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../../agent_queries/data/facts/memory_agent_query_facts_store.dart';

class _MockAuthLocalDataSource extends Mock implements AuthLocalDataSource {}

class _MockAuthRemoteDataSource extends Mock implements AuthRemoteDataSource {}

class _MockAppCacheStore extends Mock implements AppCacheStore {}

void main() {
  late _MockAuthLocalDataSource local;
  late _MockAuthRemoteDataSource remote;
  late _MockAppCacheStore cache;
  late AuthSessionEvents sessionEvents;
  late AuthRepositoryImpl repository;

  setUp(() {
    local = _MockAuthLocalDataSource();
    remote = _MockAuthRemoteDataSource();
    cache = _MockAppCacheStore();
    sessionEvents = AuthSessionEvents();
    repository = AuthRepositoryImpl(
      localDataSource: local,
      remoteDataSource: remote,
      appCacheStore: cache,
      sessionEvents: sessionEvents,
    );
  });

  tearDown(() async {
    await sessionEvents.dispose();
  });

  test('should still delete credentials and private data when session decoding fails', () async {
    const corrupt = FormatException('Invalid session');
    when(local.readSession).thenThrow(corrupt);
    when(local.clearSession).thenAnswer((_) async {});
    when(cache.clearAll).thenAnswer((_) async {});
    var drained = false;
    final repo = AuthRepositoryImpl(
      localDataSource: local,
      remoteDataSource: remote,
      appCacheStore: cache,
      sessionEvents: sessionEvents,
      beforeCacheClear: () async => drained = true,
    );

    final result = await repo.logout();

    expect(result.exceptionOrNull()?.cause, same(corrupt));
    expect(drained, isTrue);
    verify(local.clearSession).called(1);
    verify(cache.clearAll).called(1);
    verifyNever(() => remote.logout(refreshToken: any(named: 'refreshToken')));
  });

  test('should purge private data and revoke the captured token when credential deletion fails', () async {
    final failure = StateError('Storage unavailable');
    when(local.readSession).thenAnswer(
      (_) async => AuthSessionModel(
        userId: 'u1',
        email: 'u1@corp.com',
        accessToken: 'at',
        refreshToken: 'rt',
        expiresAt: DateTime.utc(2026),
      ),
    );
    when(local.clearSession).thenThrow(failure);
    when(cache.clearAll).thenAnswer((_) async {});
    when(() => remote.logout(refreshToken: 'rt')).thenAnswer((_) async {});

    final result = await repository.logout();

    expect(result.exceptionOrNull()?.cause, same(failure));
    verify(cache.clearAll).called(1);
    verify(() => remote.logout(refreshToken: 'rt')).called(1);
  });

  test(
    'logout drains queued facts and rejects late writes even without a session',
    () async {
      final memory = MemoryAppCacheStore();
      final facts = HiveAgentQueryFactsStore(memory);
      final guard = facts.writeGuard;
      final repo = AuthRepositoryImpl(
        localDataSource: local,
        remoteDataSource: remote,
        appCacheStore: memory,
        sessionEvents: sessionEvents,
        beforeCacheClear: facts.invalidatePendingWrites,
      );
      when(() => local.readSession()).thenAnswer((_) async => null);
      when(() => local.clearSession()).thenAnswer((_) async {});
      final queued = facts.writePayloads([
        for (var i = 0; i < 20; i++)
          (storageKey: 'key-$i', payload: [i], schemaVersion: 1),
      ]);
      expect((await repo.logout()).isSuccess(), isTrue);
      await queued;
      await facts.writePayloads([
        (storageKey: 'late', payload: [1], schemaVersion: 1),
      ], guard: guard);
      expect(await memory.getString('key-19'), isNull);
      expect(await memory.getString('late'), isNull);
    },
  );

  test(
    'logout should clear app cache after local session is cleared',
    () async {
      final session = AuthSessionModel(
        userId: 'u1',
        email: 'u1@corp.com',
        accessToken: 'at',
        refreshToken: 'rt',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      );
      when(() => local.readSession()).thenAnswer((_) async => session);
      when(
        () => remote.logout(refreshToken: any(named: 'refreshToken')),
      ).thenAnswer((_) async {});
      when(() => local.clearSession()).thenAnswer((_) async {});
      when(() => cache.clearAll()).thenAnswer((_) async {});
      final eventFuture = sessionEvents.stream.first;

      final result = await repository.logout();
      final event = await eventFuture;

      expect(result.isSuccess(), isTrue);
      expect(event.type, AuthSessionEventType.invalidated);
      verify(() => local.readSession()).called(1);
      verify(
        () => remote.logout(refreshToken: session.refreshToken),
      ).called(1);
      verify(() => local.clearSession()).called(1);
      verify(() => cache.clearAll()).called(1);
    },
  );

  test(
    'logout should still clear local state and notify invalidation when '
    'remote logout fails',
    () async {
      final session = AuthSessionModel(
        userId: 'u1',
        email: 'u1@corp.com',
        accessToken: 'at',
        refreshToken: 'rt',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      );
      when(() => local.readSession()).thenAnswer((_) async => session);
      when(
        () => remote.logout(refreshToken: any(named: 'refreshToken')),
      ).thenThrow(
        DioException(
          requestOptions: RequestOptions(path: '/client-auth/logout'),
          type: DioExceptionType.connectionError,
        ),
      );
      when(() => local.clearSession()).thenAnswer((_) async {});
      when(() => cache.clearAll()).thenAnswer((_) async {});
      final eventFuture = sessionEvents.stream.first;

      final result = await repository.logout();
      final event = await eventFuture;

      expect(result.isSuccess(), isTrue);
      expect(event.type, AuthSessionEventType.invalidated);
      verify(() => local.clearSession()).called(1);
      verify(() => cache.clearAll()).called(1);
    },
  );
}
