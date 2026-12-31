import 'dart:async';

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/datasources/agent_queries_remote_datasource.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_repository_chain_factory.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/deadline_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/metrics_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/scheduled_query_snapshots.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_deadline.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_eligibility_evaluation.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_sql_execution_eligibility_port.dart';
import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

final class _FakeAgentQueriesRemoteDataSource
    implements AgentQueriesRemoteDataSource {
  int calls = 0;
  Completer<void>? pending;
  bool unavailable = false;

  Future<void> _dispatch() async {
    calls++;
    await pending?.future;
    if (!unavailable) return;
    final options = RequestOptions(path: '/sql');
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.badResponse,
      response: Response<void>(
        requestOptions: options,
        statusCode: 503,
        headers: Headers.fromMap({
          'retry-after': ['1'],
        }),
      ),
    );
  }

  @override
  Future<Map<String, dynamic>> postSqlExecute(
    AgentSqlExecuteRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    await _dispatch();
    return const {
      'response': {
        'success': true,
        'item': {
          'success': true,
          'result': {
            'rows': [
              {'value': 1},
            ],
          },
        },
      },
    };
  }

  @override
  Future<Map<String, dynamic>> postSqlExecuteBatch(
    AgentSqlExecuteBatchRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    await _dispatch();
    return const <String, dynamic>{};
  }
}

final class _AllowingEligibility implements AgentSqlExecutionEligibilityPort {
  int calls = 0;
  Completer<void>? pending;

  @override
  Future<AgentSqlExecutionEligibilityEvaluation> evaluate({
    required String userId,
    required String agentId,
    bool? isHubConnected,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
  }) async {
    calls++;
    await pending?.future;
    return const AgentSqlExecutionEligibilityEvaluation.allowed();
  }
}

