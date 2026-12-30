import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_plan_builder.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_resumo_parcelas_dia_semana_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_resumo_parcelas_mensal_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_resumo_produto_venda_lucratividade_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_resumo_total_diario_vendas_use_case.dart';
import 'package:colmeia/features/agent_queries/data/facts/hive_agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_dia_semana_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_dia_semana_usuario_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_mensal_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_produto_venda_lucratividade_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_total_diario_vendas_sql.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_parcelas_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_total_diario_vendas_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_execution_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_resolution.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_parcelas_mensal_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_total_diario_vendas_repository.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/features/overview/data/overview_batch_facts_persister.dart';
import 'package:colmeia/features/overview/data/overview_batch_loader.dart';
import 'package:colmeia/features/overview/data/overview_cached_facts_warmth_checker.dart';
import 'package:colmeia/features/overview/domain/entities/overview_progressive_snapshot.dart';
import 'package:colmeia/features/overview/domain/entities/overview_section_request.dart';
import 'package:colmeia/shared/filters/dashboard_filter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

import '../../agent_queries/data/facts/memory_agent_query_facts_store.dart';

class _MockDailyRepository extends Mock
    implements ResumoTotalDiarioVendasRepository {}

class _MockMonthlyRepository extends Mock
    implements ResumoParcelasMensalRepository {}

class _MockFactsStore extends Mock implements AgentQueryFactsStore {
  @override
  AgentQueryFactWriteGuard get writeGuard =>
      AgentQueryFactWriteGuard(0, (_, _) => true);
}

class _MockTargetResolver extends Mock implements AgentQueryTargetResolver {}

class _MockAgentQueriesRepository extends Mock
    implements AgentQueriesRepository {}

class _MockLoadDaily extends Mock
    implements LoadResumoTotalDiarioVendasUseCase {}

class _MockLoadMonthly extends Mock
    implements LoadResumoParcelasMensalUseCase {}

class _MockLoadWeekday extends Mock
    implements LoadResumoParcelasDiaSemanaUseCase {}

class _MockLoadLucratividade extends Mock
    implements LoadResumoProdutoVendaLucratividadeUseCase {}

