import 'dart:async';

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_parcelas_mensal_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_diario_vendas_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/datasources/agent_queries_remote_datasource.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_parcelas_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_total_diario_vendas_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_parcelas_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/cache/calendar_bucket_closure.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_cache_invalidate_scope.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_total_diario_vendas_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

import '../../facts/memory_agent_query_facts_store.dart';

class _MockAgentQueriesRepository extends Mock
    implements AgentQueriesRepository {}

class _Remote extends Mock implements AgentQueriesRemoteDataSource {}

class _CountingDelegate implements ResumoTotalDiarioVendasRepository {
  List<ResumoTotalDiarioVendasRow>? rangeRows;
  final failures = <int, AppFailure>{};
  AgentQueriesCancelScope? lastScope;
  int loadCount = 0;
  ResumoTotalDiarioVendasFilter? lastFilter;

  @override
  Future<AppResult<List<ResumoTotalDiarioVendasRow>>> load({
    required String userId,
    required String agentId,
    required ResumoTotalDiarioVendasFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    loadCount++;
    lastFilter = filter;
    lastScope = cancelScope;
    final failure = failures[filter.dataVendaInicio.day];
    if (failure != null) return Failure(failure);
    if (rangeRows case final rows?) return Success(rows);
    final days = CalendarBucketClosure.daysInRange(
      start: filter.dataVendaInicio,
      end: filter.dataVendaFim,
    );
    return Success<List<ResumoTotalDiarioVendasRow>, AppFailure>(
      days
          .map(
            (day) => ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: day,
              qtdVendas: day.day,
              valorTotalDiarioVenda: day.day.toDouble(),
            ),
          )
          .toList(growable: false),
    );
  }
}

class _FailingDelegate implements ResumoTotalDiarioVendasRepository {
  @override
  Future<AppResult<List<ResumoTotalDiarioVendasRow>>> load({
    required String userId,
    required String agentId,
    required ResumoTotalDiarioVendasFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    return const Failure<List<ResumoTotalDiarioVendasRow>, AppFailure>(
      UnknownFailure(message: 'range-coalesce-failed'),
    );
  }
}

void main() {
  const strategy = ResumoTotalDiarioVendasCacheStrategy();
  final clock = DateTime(2026, 6, 3);

  late _MockAgentQueriesRepository agentQueries;
  late _CountingDelegate delegate;
  late CachingResumoTotalDiarioVendasRepositoryImpl cachingRepo;

  setUpAll(() {
    registerFallbackValue(
      const AgentSqlExecuteRequest(agentId: 'fallback', sql: 'SELECT 1'),
    );
    registerFallbackValue(
      const AgentSqlExecuteBatchRequest(
        agentId: 'fallback',
        commands: <AgentSqlExecuteBatchCommand>[
          AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
        ],
      ),
    );
  });

  setUp(() {
    agentQueries = _MockAgentQueriesRepository();
    delegate = _CountingDelegate();
    cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
      delegate: delegate,
      factsStore: memoryAgentQueryFactsStore(),
      agentQueriesRepository: agentQueries,
      clock: () => clock,
      useExecuteBatchForBuckets: true,
    );
  });

  for (final (bridgeMs, sqlMs) in [
    (90000, 90000),
    (300000, 300000),
    (300001, 300000),
    (360000, 300000),
  ]) {
    test(
      'bucket batch preserves bridge $bridgeMs and sends SQL $sqlMs',
      () async {
        final remote = _Remote();
        when(() => remote.postSqlExecuteBatch(any())).thenAnswer(
          (_) async => {
            'response': {
              'success': true,
              'item': {
                'success': true,
                'result': {
                  'items': [
                    {'index': 0, 'ok': true, 'rows': <Object>[]},
                  ],
                },
              },
            },
          },
        );
        final repository = CachingResumoTotalDiarioVendasRepositoryImpl(
          delegate: delegate,
          factsStore: memoryAgentQueryFactsStore(),
          agentQueriesRepository: AgentQueriesRepositoryImpl(remote),
          clock: () => clock,
          useExecuteBatchForBuckets: true,
        );

        final result = await repository.load(
          userId: 'u1',
          agentId: 'a1',
          filter: ResumoTotalDiarioVendasFilter(
            dataVendaInicio: clock,
            dataVendaFim: clock,
          ),
          bridgeTimeoutMs: bridgeMs,
        );

        expect(result.getOrThrow(), isEmpty);
        final request =
            verify(() => remote.postSqlExecuteBatch(captureAny()))
                    .captured
                    .single
                as AgentSqlExecuteBatchRequest;
        expect(request.bridgeTimeoutMs, bridgeMs);
        expect(request.options?.sqlTimeoutMs, sqlMs);
        expect(delegate.loadCount, 0);
      },
    );
  }