void main() {
  const request = AgentSqlExecuteRequest(
    agentId: 'a',
    requestingUserId: 'u',
    sql: 'SELECT 1',
    totalTimeoutMs: 1000,
  );
  const batch = AgentSqlExecuteBatchRequest(
    agentId: 'a',
    requestingUserId: 'u',
    totalTimeoutMs: 1000,
    commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
  );

  for (final isBatch in [false, true]) {
    test('counts one shared failure once (batch: $isBatch)', () async {
      final remote = _FakeAgentQueriesRemoteDataSource()..unavailable = true;
      final chain = AgentQueriesRepositoryChainFactory.build(
        remoteDataSource: remote,
        eligibility: _AllowingEligibility(),
        maxCacheSize: 5,
      );
      Future<AppResult<Object>> load() => isBatch
          ? chain.repository.executeSqlBatch(batch)
          : chain.repository.executeSql(request);
      final failures = await Future.wait(List.generate(5, (_) => load()));
      expect(remote.calls, 1);
      expect(chain.coalescingRepository.coalescedCount, 4);
      for (final result in failures) {
        expect(result.exceptionOrNull()?.context['httpStatusCode'], 503);
      }
      for (var i = 0; i < 4; i++) {
        expect(
          (await load()).exceptionOrNull()?.context['httpStatusCode'],
          503,
        );
      }
      expect(
        (await load()).exceptionOrNull()?.context['circuitBreakerState'],
        'open',
      );
      expect(remote.calls, 5);
    });

    test(
      'deadline includes eligibility and prevents late dispatch (batch: $isBatch)',
      () {
        fakeAsync((time) {
          final eligibility = _AllowingEligibility()
            ..pending = Completer<void>();
          final remote = _FakeAgentQueriesRemoteDataSource();
          final repository = AgentQueriesRepositoryChainFactory.build(
            remoteDataSource: remote,
            eligibility: eligibility,
            maxCacheSize: 5,
          ).repository;
          final timersBeforeLoad = time.nonPeriodicTimerCount;
          final parent = AgentQueriesCancelScope();
          final load = isBatch
              ? repository.executeSqlBatch(batch, cancelScope: parent)
              : repository.executeSql(request, cancelScope: parent);
          AppResult<Object>? result;
          unawaited(load.then<void>((value) => result = value));
          time.elapse(const Duration(milliseconds: 999));
          expect(eligibility.calls, 1);
          expect(result, isNull);
          time.elapse(const Duration(milliseconds: 1));
          expect(result?.exceptionOrNull(), isA<NetworkFailure>());
          expect(
            result?.exceptionOrNull()?.context['deadlineExceeded'],
            isTrue,
          );
          expect(parent.isCancelled, isFalse);

          eligibility.pending!.complete();
          time.flushMicrotasks();
          expect(remote.calls, 0);
          expect(time.nonPeriodicTimerCount, timersBeforeLoad);
        });
      },
    );
  }

  test('a cache hit does not reset failures or require a probe', () async {
    final remote = _FakeAgentQueriesRemoteDataSource();
    final eligibility = _AllowingEligibility();
    final repository = AgentQueriesRepositoryChainFactory.build(
      remoteDataSource: remote,
      eligibility: eligibility,
      maxCacheSize: 5,
      cacheTtl: const Duration(minutes: 1),
    ).repository;
    final other = request.copyWith(sql: 'SELECT 2');
    expect((await repository.executeSql(request)).isSuccess(), isTrue);
    remote.unavailable = true;
    for (var i = 0; i < 5; i++) {
      expect(
        (await repository.executeSql(other))
            .exceptionOrNull()
            ?.context['httpStatusCode'],
        503,
      );
      expect((await repository.executeSql(request)).isSuccess(), isTrue);
    }
    final blocked = await repository.executeSql(other);
    expect(blocked.exceptionOrNull()?.context['circuitBreakerState'], 'open');
    expect(remote.calls, 6);
    expect(eligibility.calls, 12);
  });

  test(
    'an expired parent or invalid budget never starts eligibility',
    () async {
      final eligibility = _AllowingEligibility();
      final remote = _FakeAgentQueriesRemoteDataSource();
      final repository = AgentQueriesRepositoryChainFactory.build(
        remoteDataSource: remote,
        eligibility: eligibility,
        maxCacheSize: 5,
      ).repository;
      final parent = AgentQueriesCancelScope(
        deadline: AgentQueryDeadline(Duration.zero),
      );
      final expired = await repository.executeSql(request, cancelScope: parent);
      final invalid = await repository.executeSqlBatch(
        batch.copyWith(totalTimeoutMs: 0),
      );

      expect(expired.exceptionOrNull()?.context['deadlineExceeded'], isTrue);
      expect(invalid.exceptionOrNull(), isA<ValidationFailure>());
      expect(eligibility.calls, 0);
      expect(remote.calls, 0);
    },
  );

  test('scheduled capture cancellation reaches eligibility without an explicit scope', () async {
    final eligibility = _AllowingEligibility()..pending = Completer<void>();
    final remote = _FakeAgentQueriesRemoteDataSource();
    final chain = AgentQueriesRepositoryChainFactory.build(
      remoteDataSource: remote,
      eligibility: eligibility,
      maxCacheSize: 5,
    );
    final parent = AgentQueriesCancelScope();
    final capture = ScheduledQueryCapture(cancelScope: parent);
    final pending = capture.run(() => chain.repository.executeSql(request));
    expect(eligibility.calls, 1);
    parent.cancelAll();
    eligibility.pending!.complete();

    expect((await pending).exceptionOrNull(), isA<OperationCancelledFailure>());
    expect(remote.calls, 0);
  });

  test('a timeout releases shared SQL without resetting the budget after eligibility', () {
    fakeAsync((time) {
      final eligibility = _AllowingEligibility()..pending = Completer<void>();
      final remote = _FakeAgentQueriesRemoteDataSource()
        ..pending = Completer<void>();
      final chain = AgentQueriesRepositoryChainFactory.build(
        remoteDataSource: remote,
        eligibility: eligibility,
        maxCacheSize: 5,
      );
      final timersBeforeLoad = time.nonPeriodicTimerCount;
      final results = <AppResult<Object>>[];
      void load() =>
          unawaited(chain.repository.executeSql(request).then(results.add));
      load();
      load();
      time.elapse(const Duration(milliseconds: 600));
      eligibility.pending!.complete();
      time.flushMicrotasks();
      expect(remote.calls, 1);
      expect(chain.coalescingRepository.coalescedCount, 1);

      time.elapse(const Duration(milliseconds: 400));
      expect(results, hasLength(2));
      for (final result in results) {
        expect(result.exceptionOrNull()?.context['deadlineExceeded'], isTrue);
      }
      load();
      time.flushMicrotasks();
      expect(remote.calls, 2);
      remote.pending!.complete();
      time.flushMicrotasks();
      expect(results.last.isSuccess(), isTrue);
      expect(time.nonPeriodicTimerCount, timersBeforeLoad);
    });
  });

  test(
    'builds AgentQueriesRepository decorator chain without REST inflight when disabled',
    () {
      final chain = AgentQueriesRepositoryChainFactory.build(
        remoteDataSource: _FakeAgentQueriesRemoteDataSource(),
        eligibility: _AllowingEligibility(),
        maxCacheSize: 50,
      );

      check(chain.repository).isA<DeadlineAgentQueriesRepository>();
      check(chain.metricsRepository).isA<MetricsAgentQueriesRepository>();
      check(chain.cachingRepository).isA<CachingAgentQueriesRepository>();
      check(chain.decorators).deepEquals(<String>[
        'DeadlineAgentQueriesRepository',
        'GatedAgentQueriesRepository',
        'CachingAgentQueriesRepository',
        'CoalescingAgentQueriesRepository',
        'CircuitBreakerAgentQueriesRepository',
        'RetryingAgentQueriesRepository',
        'AdaptiveTimeoutAgentQueriesRepository',
        'MetricsAgentQueriesRepository',
        'AgentQueriesRepositoryImpl',
      ]);
    },
  );

  test(
    'inserts RestInflightAgentQueriesRepository when REST inflight is enabled',
    () {
      final chain = AgentQueriesRepositoryChainFactory.build(
        remoteDataSource: _FakeAgentQueriesRemoteDataSource(),
        eligibility: _AllowingEligibility(),
        maxCacheSize: 50,
        agentSqlRestMaxInflightPerAgent: 8,
      );

      check(chain.repository).isA<DeadlineAgentQueriesRepository>();
      check(chain.metricsRepository).isA<MetricsAgentQueriesRepository>();
      check(chain.cachingRepository).isA<CachingAgentQueriesRepository>();
      check(chain.decorators).deepEquals(<String>[
        'DeadlineAgentQueriesRepository',
        'GatedAgentQueriesRepository',
        'CachingAgentQueriesRepository',
        'CoalescingAgentQueriesRepository',
        'CircuitBreakerAgentQueriesRepository',
        'RetryingAgentQueriesRepository',
        'AdaptiveTimeoutAgentQueriesRepository',
        'MetricsAgentQueriesRepository',
        'RestInflightAgentQueriesRepository',
        'AgentQueriesRepositoryImpl',
      ]);
    },
  );
}
