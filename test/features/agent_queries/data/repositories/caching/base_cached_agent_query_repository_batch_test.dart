import 'dart:async';

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_parcelas_mensal_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_diario_vendas_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_parcelas_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_total_diario_vendas_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_parcelas_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/cache/calendar_bucket_closure.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_cache_invalidate_scope.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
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

class _CountingDelegate implements ResumoTotalDiarioVendasRepository {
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