  test('invalid flags stop range and batch execution before SQL', () async {
    final result = await cachingRepo.load(
      userId: 'u1',
      agentId: 'a1',
      filter: ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 2),
        geraFinanceiro: 'X',
      ),
    );

    expect(result.exceptionOrNull(), isA<ValidationFailure>());
    expect(result.exceptionOrNull()!.message, 'geraFinanceiro must be S or N');
    expect(delegate.loadCount, 0);
    verifyZeroInteractions(agentQueries);
  });

  group('access failures during bucket loading', () {
    String keyFor(ResumoTotalDiarioVendasFilter filter, int day) =>
        strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: DateTime(2026, 1, day).toIso8601String().substring(0, 10),
          rangeFilter: filter,
        );

    Future<ResumoTotalDiarioVendasFilter> seed(
      int days,
      Iterable<int> hits,
    ) async {
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026),
        dataVendaFim: DateTime(2026, 1, days, 23, 59, 59, 999, 999),
      );
      for (final day in hits) {
        await cachingRepo.factsStore.writePayload(
          storageKey: keyFor(filter, day),
          payload: strategy.encodePayload([
            ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: DateTime(2026, 1, day),
              qtdVendas: 1,
              valorTotalDiarioVenda: 1,
            ),
          ]),
          schemaVersion: strategy.schemaVersion,
        );
      }
      return filter;
    }

    for (final failure in const <AppFailure>[
      AuthorizationFailure(message: 'denied'),
      SessionFailure(message: 'expired'),
    ]) {
      test(
        'should stop ranges and queued singles on ${failure.message}',
        () async {
          final filter = await seed(10, [3, 6, 9]);
          delegate.failures[4] = failure;
          when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
            (_) async =>
                const Failure(NetworkFailure(message: 'unexpected batch')),
          );
          final result = await cachingRepo.load(
            userId: 'u1',
            agentId: 'a1',
            filter: filter,
          );
          expect(result.exceptionOrNull(), same(failure));
          expect(delegate.loadCount, 2);
          verifyNever(() => agentQueries.executeSqlBatch(any()));
          for (final day in [1, 2, 7, 8, 10]) {
            expect(
              await cachingRepo.factsStore.readPayload(
                storageKey: keyFor(filter, day),
              ),
              isNull,
            );
          }
          expect(
            await cachingRepo.factsStore.readPayload(
              storageKey: keyFor(filter, 3),
            ),
            isNotNull,
          );
        },
      );

      test(
        'should prefer ${failure.message} over an earlier network failure',
        () async {
          final filter = await seed(5, [3]);
          delegate.failures[1] = const NetworkFailure(message: 'offline');
          delegate.failures[4] = failure;
          final result = await cachingRepo.load(
            userId: 'u1',
            agentId: 'a1',
            filter: filter,
          );
          expect(result.exceptionOrNull(), same(failure));
          expect(delegate.loadCount, 2);
        },
      );

      test(
        'should stop before the next SQL batch on ${failure.message}',
        () async {
          const limit = kAgentSqlExecuteBatchMaxCommands;
          final filter = await seed(2 * limit + 1, [
            for (var i = 1; i <= limit; i++) 2 * i,
          ]);
          when(() => agentQueries.executeSqlBatch(any()))
              .thenAnswer((_) async => Failure(failure));
          final result = await cachingRepo.load(
            userId: 'u1',
            agentId: 'a1',
            filter: filter,
          );
          expect(result.exceptionOrNull(), same(failure));
          verify(() => agentQueries.executeSqlBatch(any())).called(1);
          expect(delegate.loadCount, 0);
        },
      );

      for (final parallelism in [1, 3]) {
        test(
          'should discard pending writes and stop waves on ${failure.message} (parallelism $parallelism)',
          () async {
            cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
              delegate: delegate,
              factsStore: memoryAgentQueryFactsStore(),
              clock: () => clock,
              bucketLoadConcurrency: parallelism,
              useExecuteBatchForBuckets: false,
            );
            final filter = await seed(7, [2, 4, 6]);
            delegate.failures[3] = failure;
            final parent = AgentQueriesCancelScope();
            final result = await cachingRepo.load(
              userId: 'u1',
              agentId: 'a1',
              filter: filter,
              cancelScope: parent,
            );
            expect(result.exceptionOrNull(), same(failure));
            expect(delegate.loadCount, 2);
            expect(parent.isCancelled, isFalse);
            if (parallelism > 1) {
              expect(delegate.lastScope?.isCancelled, isTrue);
            }
            expect(
              await cachingRepo.factsStore.readPayload(
                storageKey: keyFor(filter, 1),
              ),
              isNull,
            );
            expect(
              await cachingRepo.factsStore.readPayload(
                storageKey: keyFor(filter, 5),
              ),
              isNull,
            );
          },
        );
      }

      for (final batch in [true, false]) {
        test(
          'should not evict a bad cached payload when access fails with ${failure.message} (batch: $batch)',
          () async {
            if (batch) {
              when(() => agentQueries.executeSqlBatch(any()))
                  .thenAnswer((_) async => Failure(failure));
            } else {
              cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
                delegate: delegate,
                factsStore: memoryAgentQueryFactsStore(),
                clock: () => clock,
                useExecuteBatchForBuckets: false,
              );
            }
            final filter = await seed(1, []);
            final key = keyFor(filter, 1);
            await cachingRepo.factsStore.writePayload(
              storageKey: key,
              payload: [1, 2, 3],
              schemaVersion: strategy.schemaVersion,
            );
            delegate.failures[1] = failure;
            final result = await cachingRepo.load(
              userId: 'u1',
              agentId: 'a1',
              filter: filter,
            );
            expect(result.exceptionOrNull(), same(failure));
            expect(delegate.loadCount, batch ? 0 : 1);
            expect(await cachingRepo.factsStore.readPayload(storageKey: key), [
              1,
              2,
              3,
            ]);
          },
        );
      }
    }
  });

  test('365 daily buckets read each of 5000 range rows once', () async {
    final rows = CountingRows([
      for (var i = 0; i < 5000; i++)
        ResumoTotalDiarioVendasRow(
          codEmpresa: 1,
          codFilial: i ~/ 365 + 1,
          dataVenda: DateTime(2025, 1, 365 - i % 365, 23, 59),
          qtdVendas: i,
          valorTotalDiarioVenda: 1,
        ),
    ]);
    delegate.rangeRows = rows;
    final result = await cachingRepo.load(
      userId: 'u1',
      agentId: 'a1',
      filter: ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2025),
        dataVendaFim: DateTime(2025, 12, 31),
      ),
      cachePolicy: AgentQueryLoadPolicy.forceRefresh,
    );
    final loaded = result.getOrThrow();
    expect(delegate.loadCount, 1);
    expect(rows.reads, 5000);
    expect(loaded, hasLength(5000));
    expect(loaded.map((row) => row.qtdVendas), [
      for (var day = 364; day >= 0; day--)
        for (var i = day; i < 5000; i += 365) i,
    ]);
  });

  test(
    'forceRefresh multi-bucket uses one range delegate load (coalesce)',
    () async {
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 3, 23, 59, 59, 999, 999),
      );

      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
        cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      );

      expect(
        result.getOrNull()?.map((row) => row.qtdVendas).toList(),
        <int>[1, 2, 3],
      );
      verifyNever(() => agentQueries.executeSqlBatch(any()));
      check(delegate.loadCount).equals(1);
      check(delegate.lastFilter!.dataVendaInicio).equals(DateTime(2026, 6));
      check(
        DateTime(
          delegate.lastFilter!.dataVendaFim.year,
          delegate.lastFilter!.dataVendaFim.month,
          delegate.lastFilter!.dataVendaFim.day,
        ),
      ).equals(DateTime(2026, 6, 3));
    },
  );

  test(
    'multi-bucket coalesce runs even when executeBatch is disabled',
    () async {
      cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
        delegate: delegate,
        factsStore: memoryAgentQueryFactsStore(),
        agentQueriesRepository: agentQueries,
        clock: () => clock,
        useExecuteBatchForBuckets: false,
      );

      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 3, 23, 59, 59, 999, 999),
      );

      await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
        cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      );

      verifyNever(() => agentQueries.executeSqlBatch(any()));
      check(delegate.loadCount).equals(1);
    },
  );

  test('range coalesce failure fails the whole load', () async {
    cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
      delegate: _FailingDelegate(),
      factsStore: memoryAgentQueryFactsStore(),
      agentQueriesRepository: agentQueries,
      clock: () => clock,
      useExecuteBatchForBuckets: true,
    );

    final filter = ResumoTotalDiarioVendasFilter(
      dataVendaInicio: DateTime(2026, 6),
      dataVendaFim: DateTime(2026, 6, 3, 23, 59, 59, 999, 999),
    );

    final result = await cachingRepo.load(
      userId: 'u1',
      agentId: 'a1',
      filter: filter,
      cachePolicy: AgentQueryLoadPolicy.forceRefresh,
    );

    check(result.isError()).isTrue();
    expect(
      result.exceptionOrNull()?.message,
      contains('range-coalesce-failed'),
    );
  });

  test(
    'defaultLoad cold closed days coalesce to one range load and persist',
    () async {
      // All days closed relative to July clock.
      cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
        delegate: delegate,
        factsStore: memoryAgentQueryFactsStore(),
        agentQueriesRepository: agentQueries,
        clock: () => DateTime(2026, 7, 23),
        useExecuteBatchForBuckets: true,
      );

      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 3, 23, 59, 59, 999, 999),
      );

      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
      );

      expect(
        result.getOrNull()?.map((row) => row.qtdVendas).toList(),
        <int>[1, 2, 3],
      );
      verifyNever(() => agentQueries.executeSqlBatch(any()));
      check(delegate.loadCount).equals(1);

      for (final bucketId in <String>[
        '2026-06-01',
        '2026-06-02',
        '2026-06-03',
      ]) {
        final storageKey = strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: bucketId,
          rangeFilter: filter,
        );
        final cached = await cachingRepo.factsStore.readPayload(
          storageKey: storageKey,
          expectedSchemaVersion: strategy.schemaVersion,
        );
        check(cached).isNotNull();
      }
    },
  );

  test(
    'defaultLoad partial cache hit still uses one range load for misses',
    () async {
      final factsStore = memoryAgentQueryFactsStore();
      cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
        delegate: delegate,
        factsStore: factsStore,
        agentQueriesRepository: agentQueries,
        clock: () => clock,
        useExecuteBatchForBuckets: true,
      );

      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 3, 23, 59, 59, 999, 999),
      );

      await factsStore.writePayload(
        storageKey: strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-06-01',
          rangeFilter: filter,
        ),
        payload: strategy.encodePayload(<ResumoTotalDiarioVendasRow>[
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 6),
            qtdVendas: 99,
            valorTotalDiarioVenda: 99,
          ),
        ]),
        schemaVersion: strategy.schemaVersion,
      );

      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
      );

      // Closed hit keeps cached 99; open/miss days come from one range load.
      expect(
        result.getOrNull()?.map((row) => row.qtdVendas).toList(),
        <int>[99, 2, 3],
      );
      verifyNever(() => agentQueries.executeSqlBatch(any()));
      check(delegate.loadCount).equals(1);
    },
  );

  for (final cancel in [false, true]) {
    test(
      'should reject late batch persistence after ${cancel ? 'cancellation' : 'invalidation'}',
      () async {
        final started = Completer<void>();
        final release = Completer<void>();
        final scope = AgentQueriesCancelScope();
        when(() => agentQueries.executeSqlBatch(any(), cancelScope: scope))
            .thenAnswer((
              invocation,
            ) async {
              if (!started.isCompleted) started.complete();
              await release.future;
              final request =
                  invocation.positionalArguments.single
                      as AgentSqlExecuteBatchRequest;
              return Success<AgentSqlBatchExecutionResult, AppFailure>(
                AgentSqlBatchExecutionResult(
                  totalCommands: request.commands.length,
                  successfulCommands: request.commands.length,
                  failedCommands: 0,
                  items: List<AgentSqlBatchExecutionItem>.generate(
                    request.commands.length,
                    (index) => AgentSqlBatchExecutionItem(
                      index: index,
                      ok: true,
                      rows: <Map<String, dynamic>>[
                        <String, dynamic>{
                          'codEmpresa': 1,
                          'codFilial': 1,
                          'dataVenda': request
                              .commands[index]
                              .namedParams['dataVendaInicio'],
                          'qtdVendas': 7,
                          'valorTotalDiarioVenda': 7.0,
                        },
                      ],
                      rowCount: 1,
                    ),
                  ),
                ),
              );
            });

        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6),
          dataVendaFim: DateTime(2026, 6, 1, 23, 59, 59),
        );
        final pending = cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
          cancelScope: scope,
        );
        await started.future;
        if (cancel) {
          scope.cancelAll();
        } else {
          await cachingRepo.invalidateCache(
            const AgentQueryCacheInvalidateAgent(userId: 'u1', agentId: 'a1'),
          );
        }
        release.complete();
        final result = await pending;
        if (cancel) {
          expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
        } else {
          expect(result.isSuccess(), isTrue);
        }
        expect(
          await cachingRepo.factsStore.readPayload(
            storageKey: strategy.storageKey(
              userId: 'u1',
              agentId: 'a1',
              bucketId: '2026-06-01',
              rangeFilter: filter,
            ),
            expectedSchemaVersion: strategy.schemaVersion,
          ),
          isNull,
        );
      },
    );
  }

  group('monthly range grouping', () {
    late CachingResumoParcelasMensalRepositoryImpl monthly;
    final requests = <AgentSqlExecuteRequest>[];
    Map<String, dynamic> row(int year, int month) => {
      'CodEmpresa': 1,
      'CodFilial': 1,
      'Ano': year,
      'Mes': month,
      'QtdVendas': month,
      'ValorParcela': 45.0,
    };
    setUp(() {
      requests.clear();
      monthly = CachingResumoParcelasMensalRepositoryImpl(
        delegate: ResumoParcelasMensalRepositoryImpl(agentQueries),
        factsStore: memoryAgentQueryFactsStore(),
        agentQueriesRepository: agentQueries,
        clock: () => clock,
      );
      when(() => agentQueries.executeSql(any())).thenAnswer((invocation) async {
        final request =
            invocation.positionalArguments.single as AgentSqlExecuteRequest;
        requests.add(request);
        final params = request.namedParams;
        final months = CalendarBucketClosure.monthsInRange(
          start: DateTime.parse(params['dataVendaInicio']! as String),
          end: DateTime.parse(params['dataVendaFim']! as String),
        );
        return Success(
          AgentSqlExecutionResult(
            rows: [for (final m in months) row(m.year, m.month)],
            rowCount: months.length,
          ),
        );
      });
    });

    test(
      'rejects a mixed batch item even when only the year differs',
      () async {
        final filter = ResumoParcelasMensalFilter(
          dataVendaInicio: DateTime(2026, 5),
          dataVendaFim: DateTime(2026, 5, 31),
        );
        when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
          (_) async => Success(
            AgentSqlBatchExecutionResult(
              totalCommands: 1,
              successfulCommands: 1,
              failedCommands: 0,
              items: [
                AgentSqlBatchExecutionItem(
                  index: 0,
                  ok: true,
                  rowCount: 2,
                  rows: [row(2026, 5), row(2025, 5)],
                ),
              ],
            ),
          ),
        );
        final result = await monthly.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );

        expect(result.exceptionOrNull(), isA<UnknownFailure>());
        final key = monthly.strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-05',
          rangeFilter: filter,
        );
        expect(await monthly.factsStore.readPayload(storageKey: key), isNull);
      },
    );

    test('twelve closed months across years use one bounded SQL command and warm all keys', () async {
      final filter = ResumoParcelasMensalFilter(
        dataVendaInicio: DateTime(2025, 6),
        dataVendaFim: DateTime(2026, 5, 31),
      );
      for (var i = 0; i < 2; i++) {
        final result = await monthly.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );
        expect(result.getOrThrow().map((r) => r.mes), [
          6,
          7,
          8,
          9,
          10,
          11,
          12,
          1,
          2,
          3,
          4,
          5,
        ]);
      }
      expect(
        requests.single.executeOptions?.maxRows,
        AgentQueriesBoundedResultMaxRows.resumoParcelasMensal,
      );
      expect(requests.single.namedParams['dataVendaInicio'], '2025-06-01');
      expect(requests.single.namedParams['dataVendaFim'], '2026-05-31');
      verifyNever(() => agentQueries.executeSqlBatch(any()));
    });

    test('splits on a warm month and preserves partial dates and filter dimensions', () async {
      final filter = ResumoParcelasMensalFilter(
        dataVendaInicio: DateTime(2026, 1, 12),
        dataVendaFim: DateTime(2026, 5, 8),
        codEmpresa: 7,
        codVendedor: 22,
        preVenda: 'S',
      );
      const monthlyStrategy = ResumoParcelasMensalCacheStrategy();
      String key(String id) => monthlyStrategy.storageKey(
        userId: 'u1',
        agentId: 'a1',
        bucketId: id,
        rangeFilter: filter,
      );
      await monthly.factsStore.writePayload(
        storageKey: key('2026-03'),
        schemaVersion: monthlyStrategy.schemaVersion,
        payload: monthlyStrategy.encodePayload(const [
          ResumoParcelasMensalRow(
            codEmpresa: 7,
            codFilial: 1,
            ano: 2026,
            mes: 3,
            anoMes: '2026/03',
            qtdVendas: 99,
            valorParcela: 100,
          ),
        ]),
      );
      final result = await monthly.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
      );
      expect(result.getOrThrow().map((r) => r.qtdVendas), [1, 2, 99, 4, 5]);
      expect(
        requests.map(
          (r) =>
              (r.namedParams['dataVendaInicio'], r.namedParams['dataVendaFim']),
        ),
        [
          ('2026-01-12', '2026-02-28'),
          ('2026-04-01', '2026-05-08'),
        ],
      );
      for (final request in requests) {
        expect(request.namedParams['preVenda'], 'S');
        expect(request.sql, contains('22'));
      }
      for (final id in ['2026-01', '2026-05']) {
        expect(
          await monthly.factsStore.readPayload(storageKey: key(id)),
          isNull,
        );
      }
    });

    test('an inconsistent monthly response fails without retrying or warming any key', () async {
      when(() => agentQueries.executeSql(any())).thenAnswer(
        (_) async =>
            Success(AgentSqlExecutionResult(rows: [row(2026, 1)], rowCount: 2)),
      );
      final filter = ResumoParcelasMensalFilter(
        dataVendaInicio: DateTime(2026),
        dataVendaFim: DateTime(2026, 2, 28),
      );
      final result = await monthly.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
      );
      expect(result.exceptionOrNull(), isA<UnknownFailure>());
      verify(() => agentQueries.executeSql(any())).called(1);
      verifyNever(() => agentQueries.executeSqlBatch(any()));
      for (final id in ['2026-01', '2026-02']) {
        final key = const ResumoParcelasMensalCacheStrategy().storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: id,
          rangeFilter: filter,
        );
        expect(await monthly.factsStore.readPayload(storageKey: key), isNull);
      }
    });

    test('a capped monthly range retries bounded commands instead of persisting a partial result', () async {
      const limit = AgentQueriesBoundedResultMaxRows.resumoParcelasMensal;
      when(() => agentQueries.executeSql(any())).thenAnswer(
        (_) async => Success(
          AgentSqlExecutionResult(
            rows: List.filled(limit, row(2026, 1)),
            rowCount: limit,
          ),
        ),
      );
      when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
        (_) async => Success(
          AgentSqlBatchExecutionResult(
            totalCommands: 2,
            successfulCommands: 2,
            failedCommands: 0,
            items: [
              for (var i = 0; i < 2; i++)
                AgentSqlBatchExecutionItem(
                  index: i,
                  ok: true,
                  rows: [row(2026, i + 1)],
                  rowCount: 1,
                ),
            ],
          ),
        ),
      );
      final filter = ResumoParcelasMensalFilter(
        dataVendaInicio: DateTime(2026),
        dataVendaFim: DateTime(2026, 2, 28),
      );
      for (var i = 0; i < 2; i++) {
        final result = await monthly.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );
        expect(result.getOrThrow().map((r) => r.mes), [1, 2]);
      }
      verify(() => agentQueries.executeSql(any())).called(1);
      final batch =
          verify(() => agentQueries.executeSqlBatch(captureAny()))
                  .captured
                  .single
              as AgentSqlExecuteBatchRequest;
      expect(batch.commands, hasLength(2));
      expect(batch.options?.maxRows, limit);
    });
  });

  test(
    'monthly batch clips both dates and leaves the full month uncached',
    () async {
      final monthly = CachingResumoParcelasMensalRepositoryImpl(
        delegate: ResumoParcelasMensalRepositoryImpl(agentQueries),
        factsStore: memoryAgentQueryFactsStore(),
        agentQueriesRepository: agentQueries,
        clock: () => clock,
      );
      final filter = ResumoParcelasMensalFilter(
        dataVendaInicio: DateTime(2026, 5, 4),
        dataVendaFim: DateTime(2026, 5, 12),
      );
      when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
        (_) async => const Success(
          AgentSqlBatchExecutionResult(
            totalCommands: 1,
            successfulCommands: 1,
            failedCommands: 0,
            items: [
              AgentSqlBatchExecutionItem(
                index: 0,
                ok: true,
                rowCount: 1,
                rows: [
                  {
                    'CodEmpresa': 1,
                    'CodFilial': 1,
                    'Ano': 2026,
                    'Mes': 5,
                    'QtdVendas': 1,
                    'ValorParcela': 45.0,
                  },
                ],
              ),
            ],
          ),
        ),
      );
      final result = await monthly.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
      );
      check(result.getOrThrow().single.valorParcela).equals(45);
      final request =
          verify(() => agentQueries.executeSqlBatch(captureAny()))
                  .captured
                  .single
              as AgentSqlExecuteBatchRequest;
      final params = request.commands.single.namedParams;
      check(params['dataVendaInicio']).equals('2026-05-04');
      check(params['dataVendaFim']).equals('2026-05-12');
      final key = const ResumoParcelasMensalCacheStrategy().storageKey(
        userId: 'u1',
        agentId: 'a1',
        bucketId: '2026-05',
        rangeFilter: filter,
      );
      expect(await monthly.factsStore.readPayload(storageKey: key), isNull);
    },
  );

  for (final failed in [false, true]) {
    test(
      'should evict a stale fact only on empty batch success (failed: $failed)',
      () async {
        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6),
          dataVendaFim: DateTime(2026, 6),
        );
        final key = strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-06-01',
          rangeFilter: filter,
        );
        await cachingRepo.factsStore.writePayload(
          storageKey: key,
          schemaVersion: strategy.schemaVersion,
          payload: strategy.encodePayload([
            ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: DateTime(2026, 6),
              qtdVendas: 99,
              valorTotalDiarioVenda: 99,
            ),
          ]),
        );
        when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
          (_) async => Success(
            AgentSqlBatchExecutionResult(
              totalCommands: 1,
              successfulCommands: failed ? 0 : 1,
              failedCommands: failed ? 1 : 0,
              items: [
                AgentSqlBatchExecutionItem(
                  index: 0,
                  ok: !failed,
                  rowCount: 0,
                  rows: const [],
                ),
              ],
            ),
          ),
        );

        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
          cachePolicy: AgentQueryLoadPolicy.forceRefresh,
        );
        expect(result.isError(), failed);
        final cached = await cachingRepo.factsStore.readPayload(
          storageKey: key,
        );
        if (failed) {
          expect(strategy.decodePayload(cached!).single.qtdVendas, 99);
        } else {
          expect(cached, isNull);
        }
      },
    );
  }

  test(
    'should reject duplicate indexes before writing a closed fact',
    () async {
      when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
        (_) async => const Success(
          AgentSqlBatchExecutionResult(
            totalCommands: 1,
            successfulCommands: 1,
            failedCommands: 1,
            items: [
              AgentSqlBatchExecutionItem(
                index: 0,
                ok: false,
                rowCount: 0,
                rows: [],
                error: 'failed',
              ),
              AgentSqlBatchExecutionItem(
                index: 0,
                ok: true,
                rowCount: 1,
                rows: [
                  {
                    'codEmpresa': 1,
                    'codFilial': 1,
                    'dataVenda': '2026-06-01',
                    'qtdVendas': 7,
                    'valorTotalDiarioVenda': 7.0,
                  },
                ],
              ),
            ],
          ),
        ),
      );
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6),
      );
      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
      );
      expect(result.isError(), isTrue);
      expect(
        await cachingRepo.factsStore.readPayload(
          storageKey: strategy.storageKey(
            userId: 'u1',
            agentId: 'a1',
            bucketId: '2026-06-01',
            rangeFilter: filter,
          ),
        ),
        isNull,
      );
    },
  );

  for (final (successes, failures) in [(0, 1), (1, 1), (0, 0)]) {
    test(
      'should skip closed facts when a successful item reports $successes successes and $failures failures',
      () async {
        when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
          (_) async => Success(
            AgentSqlBatchExecutionResult(
              totalCommands: 1,
              successfulCommands: successes,
              failedCommands: failures,
              items: const [
                AgentSqlBatchExecutionItem(
                  index: 0,
                  ok: true,
                  rowCount: 1,
                  rows: [
                    {
                      'codEmpresa': 1,
                      'codFilial': 1,
                      'dataVenda': '2026-06-01',
                      'qtdVendas': 7,
                      'valorTotalDiarioVenda': 7.0,
                    },
                  ],
                ),
              ],
            ),
          ),
        );
        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6),
          dataVendaFim: DateTime(2026, 6),
        );
        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );
        expect(result.isError(), isTrue);
        expect(
          await cachingRepo.factsStore.readPayload(
            storageKey: strategy.storageKey(
              userId: 'u1',
              agentId: 'a1',
              bucketId: '2026-06-01',
              rangeFilter: filter,
            ),
          ),
          isNull,
        );
      },
    );
  }

  test(
    'rejects a batch day from another command and retries the miss',
    () async {
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6, 2),
        dataVendaFim: DateTime(2026, 6, 2),
      );
      var day = '2026-06-01';
      when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
        (_) async => Success(
          AgentSqlBatchExecutionResult(
            totalCommands: 1,
            successfulCommands: 1,
            failedCommands: 0,
            items: [
              AgentSqlBatchExecutionItem(
                index: 0,
                ok: true,
                rowCount: 1,
                rows: [
                  {
                    'CodEmpresa': 1,
                    'CodFilial': 1,
                    'DataVenda': day,
                    'QtdVendas': 7,
                    'ValorTotalDiarioVenda': 7.0,
                  },
                ],
              ),
            ],
          ),
        ),
      );
      Future<AppResult<List<ResumoTotalDiarioVendasRow>>> load() =>
          cachingRepo.load(userId: 'u1', agentId: 'a1', filter: filter);

      expect((await load()).exceptionOrNull(), isA<UnknownFailure>());
      day = '2026-06-02';
      for (var i = 0; i < 2; i++) {
        expect(
          (await load()).getOrThrow().single.dataVenda,
          DateTime(2026, 6, 2),
        );
      }
      verify(() => agentQueries.executeSqlBatch(any())).called(2);
    },
  );

  test('an incomplete batch item cannot become a closed daily fact', () async {
    when(() => agentQueries.executeSqlBatch(any())).thenAnswer(
      (_) async => const Success(
        AgentSqlBatchExecutionResult(
          totalCommands: 1,
          successfulCommands: 1,
          failedCommands: 0,
          items: [
            AgentSqlBatchExecutionItem(
              index: 0,
              ok: true,
              rowCount: 2,
              rows: [
                {
                  'codEmpresa': 1,
                  'codFilial': 1,
                  'dataVenda': '2026-06-01',
                  'qtdVendas': 7,
                  'valorTotalDiarioVenda': 7.0,
                },
              ],
            ),
          ],
        ),
      ),
    );
    final filter = ResumoTotalDiarioVendasFilter(
      dataVendaInicio: DateTime(2026, 6),
      dataVendaFim: DateTime(2026, 6),
    );
    final result = await cachingRepo.load(
      userId: 'u1',
      agentId: 'a1',
      filter: filter,
    );
    expect(result.exceptionOrNull(), isA<UnknownFailure>());
    expect(
      await cachingRepo.factsStore.readPayload(
        storageKey: strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-06-01',
          rangeFilter: filter,
        ),
      ),
      isNull,
    );
  });

  test('single-bucket forceRefresh persists via executeSqlBatch', () async {
    when(() => agentQueries.executeSqlBatch(any())).thenAnswer((
      invocation,
    ) async {
      final request =
          invocation.positionalArguments.single as AgentSqlExecuteBatchRequest;
      return Success<AgentSqlBatchExecutionResult, AppFailure>(
        AgentSqlBatchExecutionResult(
          totalCommands: request.commands.length,
          successfulCommands: request.commands.length,
          failedCommands: 0,
          items: List<AgentSqlBatchExecutionItem>.generate(
            request.commands.length,
            (index) => AgentSqlBatchExecutionItem(
              index: index,
              ok: true,
              rows: <Map<String, dynamic>>[
                <String, dynamic>{
                  'codEmpresa': 1,
                  'codFilial': 1,
                  'dataVenda':
                      request.commands[index].namedParams['dataVendaInicio'],
                  'qtdVendas': 7,
                  'valorTotalDiarioVenda': 7.0,
                },
              ],
              rowCount: 1,
            ),
          ),
        ),
      );
    });

    final filter = ResumoTotalDiarioVendasFilter(
      dataVendaInicio: DateTime(2026, 6),
      dataVendaFim: DateTime(2026, 6, 1, 23, 59, 59, 999, 999),
    );

    await cachingRepo.load(
      userId: 'u1',
      agentId: 'a1',
      filter: filter,
      cachePolicy: AgentQueryLoadPolicy.forceRefresh,
    );

    verify(() => agentQueries.executeSqlBatch(any())).called(1);
    check(delegate.loadCount).equals(0);

    final storageKey = strategy.storageKey(
      userId: 'u1',
      agentId: 'a1',
      bucketId: '2026-06-01',
      rangeFilter: filter,
    );
    final cached = await cachingRepo.factsStore.readPayload(
      storageKey: storageKey,
      expectedSchemaVersion: strategy.schemaVersion,
    );
    check(cached).isNotNull();
    check(strategy.decodePayload(cached!).single.qtdVendas).equals(7);
  });
}
