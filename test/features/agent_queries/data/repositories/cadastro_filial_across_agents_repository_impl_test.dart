import 'dart:math' as math;

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_executor.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_plan_builder.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_cadastro_filial_page_use_case.dart';
import 'package:colmeia/features/agent_queries/data/repositories/cadastro_filial_across_agents_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/cadastro_filial_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_execution_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_plan.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_resolution.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_across_agents_page_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_page_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _MockTargetResolver extends Mock implements AgentQueryTargetResolver {}

class _MockPlanBuilder extends Mock implements AgentQueryPlanBuilder {}

class _MockAgentQueriesRepository extends Mock
    implements AgentQueriesRepository {}

class _MockLoadCadastroFilial extends Mock
    implements LoadCadastroFilialPageUseCase {}

void main() {
  late _MockTargetResolver targetResolver;
  late _MockPlanBuilder planBuilder;
  late AgentQueryExecutor<CadastroFilialRow> executor;
  late _MockLoadCadastroFilial loadCadastroFilial;
  late CadastroFilialAcrossAgentsRepositoryImpl repository;

  setUpAll(() {
    registerFallbackValue(
      const AgentSqlExecuteRequest(agentId: 'agent-a', sql: 'SELECT 1'),
    );
    registerFallbackValue(const CadastroFilialFilter());
    registerFallbackValue(
      const AgentQueryTargetResolution(
        consideredApprovedTargets: <AgentQueryTarget>[],
        missingClientTokenTargets: <AgentQueryTarget>[],
        consideredApprovedAgentCount: 0,
      ),
    );
    registerFallbackValue(AgentQueryKey.cadastroFilial);
    registerFallbackValue(AgentQueryExecutionStrategy.mergeAll);
  });

  setUp(() {
    targetResolver = _MockTargetResolver();
    planBuilder = _MockPlanBuilder();
    executor = AgentQueryExecutor<CadastroFilialRow>();
    loadCadastroFilial = _MockLoadCadastroFilial();
    repository = CadastroFilialAcrossAgentsRepositoryImpl(
      targetResolver: targetResolver,
      planBuilder: planBuilder,
      executor: executor,
      loadCadastroFilial: loadCadastroFilial,
    );
  });

  test(
    'executes paged branch registration query for planned targets',
    () async {
      final targetWithToken = _target('agent-a', clientToken: 'tok-a');
      final resolution = AgentQueryTargetResolution(
        consideredApprovedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        consideredApprovedAgentCount: 1,
      );
      final plan = AgentQueryPlan(
        queryKey: AgentQueryKey.cadastroFilial,
        strategy: AgentQueryExecutionStrategy.mergeAll,
        consideredApprovedAgentCount: 1,
        plannedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        bridgeTimeoutMs: 120000,
      );

      when(
        () => targetResolver.resolve(
          userId: any(named: 'userId'),
          selectedAgentIds: any(named: 'selectedAgentIds'),
        ),
      ).thenAnswer(
        (_) async =>
            Success<AgentQueryTargetResolution, AppFailure>(resolution),
      );
      when(
        () => planBuilder.build(
          queryKey: any(named: 'queryKey'),
          strategy: any(named: 'strategy'),
          resolution: any(named: 'resolution'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          raceMaxSources: any(named: 'raceMaxSources'),
          orderPlannedTargetsOnlineFirst: any(
            named: 'orderPlannedTargetsOnlineFirst',
          ),
          dedupePlannedTargetsByAgentId: any(
            named: 'dedupePlannedTargetsByAgentId',
          ),
        ),
      ).thenReturn(Success<AgentQueryPlan, AppFailure>(plan));
      when(
        () => loadCadastroFilial(
          userId: any(named: 'userId'),
          agentId: any(named: 'agentId'),
          filter: any(named: 'filter'),
          clientToken: any(named: 'clientToken'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).thenAnswer(
        (_) async => const Success<CadastroFilialPageResult, AppFailure>(
          CadastroFilialPageResult(
            items: <CadastroFilialRow>[
              CadastroFilialRow(
                codEmpresa: 1,
                codFilial: 2,
                nomeFilial: 'Filial',
              ),
            ],
            totalCount: 5,
          ),
        ),
      );

      const filter = CadastroFilialFilter(codEmpresa: 1, pageSize: 10);
      final result = await repository.loadPage(
        userId: 'user-1',
        filter: filter,
      );

      check(result.isSuccess()).isTrue();
      final page = result.getOrThrow();
      check(page.report.queryKey).equals(AgentQueryKey.cadastroFilial);
      check(
        page.report.mergedRows,
      ).has((rows) => rows.length, 'length').equals(1);
      check(page.totalCountByAgentId['agent-a']).equals(5);
      check(page.totalCount).equals(5);
      check(page.report.participants.single.sourceRowCount).equals(5);
      verify(
        () => loadCadastroFilial(
          userId: 'user-1',
          agentId: 'agent-a',
          filter: filter,
          clientToken: 'tok-a',
          bridgeTimeoutMs: 120000,
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).called(1);
    },
  );

  group('loadAll through the SQL page repository', () {
    late List<(int, int)> windows;

    setUp(() => windows = []);

    Future<CadastroFilialAcrossAgentsPageResult> loadCatalog(
      int total, {
      int Function(int start)? responseLimit,
    }) async {
      final agent = _MockAgentQueriesRepository();
      when(() => agent.executeSql(any())).thenAnswer((invocation) async {
        final request =
            invocation.positionalArguments.single as AgentSqlExecuteRequest;
        final start = request.namedParams['startRow']! as int;
        final end = request.namedParams['endRow']! as int;
        windows.add((start, end));
        final limit =
            responseLimit?.call(start) ?? request.executeOptions!.maxRows!;
        final last = math.min(total, math.min(end, start + limit - 1));
        final rows = <Map<String, dynamic>>[
          for (var i = start; i <= last; i++)
            {
              'TotalCount': total,
              'CodEmpresa': i <= 500 ? 1 : 2,
              'CodFilial': i <= 500 ? i : i - 500,
              'NomeFilial': 'Filial $i',
            },
          if (start > last) {'TotalCount': total},
        ];
        return Success(
          AgentSqlExecutionResult(rows: rows, rowCount: rows.length),
        );
      });
      final catalog = CadastroFilialAcrossAgentsRepositoryImpl(
        targetResolver: targetResolver,
        planBuilder: const AgentQueryPlanBuilder(),
        executor: executor,
        loadCadastroFilial: LoadCadastroFilialPageUseCase(
          CadastroFilialRepositoryImpl(agent),
        ),
      );
      final result = await catalog.loadAll(
        userId: 'user-1',
        filter: const CadastroFilialFilter(branchOptionsProjection: true),
        preResolvedResolution: AgentQueryTargetResolution(
          consideredApprovedTargets: [_target('agent-a')],
          missingClientTokenTargets: const [],
          consideredApprovedAgentCount: 1,
        ),
      );
      return result.getOrThrow();
    }

    test(
      'should fetch every branch when the catalog exceeds 500 rows',
      () async {
        final catalog = await loadCatalog(657);

        expect(windows, [(1, 500), (501, 1000)]);
        expect(catalog.totalCountByAgentId, {'agent-a': 657});
        expect(
          catalog.report.mergedRows.map((r) => (r.codEmpresa, r.codFilial)),
          [
            for (var i = 1; i <= 500; i++) (1, i),
            for (var i = 1; i <= 157; i++) (2, i),
          ],
        );
        expect(catalog.paginationStalledAgentIds, isEmpty);
      },
    );

    test('should stop after one request when the catalog is empty', () async {
      final catalog = await loadCatalog(0);

      expect(windows, [(1, 500)]);
      expect(catalog.report.mergedRows, isEmpty);
      expect(catalog.paginationStalledAgentIds, isEmpty);
    });

    test('should stop at the total when the last page is full', () async {
      final catalog = await loadCatalog(500);

      expect(windows, [(1, 500)]);
      expect(catalog.report.mergedRows, hasLength(500));
      expect(catalog.paginationStalledAgentIds, isEmpty);
    });

    test(
      'should resume at row 101 when the agent returns only 100 of 235 rows',
      () async {
        final catalog = await loadCatalog(235, responseLimit: (_) => 100);

        expect(windows, [(1, 500), (101, 200), (201, 300)]);
        expect(catalog.report.mergedRows.map((r) => r.codFilial), [
          for (var i = 1; i <= 235; i++) i,
        ]);
        expect(catalog.paginationStalledAgentIds, isEmpty);
      },
    );

    test(
      'should keep every branch when the page size shrinks mid-catalog',
      () async {
        final catalog = await loadCatalog(
          657,
          responseLimit: (start) => start == 1 ? 500 : 80,
        );

        expect(windows, [(1, 500), (501, 1000), (561, 640), (641, 720)]);
        expect(catalog.report.mergedRows.map((r) => r.nomeFilial), [
          for (var i = 1; i <= 657; i++) 'Filial $i',
        ]);
        expect(catalog.paginationStalledAgentIds, isEmpty);
      },
    );

    test('should flag an incomplete catalog when the per-agent page limit is reached', () async {
      final catalog = await loadCatalog(401, responseLimit: (_) => 1);

      expect(windows, hasLength(400));
      expect(catalog.paginationStalledAgentIds, {'agent-a'});
      expect(catalog.totalCount, 400);
    });

    test(
      'should flag a missing page when the total still promises rows',
      () async {
        final catalog = await loadCatalog(
          501,
          responseLimit: (start) => start == 1 ? 500 : 0,
        );

        expect(windows, [(1, 500), (501, 1000)]);
        expect(catalog.paginationStalledAgentIds, {'agent-a'});
        expect(catalog.totalCount, 500);
      },
    );
  });

  test(
    'loadAll paginates each planned target until all branch rows are loaded',
    () async {
      final targetWithToken = _target('agent-a', clientToken: 'tok-a');
      final resolution = AgentQueryTargetResolution(
        consideredApprovedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        consideredApprovedAgentCount: 1,
      );
      final plan = AgentQueryPlan(
        queryKey: AgentQueryKey.cadastroFilial,
        strategy: AgentQueryExecutionStrategy.mergeAll,
        consideredApprovedAgentCount: 1,
        plannedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        bridgeTimeoutMs: 120000,
      );

      when(
        () => targetResolver.resolve(
          userId: any(named: 'userId'),
          selectedAgentIds: any(named: 'selectedAgentIds'),
        ),
      ).thenAnswer(
        (_) async =>
            Success<AgentQueryTargetResolution, AppFailure>(resolution),
      );
      when(
        () => planBuilder.build(
          queryKey: any(named: 'queryKey'),
          strategy: any(named: 'strategy'),
          resolution: any(named: 'resolution'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          raceMaxSources: any(named: 'raceMaxSources'),
          orderPlannedTargetsOnlineFirst: any(
            named: 'orderPlannedTargetsOnlineFirst',
          ),
          dedupePlannedTargetsByAgentId: any(
            named: 'dedupePlannedTargetsByAgentId',
          ),
        ),
      ).thenReturn(Success<AgentQueryPlan, AppFailure>(plan));
      when(
        () => loadCadastroFilial(
          userId: any(named: 'userId'),
          agentId: any(named: 'agentId'),
          filter: any(named: 'filter'),
          clientToken: any(named: 'clientToken'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).thenAnswer((invocation) async {
        final filter =
            invocation.namedArguments[#filter] as CadastroFilialFilter;
        const totalCount = 150;
        final start = filter.offset + 1;
        final end = math.min(filter.offset + filter.pageSize, totalCount);
        return Success<CadastroFilialPageResult, AppFailure>(
          CadastroFilialPageResult(
            items: <CadastroFilialRow>[
              for (var i = start; i <= end; i++)
                CadastroFilialRow(
                  codEmpresa: 1,
                  codFilial: i,
                  nomeFilial: 'Filial $i',
                ),
            ],
            totalCount: totalCount,
          ),
        );
      });

      final result = await repository.loadAll(
        userId: 'user-1',
        filter: const CadastroFilialFilter(),
      );

      check(result.isSuccess()).isTrue();
      final page = result.getOrThrow();
      check(page.report.mergedRows)
          .has((rows) => rows.length, 'length')
          .equals(
            150,
          );
      check(page.totalCountByAgentId['agent-a']).equals(150);
      check(page.report.participants.single.sourceRowCount).equals(150);
      final captured = verify(
        () => loadCadastroFilial(
          userId: 'user-1',
          agentId: 'agent-a',
          filter: captureAny(named: 'filter'),
          clientToken: 'tok-a',
          bridgeTimeoutMs: 120000,
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).captured.cast<CadastroFilialFilter>();
      check(
        captured.map((filter) => filter.page).toList(),
      ).deepEquals(<int>[1]);
      check(captured.map((filter) => filter.pageSize).toSet()).deepEquals(
        <int>{CadastroFilialFilter.maxPageSize},
      );
    },
  );

  test(
    'loadAll stops when a repeated page adds no new branch rows',
    () async {
      final targetWithToken = _target('agent-a', clientToken: 'tok-a');
      final resolution = AgentQueryTargetResolution(
        consideredApprovedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        consideredApprovedAgentCount: 1,
      );
      final plan = AgentQueryPlan(
        queryKey: AgentQueryKey.cadastroFilial,
        strategy: AgentQueryExecutionStrategy.mergeAll,
        consideredApprovedAgentCount: 1,
        plannedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        bridgeTimeoutMs: 120000,
      );

      when(
        () => targetResolver.resolve(
          userId: any(named: 'userId'),
          selectedAgentIds: any(named: 'selectedAgentIds'),
        ),
      ).thenAnswer(
        (_) async =>
            Success<AgentQueryTargetResolution, AppFailure>(resolution),
      );
      when(
        () => planBuilder.build(
          queryKey: any(named: 'queryKey'),
          strategy: any(named: 'strategy'),
          resolution: any(named: 'resolution'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          raceMaxSources: any(named: 'raceMaxSources'),
          orderPlannedTargetsOnlineFirst: any(
            named: 'orderPlannedTargetsOnlineFirst',
          ),
          dedupePlannedTargetsByAgentId: any(
            named: 'dedupePlannedTargetsByAgentId',
          ),
        ),
      ).thenReturn(Success<AgentQueryPlan, AppFailure>(plan));
      when(
        () => loadCadastroFilial(
          userId: any(named: 'userId'),
          agentId: any(named: 'agentId'),
          filter: any(named: 'filter'),
          clientToken: any(named: 'clientToken'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).thenAnswer((invocation) async {
        const totalCount = 700;
        final rows = <CadastroFilialRow>[
          for (var i = 1; i <= CadastroFilialFilter.maxPageSize; i++)
            CadastroFilialRow(
              codEmpresa: 1,
              codFilial: i,
              nomeFilial: 'Filial $i',
            ),
        ];
        return Success<CadastroFilialPageResult, AppFailure>(
          CadastroFilialPageResult(
            items: rows,
            totalCount: totalCount,
          ),
        );
      });

      final result = await repository.loadAll(
        userId: 'user-1',
        filter: const CadastroFilialFilter(),
      );

      check(result.isSuccess()).isTrue();
      final page = result.getOrThrow();
      check(page.report.mergedRows)
          .has((rows) => rows.length, 'length')
          .equals(CadastroFilialFilter.maxPageSize);
      check(
            page.report.mergedRows.map((row) => row.codFilial).toSet(),
          )
          .has((it) => it.length, 'length')
          .equals(CadastroFilialFilter.maxPageSize);
      check(
        page.totalCountByAgentId['agent-a'],
      ).equals(CadastroFilialFilter.maxPageSize);
      check(page.report.participants.single.sourceRowCount).equals(
        CadastroFilialFilter.maxPageSize,
      );
      final captured = verify(
        () => loadCadastroFilial(
          userId: 'user-1',
          agentId: 'agent-a',
          filter: captureAny(named: 'filter'),
          clientToken: 'tok-a',
          bridgeTimeoutMs: 120000,
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).captured.cast<CadastroFilialFilter>();
      check(captured.map((filter) => filter.page).toList()).deepEquals(
        <int>[1, 2],
      );
    },
  );

  test(
    'loadAll keeps paginating when the next page overlaps but still adds new rows',
    () async {
      const expectedTotalCount = 600;
      final targetWithToken = _target('agent-a', clientToken: 'tok-a');
      final resolution = AgentQueryTargetResolution(
        consideredApprovedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        consideredApprovedAgentCount: 1,
      );
      final plan = AgentQueryPlan(
        queryKey: AgentQueryKey.cadastroFilial,
        strategy: AgentQueryExecutionStrategy.mergeAll,
        consideredApprovedAgentCount: 1,
        plannedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        bridgeTimeoutMs: 120000,
      );

      when(
        () => targetResolver.resolve(
          userId: any(named: 'userId'),
          selectedAgentIds: any(named: 'selectedAgentIds'),
        ),
      ).thenAnswer(
        (_) async =>
            Success<AgentQueryTargetResolution, AppFailure>(resolution),
      );
      when(
        () => planBuilder.build(
          queryKey: any(named: 'queryKey'),
          strategy: any(named: 'strategy'),
          resolution: any(named: 'resolution'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          raceMaxSources: any(named: 'raceMaxSources'),
          orderPlannedTargetsOnlineFirst: any(
            named: 'orderPlannedTargetsOnlineFirst',
          ),
          dedupePlannedTargetsByAgentId: any(
            named: 'dedupePlannedTargetsByAgentId',
          ),
        ),
      ).thenReturn(Success<AgentQueryPlan, AppFailure>(plan));
      when(
        () => loadCadastroFilial(
          userId: any(named: 'userId'),
          agentId: any(named: 'agentId'),
          filter: any(named: 'filter'),
          clientToken: any(named: 'clientToken'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).thenAnswer((invocation) async {
        final filter =
            invocation.namedArguments[#filter] as CadastroFilialFilter;
        const totalCount = expectedTotalCount;
        if (filter.page == 1) {
          return Success<CadastroFilialPageResult, AppFailure>(
            CadastroFilialPageResult(
              items: <CadastroFilialRow>[
                for (var i = 1; i <= CadastroFilialFilter.maxPageSize; i++)
                  CadastroFilialRow(
                    codEmpresa: 1,
                    codFilial: i,
                    nomeFilial: 'Filial $i',
                  ),
              ],
              totalCount: totalCount,
            ),
          );
        }
        return Success<CadastroFilialPageResult, AppFailure>(
          CadastroFilialPageResult(
            items: <CadastroFilialRow>[
              for (var i = 251; i <= totalCount; i++)
                CadastroFilialRow(
                  codEmpresa: 1,
                  codFilial: i,
                  nomeFilial: 'Filial $i',
                ),
            ],
            totalCount: totalCount,
          ),
        );
      });

      final result = await repository.loadAll(
        userId: 'user-1',
        filter: const CadastroFilialFilter(),
      );

      check(result.isSuccess()).isTrue();
      final page = result.getOrThrow();
      check(page.report.mergedRows)
          .has((rows) => rows.length, 'length')
          .equals(
            expectedTotalCount,
          );
      check(
        page.report.mergedRows.map((row) => row.codFilial).toSet(),
      ).has((it) => it.length, 'length').equals(expectedTotalCount);
      check(page.totalCountByAgentId['agent-a']).equals(expectedTotalCount);
      check(page.report.participants.single.sourceRowCount).equals(
        expectedTotalCount,
      );
      final captured = verify(
        () => loadCadastroFilial(
          userId: 'user-1',
          agentId: 'agent-a',
          filter: captureAny(named: 'filter'),
          clientToken: 'tok-a',
          bridgeTimeoutMs: 120000,
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).captured.cast<CadastroFilialFilter>();
      check(captured.map((filter) => filter.page).toList()).deepEquals(
        <int>[1, 2],
      );
    },
  );

  test(
    'debounces repeated pagination-stalled warnings for the same agent and scope',
    () async {
      final previousSink = AppLogger.sink;
      final previousLevel = AppLogger.minimumLevel;
      final sink = _RecordingAppLogSink();
      var now = DateTime(2026, 5, 19, 10);
      AppLogger.sink = sink;
      AppLogger.minimumLevel = Level.off;
      addTearDown(() {
        AppLogger.sink = previousSink;
        AppLogger.minimumLevel = previousLevel;
      });

      final targetWithToken = _target('agent-a', clientToken: 'tok-a');
      final resolution = AgentQueryTargetResolution(
        consideredApprovedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        consideredApprovedAgentCount: 1,
      );
      final plan = AgentQueryPlan(
        queryKey: AgentQueryKey.cadastroFilial,
        strategy: AgentQueryExecutionStrategy.mergeAll,
        consideredApprovedAgentCount: 1,
        plannedTargets: <AgentQueryTarget>[targetWithToken],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        bridgeTimeoutMs: 120000,
      );
      repository = CadastroFilialAcrossAgentsRepositoryImpl(
        targetResolver: targetResolver,
        planBuilder: planBuilder,
        executor: executor,
        loadCadastroFilial: loadCadastroFilial,
        now: () => now,
      );

      when(
        () => targetResolver.resolve(
          userId: any(named: 'userId'),
          selectedAgentIds: any(named: 'selectedAgentIds'),
        ),
      ).thenAnswer(
        (_) async =>
            Success<AgentQueryTargetResolution, AppFailure>(resolution),
      );
      when(
        () => planBuilder.build(
          queryKey: any(named: 'queryKey'),
          strategy: any(named: 'strategy'),
          resolution: any(named: 'resolution'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          raceMaxSources: any(named: 'raceMaxSources'),
          orderPlannedTargetsOnlineFirst: any(
            named: 'orderPlannedTargetsOnlineFirst',
          ),
          dedupePlannedTargetsByAgentId: any(
            named: 'dedupePlannedTargetsByAgentId',
          ),
        ),
      ).thenReturn(Success<AgentQueryPlan, AppFailure>(plan));
      when(
        () => loadCadastroFilial(
          userId: any(named: 'userId'),
          agentId: any(named: 'agentId'),
          filter: any(named: 'filter'),
          clientToken: any(named: 'clientToken'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
        ),
      ).thenAnswer((invocation) async {
        final filter =
            invocation.namedArguments[#filter] as CadastroFilialFilter;
        if (filter.page == 1) {
          return Success<CadastroFilialPageResult, AppFailure>(
            CadastroFilialPageResult(
              items: <CadastroFilialRow>[
                for (var i = 1; i <= CadastroFilialFilter.maxPageSize; i++)
                  CadastroFilialRow(
                    codEmpresa: 1,
                    codFilial: i,
                    nomeFilial: 'Filial $i',
                  ),
              ],
              totalCount: 700,
            ),
          );
        }
        return Success<CadastroFilialPageResult, AppFailure>(
          CadastroFilialPageResult(
            items: <CadastroFilialRow>[
              for (var i = 1; i <= CadastroFilialFilter.maxPageSize; i++)
                CadastroFilialRow(
                  codEmpresa: 1,
                  codFilial: i,
                  nomeFilial: 'Filial $i',
                ),
            ],
            totalCount: 700,
          ),
        );
      });

      await repository.loadAll(
        userId: 'user-1',
        filter: const CadastroFilialFilter(),
      );
      await repository.loadAll(
        userId: 'user-1',
        filter: const CadastroFilialFilter(),
      );

      check(
        sink.events
            .where(
              (event) =>
                  event.level == AppLogLevel.warning &&
                  event.message ==
                      'Cadastro filial pagination stalled without new rows',
            )
            .length,
      ).equals(1);

      now = now.add(const Duration(minutes: 16));
      await repository.loadAll(
        userId: 'user-1',
        filter: const CadastroFilialFilter(),
      );

      check(
        sink.events
            .where(
              (event) =>
                  event.level == AppLogLevel.warning &&
                  event.message ==
                      'Cadastro filial pagination stalled without new rows',
            )
            .length,
      ).equals(2);
    },
  );
}

AgentQueryTarget _target(String agentId, {String? clientToken = 'token'}) {
  return AgentQueryTarget(
    agentId: agentId,
    displayName: agentId,
    connectionStatus: AgentConnectionStatus.online,
    clientToken: clientToken,
  );
}

class _RecordingAppLogSink implements AppLogSink {
  final List<_RecordedLogEvent> events = <_RecordedLogEvent>[];

  @override
  void onLog({
    required AppLogLevel level,
    required String message,
    required Map<String, Object?> context,
    Object? error,
    StackTrace? stackTrace,
  }) {
    events.add(
      _RecordedLogEvent(level: level, message: message, context: context),
    );
  }
}

class _RecordedLogEvent {
  const _RecordedLogEvent({
    required this.level,
    required this.message,
    required this.context,
  });

  final AppLogLevel level;
  final String message;
  final Map<String, Object?> context;
}