void main() {
  late _MockTargetResolver targetResolver;
  late _MockAgentQueriesRepository agentQueriesRepository;
  late _MockLoadDaily loadDaily;
  late _MockLoadMonthly loadMonthly;
  late ResultDart<List<ResumoParcelasMensalRow>, AppFailure> monthlyResult;
  late _MockLoadWeekday loadWeekday;
  late _MockLoadLucratividade loadLucratividade;

  const target = AgentQueryTarget(
    agentId: 'agent-1',
    displayName: 'Agent 1',
    connectionStatus: AgentConnectionStatus.online,
    clientToken: 'token',
    hubConnectedFromApprovedCatalogRow: true,
  );

  setUpAll(() {
    registerFallbackValue(AgentQueryExecutionStrategy.mergeAll);
    registerFallbackValue(AgentQueryLoadPolicy.defaultLoad);
    registerFallbackValue(
      const AgentSqlExecuteBatchRequest(
        agentId: 'agent-fallback',
        commands: <AgentSqlExecuteBatchCommand>[
          AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
        ],
      ),
    );
    registerFallbackValue(<String>{'agent-fallback'});
    registerFallbackValue(
      ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026),
        dataVendaFim: DateTime(2026, 1, 31),
      ),
    );
    registerFallbackValue(
      ResumoParcelasMensalFilter(
        dataVendaInicio: DateTime(2026),
        dataVendaFim: DateTime(2026, 12, 31),
      ),
    );
    registerFallbackValue(
      ResumoParcelasDiaSemanaFilter(
        dataVendaInicio: DateTime(2026),
        dataVendaFim: DateTime(2026, 1, 31),
      ),
    );
    registerFallbackValue(
      ResumoProdutoVendaLucratividadeFilter(
        dataVendaInicio: DateTime(2026),
        dataVendaFim: DateTime(2026, 1, 31),
      ),
    );
  });

  setUp(() {
    targetResolver = _MockTargetResolver();
    agentQueriesRepository = _MockAgentQueriesRepository();
    loadDaily = _MockLoadDaily();
    loadMonthly = _MockLoadMonthly();
    loadWeekday = _MockLoadWeekday();
    loadLucratividade = _MockLoadLucratividade();

    when(
      () => targetResolver.resolve(
        userId: any(named: 'userId'),
        selectedAgentIds: any(named: 'selectedAgentIds'),
      ),
    ).thenAnswer(
      (_) async => const Success<AgentQueryTargetResolution, AppFailure>(
        AgentQueryTargetResolution(
          consideredApprovedTargets: <AgentQueryTarget>[target],
          missingClientTokenTargets: <AgentQueryTarget>[],
          consideredApprovedAgentCount: 1,
          selectedAgentIds: <String>{'agent-1'},
          hubPresenceOnlineAgentIdsSnapshot: <String>{'agent-1'},
        ),
      ),
    );

    when(
      () => loadDaily.call(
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
        cancelScope: any(named: 'cancelScope'),
        cachePolicy: any(named: 'cachePolicy'),
      ),
    ).thenAnswer(
      (_) async => const Success<List<ResumoTotalDiarioVendasRow>, AppFailure>(
        <ResumoTotalDiarioVendasRow>[],
      ),
    );
    monthlyResult = const Success([]);
    when(
      () => loadMonthly.call(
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
        cancelScope: any(named: 'cancelScope'),
        cachePolicy: any(named: 'cachePolicy'),
      ),
    ).thenAnswer((_) async => monthlyResult);
    when(
      () => loadWeekday.call(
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
        cancelScope: any(named: 'cancelScope'),
        cachePolicy: any(named: 'cachePolicy'),
      ),
    ).thenAnswer(
      (_) async => const Success<List<ResumoParcelasDiaSemanaRow>, AppFailure>(
        <ResumoParcelasDiaSemanaRow>[],
      ),
    );
    when(
      () => loadLucratividade.call(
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
        cancelScope: any(named: 'cancelScope'),
        cachePolicy: any(named: 'cachePolicy'),
      ),
    ).thenAnswer(
      (_) async =>
          const Success<List<ResumoProdutoVendaLucratividadeRow>, AppFailure>(
            <ResumoProdutoVendaLucratividadeRow>[],
          ),
    );
  });

  OverviewBatchLoader loaderWithCachedSections({
    OverviewCachedFactsWarmthChecker? warmthChecker,
  }) {
    return OverviewBatchLoader(
      targetResolver: targetResolver,
      planBuilder: const AgentQueryPlanBuilder(),
      agentQueriesRepository: agentQueriesRepository,
      factsWarmthChecker: warmthChecker,
      loadDaily: loadDaily,
      loadMonthly: loadMonthly,
      loadWeekday: loadWeekday,
      loadLucratividade: loadLucratividade,
    );
  }

  Future<OverviewBatchTargetResult> runDefaultLoad({
    required OverviewBatchLoader loader,
    OverviewSectionRequest sectionRequest = OverviewSectionRequest.full,
    bool mergeSqlBatchesPerTarget = false,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
    ResumoParcelasMensalFilter? monthlyFilter,
    DashboardFilter filter = const DashboardFilter(),
  }) async {
    final periodStart = DateTime(2026, 4);
    final periodEnd = DateTime(2026, 4, 15);
    final mensalFilter =
        monthlyFilter ??
        ResumoParcelasMensalFilter(
          dataVendaInicio: DateTime(2025, 4),
          dataVendaFim: periodEnd,
        );
    final dailyFilter = ResumoTotalDiarioVendasFilter(
      dataVendaInicio: periodStart,
      dataVendaFim: periodEnd,
    );

    final result = await loader
        .loadProgressively(
          sectionRequest: sectionRequest,
          userId: 'user-1',
          filter: filter,
          periodStart: periodStart,
          periodEnd: periodEnd,
          mensalFilter: mensalFilter,
          weekdayFilter: ResumoParcelasDiaSemanaFilter(
            dataVendaInicio: periodStart,
            dataVendaFim: periodEnd,
          ),
          dailyTotalFilter: dailyFilter,
          executionStrategy: AgentQueryExecutionStrategy.mergeAll,
          cachePolicy: cachePolicy,
          mergeSqlBatchesPerTarget: mergeSqlBatchesPerTarget,
        )
        .last;
    return result.getOrThrow().targetResults.single;
  }

  for (final merged in [false, true]) {
    test(
      'should read each warm period once and avoid rewriting it (merged: $merged)',
      () async {
        final memory = MemoryAppCacheStore();
        final store = HiveAgentQueryFactsStore(memory);
        DateTime clock() => DateTime(2026, 5);
        final persister = OverviewBatchFactsPersister(
          factsStore: store,
          clock: clock,
        );
        final monthlyFilter = ResumoParcelasMensalFilter(
          dataVendaInicio: DateTime(2026, 3),
          dataVendaFim: DateTime(2026, 3, 31),
        );
        await persister.persistRows(
          userId: 'user-1',
          agentId: 'agent-1',
          monthly: (
            filter: monthlyFilter,
            rows: const [
              ResumoParcelasMensalRow(
                codEmpresa: 1,
                codFilial: 1,
                ano: 2026,
                mes: 3,
                anoMes: '2026/03',
                qtdVendas: 5,
                valorParcela: 80,
              ),
            ],
          ),
        );
        await persister.persistRows(
          userId: 'user-1',
          agentId: 'agent-1',
          daily: (
            filter: ResumoTotalDiarioVendasFilter(
              dataVendaInicio: DateTime(2026, 4),
              dataVendaFim: DateTime(2026, 4, 15),
            ),
            rows: [
              for (var day = 1; day <= 15; day++)
                ResumoTotalDiarioVendasRow(
                  codEmpresa: 1,
                  codFilial: 1,
                  dataVenda: DateTime(2026, 4, day),
                  qtdVendas: day,
                  valorTotalDiarioVenda: 50,
                ),
            ],
          ),
        );
        final loader = OverviewBatchLoader(
          targetResolver: targetResolver,
          planBuilder: const AgentQueryPlanBuilder(),
          agentQueriesRepository: agentQueriesRepository,
          factsPersister: persister,
          factsWarmthChecker: OverviewCachedFactsWarmthChecker(
            factsStore: store,
            clock: clock,
          ),
          loadDaily: LoadResumoTotalDiarioVendasUseCase(
            CachingResumoTotalDiarioVendasRepositoryImpl(
              delegate: _MockDailyRepository(),
              factsStore: store,
              clock: clock,
            ),
          ),
          loadMonthly: LoadResumoParcelasMensalUseCase(
            CachingResumoParcelasMensalRepositoryImpl(
              delegate: _MockMonthlyRepository(),
              factsStore: store,
              clock: clock,
            ),
          ),
        );

        for (var attempt = 0; attempt < 2; attempt++) {
          memory.reads.clear();
          memory.writes.clear();
          final result = await runDefaultLoad(
            loader: loader,
            monthlyFilter: monthlyFilter,
            sectionRequest: const OverviewSectionRequest(
              runMainBatch: false,
              sectionBatchSections: {
                OverviewProgressiveSection.dailySales,
                OverviewProgressiveSection.monthlyParcels,
              },
            ),
            mergeSqlBatchesPerTarget: merged,
          );
          expect(result.hasAnyFailure, isFalse);
          expect(result.monthlyRows.single.qtdVendas, 5);
          expect(result.dailyRows.last.qtdVendas, 15);
          final reads = memory.reads.where((key) => !key.endsWith('__lru_v1'));
          expect(reads.toSet(), hasLength(16));
          expect(reads.length, 16);
          expect(memory.writes, isEmpty);
        }
        verifyZeroInteractions(agentQueriesRepository);
      },
    );
  }

  test(
    'Home should reuse monthly facts when daily facts are missing',
    () async {
      final store = _MockFactsStore();
      final reads = <String>[];
      when(
        () => store.readPayload(
          storageKey: any(named: 'storageKey'),
          expectedSchemaVersion: any(named: 'expectedSchemaVersion'),
        ),
      ).thenAnswer((call) async {
        final key = call.namedArguments[#storageKey] as String;
        reads.add(key);
        return key.contains(':monthlyParcels:') ? [1] : null;
      });
      final loader = loaderWithCachedSections(
        warmthChecker: OverviewCachedFactsWarmthChecker(
          factsStore: store,
          clock: () => DateTime(2026, 5),
        ),
      );
      when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer(
        (_) async => Success(
          _batchResult(
            commandCount: 1,
            rowsByIndex: {
              0: [_userRankingRow()],
            },
          ),
        ),
      );

      final result = await runDefaultLoad(
        loader: loader,
        sectionRequest: OverviewSectionRequest.home,
      );

      expect(reads, isNotEmpty);
      expect(reads, everyElement(contains(':monthlyParcels:')));
      expect(result.hasAnyFailure, isFalse);
      expect(result.userRankingRows.single.qtdVendas, 3);
      final request =
          verify(() => agentQueriesRepository.executeSqlBatch(captureAny()))
                  .captured
                  .single
              as AgentSqlExecuteBatchRequest;
      expect(request.commands, hasLength(1));
      verifyZeroInteractions(loadDaily);
      verify(
        () => loadMonthly.call(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: any(named: 'filter'),
          clientToken: any(named: 'clientToken'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: any(
            named: 'hubConnectedFromApprovedCatalogRow',
          ),
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      ).called(1);
    },
  );

  test('a ranking-only load should not probe daily or monthly facts', () async {
    final store = _MockFactsStore();
    when(
      () => store.readPayload(
        storageKey: any(named: 'storageKey'),
        expectedSchemaVersion: any(named: 'expectedSchemaVersion'),
      ),
    ).thenAnswer((_) async => null);
    when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer(
      (_) async => Success(
        _batchResult(
          commandCount: 1,
          rowsByIndex: {
            0: [_userRankingRow()],
          },
        ),
      ),
    );
    final result = await runDefaultLoad(
      loader: loaderWithCachedSections(
        warmthChecker: OverviewCachedFactsWarmthChecker(
          factsStore: store,
          clock: () => DateTime(2026, 5),
        ),
      ),
      sectionRequest: OverviewSectionRequest.forChartSection(
        OverviewProgressiveSection.userRanking,
      ),
    );

    expect(result.userRankingRows.single.qtdVendas, 3);
    verifyZeroInteractions(store);
  });

  test('a cold Home keeps its requested main and monthly commands', () async {
    final loader = loaderWithCachedSections(
      warmthChecker: OverviewCachedFactsWarmthChecker(
        factsStore: memoryAgentQueryFactsStore(),
        clock: () => DateTime(2026, 5),
      ),
    );
    when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer(
      (_) async => Success(
        _batchResult(
          commandCount: 2,
          rowsByIndex: {
            0: [_userRankingRow()],
            1: [
              {
                'CodEmpresa': 1,
                'CodFilial': 1,
                'Ano': 2026,
                'Mes': 4,
                'QtdVendas': 3,
                'ValorParcela': 90.0,
              },
            ],
          },
        ),
      ),
    );
    final result = await runDefaultLoad(
      loader: loader,
      sectionRequest: OverviewSectionRequest.home,
    );
    expect(result.hasAnyFailure, isFalse);
    expect(result.userRankingRows.single.qtdVendas, 3);
    expect(result.monthlyRows.single.qtdVendas, 3);
    final request =
        verify(() => agentQueriesRepository.executeSqlBatch(captureAny()))
                .captured
                .single
            as AgentSqlExecuteBatchRequest;
    expect(request.commands.length, 2);
    expect(request.commands.last.sql, ResumoParcelasMensalSql.query());
    verifyZeroInteractions(loadMonthly);
  });

  test('a failed scheduled daily request reports only its own error', () async {
    const failure = NetworkFailure(message: 'unavailable');
    when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer(
      (_) async => const Failure(failure),
    );
    final result = await runDefaultLoad(
      loader: loaderWithCachedSections(),
      cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      mergeSqlBatchesPerTarget: true,
      sectionRequest: OverviewSectionRequest.forChartSection(
        OverviewProgressiveSection.dailySales,
      ),
    );
    expect(result.dailyFailure, same(failure));
    expect(result.mainFailure, isNull);
    expect(result.userRankingFailure, isNull);
    expect(result.monthlyFailure, isNull);
    expect(result.weekdayFailure, isNull);
    expect(result.weekdayUserFailure, isNull);
    expect(result.lucratividadeFailure, isNull);
  });

  for (final merged in [false, true]) {
    for (final monthly in [false, true]) {
      test(
        'should fail only the out-of-period section (monthly: $monthly, merged: $merged)',
        () async {
          final memory = MemoryAppCacheStore();
          final loader = OverviewBatchLoader(
            targetResolver: targetResolver,
            planBuilder: const AgentQueryPlanBuilder(),
            agentQueriesRepository: agentQueriesRepository,
            factsPersister: OverviewBatchFactsPersister(
              factsStore: HiveAgentQueryFactsStore(memory),
              clock: () => DateTime(2026, 5),
            ),
          );
          final scope = <String, dynamic>{
            'CodEmpresa': 1,
            'CodFilial': 1,
            'QtdVendas': 1,
          };
          final month = {
            ...scope,
            'Ano': 2026,
            'Mes': 4,
            'ValorParcela': 50.0,
          };
          final day = {
            ...scope,
            'DataVenda': '2026-04-01',
            'ValorTotalDiarioVenda': 50.0,
          };
          when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer(
            (_) async => Success(
              _batchResult(
                commandCount: 2,
                rowsByIndex: {
                  0: [
                    month,
                    if (monthly) {...month, 'Ano': 2025},
                  ],
                  1: [
                    day,
                    if (!monthly) {...day, 'DataVenda': '2026-04-16'},
                  ],
                },
              ),
            ),
          );
          final result = await runDefaultLoad(
            loader: loader,
            cachePolicy: AgentQueryLoadPolicy.forceRefresh,
            mergeSqlBatchesPerTarget: merged,
            monthlyFilter: ResumoParcelasMensalFilter(
              dataVendaInicio: DateTime(2026, 4),
              dataVendaFim: DateTime(2026, 4, 30),
            ),
            sectionRequest: const OverviewSectionRequest(
              runMainBatch: false,
              sectionBatchSections: {
                OverviewProgressiveSection.dailySales,
                OverviewProgressiveSection.monthlyParcels,
              },
            ),
          );
          expect(
            monthly ? result.monthlyFailure : result.dailyFailure,
            isA<UnknownFailure>(),
          );
          expect(monthly ? result.dailyFailure : result.monthlyFailure, isNull);
          expect(monthly ? result.monthlyRows : result.dailyRows, isEmpty);
          expect(monthly ? result.dailyRows : result.monthlyRows, hasLength(1));
          final writes = memory.writes.where(
            (key) => !key.endsWith('__lru_v1'),
          );
          expect(
            writes.single,
            contains(monthly ? ':dailySales:' : ':monthlyParcels:'),
          );
        },
      );
    }
  }

  test('a scheduled daily chart maps slot zero only as daily sales', () async {
    when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer(
      (_) async => Success(
        _batchResult(
          commandCount: 1,
          rowsByIndex: {
            0: [
              {
                'CodEmpresa': 1,
                'CodFilial': 1,
                'DataVenda': '2026-04-03',
                'QtdVendas': 2,
                'ValorTotalDiarioVenda': 120.0,
              },
            ],
          },
        ),
      ),
    );
    final result = await runDefaultLoad(
      loader: loaderWithCachedSections(),
      cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      mergeSqlBatchesPerTarget: true,
      sectionRequest: OverviewSectionRequest.forChartSection(
        OverviewProgressiveSection.dailySales,
      ),
    );
    expect(result.hasAnyFailure, isFalse);
    expect(result.mainRows, isEmpty);
    expect(result.userRankingRows, isEmpty);
    expect(result.dailyRows.single.qtdVendas, 2);
    final request =
        verify(() => agentQueriesRepository.executeSqlBatch(captureAny()))
                .captured
                .single
            as AgentSqlExecuteBatchRequest;
    expect(request.commands.single.sql, ResumoTotalDiarioVendasSql.query);
    expect(request.skipTransportCache, isTrue);
  });

  for (final section in [
    OverviewProgressiveSection.userRanking,
    OverviewProgressiveSection.paymentMix,
  ]) {
    test('individual ${section.name} uses a single main command', () async {
      final payment = section == OverviewProgressiveSection.paymentMix;
      when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer(
        (_) async => Success(
          _batchResult(
            commandCount: 1,
            rowsByIndex: {
              0: [if (payment) _mainRow() else _userRankingRow()],
            },
          ),
        ),
      );
      final result = await runDefaultLoad(
        loader: loaderWithCachedSections(),
        cachePolicy: AgentQueryLoadPolicy.forceRefresh,
        mergeSqlBatchesPerTarget: true,
        sectionRequest: OverviewSectionRequest.forChartSection(section),
      );
      expect(result.hasAnyFailure, isFalse);
      expect(result.mainRows.length, payment ? 1 : 0);
      expect(result.userRankingRows.length, payment ? 0 : 1);
      final request =
          verify(() => agentQueriesRepository.executeSqlBatch(captureAny()))
                  .captured
                  .single
              as AgentSqlExecuteBatchRequest;
      expect(request.commands.single.executionOrder, 0);
    });
  }

  for (final merged in [false, true]) {
    test('cached monthly chart skips SQL entirely (merged: $merged)', () async {
      monthlyResult = const Success([
        ResumoParcelasMensalRow(
          codEmpresa: 1,
          codFilial: 1,
          ano: 2026,
          mes: 4,
          anoMes: '2026/04',
          qtdVendas: 8,
          valorParcela: 320,
        ),
      ]);
      final result = await runDefaultLoad(
        loader: loaderWithCachedSections(),
        mergeSqlBatchesPerTarget: merged,
        sectionRequest: OverviewSectionRequest.forChartSection(
          OverviewProgressiveSection.monthlyParcels,
        ),
      );
      expect(result.monthlyRows.single.qtdVendas, 8);
      expect(result.hasAnyFailure, isFalse);
      verifyNever(() => agentQueriesRepository.executeSqlBatch(any()));
      verifyZeroInteractions(loadDaily);
      verifyZeroInteractions(loadWeekday);
      verifyZeroInteractions(loadLucratividade);
    });
  }

  test(
    'warm Home keeps the main result and reports only the real cached failure',
    () async {
      const failure = UnknownFailure(message: 'monthly failed');
      monthlyResult = const Failure(failure);
      when(() => agentQueriesRepository.executeSqlBatch(any()))
          .thenAnswer((call) async {
            final request =
                call.positionalArguments.single as AgentSqlExecuteBatchRequest;
            if (request.commands.isEmpty) {
              return const Failure(ValidationFailure(message: 'empty batch'));
            }
            return Success(
              _batchResult(
                commandCount: 1,
                rowsByIndex: {
                  0: [_userRankingRow()],
                },
              ),
            );
          });
      final result = await runDefaultLoad(
        loader: loaderWithCachedSections(),
        sectionRequest: OverviewSectionRequest.home,
      );
      expect(result.userRankingRows.single.qtdVendas, 3);
      expect(result.monthlyFailure, same(failure));
      expect(result.weekdayUserFailure, isNull);
      verify(() => agentQueriesRepository.executeSqlBatch(any())).called(1);
    },
  );

  test(
    'section batch includes daily and monthly SQL without cached use cases',
    () async {
      when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer((
        invocation,
      ) async {
        final request =
            invocation.positionalArguments.single
                as AgentSqlExecuteBatchRequest;
        if (request.commands.length == 2) {
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: 2,
              rowsByIndex: <int, List<Map<String, dynamic>>>{
                0: <Map<String, dynamic>>[_mainRow()],
                1: <Map<String, dynamic>>[_userRankingRow()],
              },
            ),
          );
        }
        return Success<AgentSqlBatchExecutionResult, AppFailure>(
          _batchResult(commandCount: request.commands.length),
        );
      });

      final loader = OverviewBatchLoader(
        targetResolver: targetResolver,
        planBuilder: const AgentQueryPlanBuilder(),
        agentQueriesRepository: agentQueriesRepository,
      );

      await runDefaultLoad(loader: loader);

      final batchRequests = verify(
        () => agentQueriesRepository.executeSqlBatch(captureAny()),
      ).captured.cast<AgentSqlExecuteBatchRequest>();
      expect(batchRequests.length, greaterThanOrEqualTo(2));
      final sectionRequest = batchRequests.firstWhere(
        (request) => request.commands.length >= 5,
      );
      final sqlBodies = sectionRequest.commands
          .map((command) => command.sql)
          .join('\n');
      expect(sqlBodies.contains(ResumoTotalDiarioVendasSql.query), isTrue);
      expect(
        sqlBodies.contains(
          ResumoParcelasMensalSql.query(),
        ),
        isTrue,
      );
    },
  );

  test(
    'section batch omits cached daily monthly weekday lucratividade SQL',
    () async {
      when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer((
        invocation,
      ) async {
        final request =
            invocation.positionalArguments.single
                as AgentSqlExecuteBatchRequest;
        if (request.commands.length == 2) {
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: 2,
              rowsByIndex: <int, List<Map<String, dynamic>>>{
                0: <Map<String, dynamic>>[_mainRow()],
                1: <Map<String, dynamic>>[_userRankingRow()],
              },
            ),
          );
        }
        return Success<AgentSqlBatchExecutionResult, AppFailure>(
          _batchResult(commandCount: request.commands.length),
        );
      });

      await runDefaultLoad(loader: loaderWithCachedSections());

      final batchRequests = verify(
        () => agentQueriesRepository.executeSqlBatch(captureAny()),
      ).captured.cast<AgentSqlExecuteBatchRequest>();
      expect(batchRequests.length, 2);
      final sectionRequest = batchRequests.last;
      expect(sectionRequest.commands.length, 1);
      expect(
        sectionRequest.commands.single.sql,
        ResumoParcelasDiaSemanaUsuarioSql.query(),
      );
      verify(
        () => loadDaily.call(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: any(named: 'filter'),
          clientToken: 'token',
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: true,
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      ).called(1);
      verify(
        () => loadWeekday.call(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: any(named: 'filter'),
          clientToken: 'token',
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: true,
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      ).called(1);
    },
  );

  test(
    'mergeSqlBatchesPerTarget omits cached sections and loads them via use cases',
    () async {
      when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer((
        invocation,
      ) async {
        final request =
            invocation.positionalArguments.single
                as AgentSqlExecuteBatchRequest;
        return Success<AgentSqlBatchExecutionResult, AppFailure>(
          _batchResult(
            commandCount: request.commands.length,
            rowsByIndex: request.commands.length >= 2
                ? <int, List<Map<String, dynamic>>>{
                    0: <Map<String, dynamic>>[_mainRow()],
                    1: <Map<String, dynamic>>[_userRankingRow()],
                  }
                : const <int, List<Map<String, dynamic>>>{},
          ),
        );
      });

      await runDefaultLoad(
        loader: loaderWithCachedSections(),
        mergeSqlBatchesPerTarget: true,
      );

      final batchRequests = verify(
        () => agentQueriesRepository.executeSqlBatch(captureAny()),
      ).captured.cast<AgentSqlExecuteBatchRequest>();
      expect(batchRequests.length, 1);
      expect(batchRequests.single.commands.length, 3);
      final mergedSqlBodies = batchRequests.single.commands
          .map((command) => command.sql)
          .join('\n');
      expect(
        mergedSqlBodies.contains(ResumoParcelasDiaSemanaUsuarioSql.query()),
        isTrue,
      );
      expect(
        mergedSqlBodies.contains(ResumoTotalDiarioVendasSql.query),
        isFalse,
      );
      expect(
        mergedSqlBodies.contains(ResumoParcelasMensalSql.query()),
        isFalse,
      );
      expect(
        mergedSqlBodies.contains(ResumoParcelasDiaSemanaSql.query()),
        isFalse,
      );
      expect(
        mergedSqlBodies.contains(ResumoProdutoVendaLucratividadeSql.query),
        isFalse,
      );
      verify(
        () => loadDaily.call(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: any(named: 'filter'),
          clientToken: 'token',
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: true,
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      ).called(1);
      verify(
        () => loadMonthly.call(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: any(named: 'filter'),
          clientToken: 'token',
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: true,
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      ).called(1);
      verify(
        () => loadWeekday.call(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: any(named: 'filter'),
          clientToken: 'token',
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: true,
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      ).called(1);
      verify(
        () => loadLucratividade.call(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: any(named: 'filter'),
          clientToken: 'token',
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          hubPresenceOnlineAgentIdsSnapshot: any(
            named: 'hubPresenceOnlineAgentIdsSnapshot',
          ),
          hubConnectedFromApprovedCatalogRow: true,
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      ).called(1);
    },
  );

  test(
    'phasedBatchPerTarget with merge yields main batch before section batch',
    () async {
      when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer((
        invocation,
      ) async {
        final request =
            invocation.positionalArguments.single
                as AgentSqlExecuteBatchRequest;
        if (request.commands.length == 2) {
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: 2,
              rowsByIndex: <int, List<Map<String, dynamic>>>{
                0: <Map<String, dynamic>>[_mainRow()],
                1: <Map<String, dynamic>>[_userRankingRow()],
              },
            ),
          );
        }
        return Success<AgentSqlBatchExecutionResult, AppFailure>(
          _batchResult(commandCount: request.commands.length),
        );
      });

      final loader = loaderWithCachedSections();
      final periodStart = DateTime(2026, 4);
      final periodEnd = DateTime(2026, 4, 15);
      final snapshots = await loader
          .loadProgressively(
            userId: 'user-1',
            filter: const DashboardFilter(),
            periodStart: periodStart,
            periodEnd: periodEnd,
            mensalFilter: ResumoParcelasMensalFilter(
              dataVendaInicio: DateTime(2025, 4),
              dataVendaFim: periodEnd,
            ),
            weekdayFilter: ResumoParcelasDiaSemanaFilter(
              dataVendaInicio: periodStart,
              dataVendaFim: periodEnd,
            ),
            dailyTotalFilter: ResumoTotalDiarioVendasFilter(
              dataVendaInicio: periodStart,
              dataVendaFim: periodEnd,
            ),
            executionStrategy: AgentQueryExecutionStrategy.mergeAll,
            mergeSqlBatchesPerTarget: true,
            phasedBatchPerTarget: true,
          )
          .toList();

      expect(snapshots.length, 2);
      expect(snapshots.first.getOrThrow().isFinal, isFalse);
      expect(snapshots.last.getOrThrow().isFinal, isTrue);

      final batchRequests = verify(
        () => agentQueriesRepository.executeSqlBatch(captureAny()),
      ).captured.cast<AgentSqlExecuteBatchRequest>();
      expect(batchRequests.length, 2);
      expect(batchRequests.first.commands.length, 2);
      expect(batchRequests.last.commands.length, 1);
      expect(
        batchRequests.last.commands.single.sql,
        ResumoParcelasDiaSemanaUsuarioSql.query(),
      );
    },
  );

  test(
    'forceRefresh includes daily monthly weekday lucratividade in section batch',
    () async {
      when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer((
        invocation,
      ) async {
        final request =
            invocation.positionalArguments.single
                as AgentSqlExecuteBatchRequest;
        if (request.commands.length == 2) {
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: 2,
              rowsByIndex: <int, List<Map<String, dynamic>>>{
                0: <Map<String, dynamic>>[_mainRow()],
                1: <Map<String, dynamic>>[_userRankingRow()],
              },
            ),
          );
        }
        return Success<AgentSqlBatchExecutionResult, AppFailure>(
          _batchResult(commandCount: request.commands.length),
        );
      });

      await runDefaultLoad(
        loader: loaderWithCachedSections(),
        cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      );

      final batchRequests = verify(
        () => agentQueriesRepository.executeSqlBatch(captureAny()),
      ).captured.cast<AgentSqlExecuteBatchRequest>();
      final sectionRequest = batchRequests.last;
      final sqlBodies = sectionRequest.commands
          .map((command) => command.sql)
          .join('\n');
      expect(sqlBodies.contains(ResumoTotalDiarioVendasSql.query), isTrue);
      expect(
        sqlBodies.contains(ResumoParcelasMensalSql.query()),
        isTrue,
      );
      expect(
        sqlBodies.contains(ResumoParcelasDiaSemanaSql.query()),
        isTrue,
      );
      expect(
        sqlBodies.contains(ResumoProdutoVendaLucratividadeSql.query),
        isTrue,
      );
      verifyNever(
        () => loadDaily.call(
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
          cancelScope: any(named: 'cancelScope'),
          cachePolicy: any(named: 'cachePolicy'),
        ),
      );
    },
  );

  test('forceRefresh sets skipTransportCache on batch requests', () async {
    when(() => agentQueriesRepository.executeSqlBatch(any())).thenAnswer((
      invocation,
    ) async {
      final request =
          invocation.positionalArguments.single as AgentSqlExecuteBatchRequest;
      if (request.commands.length == 2) {
        return Success<AgentSqlBatchExecutionResult, AppFailure>(
          _batchResult(
            commandCount: 2,
            rowsByIndex: <int, List<Map<String, dynamic>>>{
              0: <Map<String, dynamic>>[_mainRow()],
              1: <Map<String, dynamic>>[_userRankingRow()],
            },
          ),
        );
      }
      return Success<AgentSqlBatchExecutionResult, AppFailure>(
        _batchResult(commandCount: request.commands.length),
      );
    });

    final loader = OverviewBatchLoader(
      targetResolver: targetResolver,
      planBuilder: const AgentQueryPlanBuilder(),
      agentQueriesRepository: agentQueriesRepository,
    );

    await runDefaultLoad(
      loader: loader,
      cachePolicy: AgentQueryLoadPolicy.forceRefresh,
    );

    final batchRequests = verify(
      () => agentQueriesRepository.executeSqlBatch(captureAny()),
    ).captured.cast<AgentSqlExecuteBatchRequest>();
    expect(batchRequests, isNotEmpty);
    expect(
      batchRequests.every((request) => request.skipTransportCache),
      isTrue,
    );
  });
}

AgentSqlBatchExecutionResult _batchResult({
  required int commandCount,
  Map<int, List<Map<String, dynamic>>> rowsByIndex =
      const <int, List<Map<String, dynamic>>>{},
}) {
  return AgentSqlBatchExecutionResult(
    totalCommands: commandCount,
    successfulCommands: commandCount,
    failedCommands: 0,
    items: List<AgentSqlBatchExecutionItem>.generate(
      commandCount,
      (index) => AgentSqlBatchExecutionItem(
        index: index,
        ok: true,
        rows: rowsByIndex[index] ?? const <Map<String, dynamic>>[],
        rowCount: rowsByIndex[index]?.length ?? 0,
      ),
    ),
  );
}

Map<String, dynamic> _mainRow() {
  return <String, dynamic>{
    'CodEmpresa': 1,
    'CodFilial': 1,
    'NomeUsuario': 'Caixa',
    'AnoDataVenda': 2026,
    'MesDataVenda': 4,
    'AnoMesDataVenda': '2026/04',
    'CodFormaPagamento': 'PIX',
    'DescricaoFormaPagamento': 'Pix',
    'QtdVendas': 2,
    'ValorParcela': 100.0,
  };
}

Map<String, dynamic> _userRankingRow() {
  return <String, dynamic>{
    'CodEmpresa': 1,
    'CodFilial': 1,
    'NomeUsuario': 'Caixa',
    'QtdVendas': 3,
    'ValorParcela': 90.0,
  };
}
