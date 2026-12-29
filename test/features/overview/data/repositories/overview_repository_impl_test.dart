import 'dart:async';

import 'package:checks/checks.dart';
import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/config/env_keys.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_plan_builder.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_parcelas_mensal_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_diario_vendas_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_execution_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_resolution.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/features/overview/data/overview_batch_facts_persister.dart';
import 'package:colmeia/features/overview/data/overview_batch_loader.dart';
import 'package:colmeia/features/overview/data/overview_repository_support.dart';
import 'package:colmeia/features/overview/data/repositories/overview_repository_impl.dart';
import 'package:colmeia/features/overview/domain/entities/overview_agent_query_failure_detail.dart';
import 'package:colmeia/features/overview/domain/entities/overview_section_request.dart';
import 'package:colmeia/features/overview/domain/repositories/overview_repository.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

import '../../../agent_queries/data/facts/memory_agent_query_facts_store.dart';

class _MockAgentQueryTargetResolver extends Mock
    implements AgentQueryTargetResolver {}

class _MockAgentQueriesRepository extends Mock
    implements AgentQueriesRepository {}

void main() {
  late _MockAgentQueryTargetResolver batchTargetResolver;
  late _MockAgentQueriesRepository batchAgentQueriesRepository;
  final fixedNow = DateTime(2026, 4, 8);

  setUpAll(() {
    registerFallbackValue(AgentQueryExecutionStrategy.mergeAll);
    registerFallbackValue(
      const AgentSqlExecuteBatchRequest(
        agentId: 'agent-fallback',
        commands: <AgentSqlExecuteBatchCommand>[
          AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
        ],
      ),
    );
    registerFallbackValue(<String>{'agent-fallback'});
    registerFallbackValue(AgentQueryLoadPolicy.defaultLoad);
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
  });

  setUp(() {
    batchTargetResolver = _MockAgentQueryTargetResolver();
    batchAgentQueriesRepository = _MockAgentQueriesRepository();
  });

  OverviewRepositoryImpl makeRepository({AgentQueryFactsStore? factsStore}) {
    return OverviewRepositoryImpl(
      batchLoader: OverviewBatchLoader(
        targetResolver: batchTargetResolver,
        factsPersister: factsStore == null
            ? null
            : OverviewBatchFactsPersister(
                factsStore: factsStore,
                clock: () => fixedNow,
              ),
        planBuilder: const AgentQueryPlanBuilder(),
        agentQueriesRepository: batchAgentQueriesRepository,
        maxParallelReadOnlyBatchItems:
            AppEnvironment.agentSqlOverviewBatchMaxParallelReadOnlyItems,
      ),
      factsStore: factsStore,
      now: () => fixedNow,
    );
  }

  void stubSuccessfulBatches({Set<int> sectionFailedIndexes = const <int>{}}) {
    when(
      () => batchAgentQueriesRepository.executeSqlBatch(any()),
    ).thenAnswer((invocation) async {
      final request =
          invocation.positionalArguments.single as AgentSqlExecuteBatchRequest;
      return Success<AgentSqlBatchExecutionResult, AppFailure>(
        _batchResult(
          commandCount: request.commands.length,
          rowsByIndex: request.commands.length >= 2
              ? <int, List<Map<String, dynamic>>>{
                  0: <Map<String, dynamic>>[_mainBatchRow()],
                  1: <Map<String, dynamic>>[_userRankingBatchRow()],
                }
              : const <int, List<Map<String, dynamic>>>{},
          failedIndexes: request.commands.length == 2
              ? const <int>{}
              : _overviewSectionFailedIndexesInBatch(
                  request,
                  sectionFailedIndexes,
                ),
        ),
      );
    });
  }

  test(
    'the rolling overview covers the last 30 local dates across clock changes',
    () {
      for (final end in [DateTime(2018, 11, 6), DateTime(2019, 2, 18)]) {
        final period = buildOverviewPeriod(
          const DashboardFilter(),
          now: () => end,
        );
        expect(period.start, DateTime(end.year, end.month, end.day - 29));
        expect(period.end, end);
      }
    },
  );

  group('overview financial completeness', () {
    void resolveTargets(int count) {
      final targets = [
        for (var i = 1; i <= count; i++)
          AgentQueryTarget(
            agentId: 'agent-$i',
            displayName: 'Agent $i',
            connectionStatus: AgentConnectionStatus.online,
            clientToken: 'token-$i',
            hubConnectedFromApprovedCatalogRow: true,
          ),
      ];
      when(
        () => batchTargetResolver.resolve(
          userId: any(named: 'userId'),
          selectedAgentIds: any(named: 'selectedAgentIds'),
        ),
      ).thenAnswer(
        (_) async => Success(
          AgentQueryTargetResolution(
            consideredApprovedTargets: targets,
            missingClientTokenTargets: const [],
            consideredApprovedAgentCount: count,
            selectedAgentIds: targets.map((target) => target.agentId).toSet(),
            hubPresenceOnlineAgentIdsSnapshot: targets
                .map((target) => target.agentId)
                .toSet(),
          ),
        ),
      );
    }

    test(
      'home returns the failed per-user item instead of zero KPIs',
      () async {
        resolveTargets(1);
        when(() => batchAgentQueriesRepository.executeSqlBatch(any()))
            .thenAnswer(
              (_) async =>
                  Success(_batchResult(commandCount: 1, failedIndexes: {0})),
            );
        final snapshots = await makeRepository()
            .loadOverviewProgressively(
              userId: 'u',
              sectionRequest: OverviewSectionRequest.home,
            )
            .toList();
        expect(snapshots.single.exceptionOrNull(), isA<RpcFailure>());
        verify(() => batchAgentQueriesRepository.executeSqlBatch(any()))
            .called(1);
      },
    );

    const monthly = ResumoParcelasMensalCacheStrategy();
    String monthKey({
      String agent = 'agent-1',
      String month = '2026-03',
      int? seller,
    }) => monthly.storageKey(
      userId: 'u',
      agentId: agent,
      bucketId: month,
      rangeFilter: ResumoParcelasMensalFilter(
        dataVendaInicio: DateTime(2026, 3),
        dataVendaFim: DateTime(2026, 3, 31),
        codVendedor: seller,
      ),
    );
    final dayKey = const ResumoTotalDiarioVendasCacheStrategy().storageKey(
      userId: 'u',
      agentId: 'agent-1',
      bucketId: '2026-04-07',
      rangeFilter: ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 4),
        dataVendaFim: fixedNow,
      ),
    );

    Future<AgentQueryFactsStore> seedFacts(Iterable<String> keys) async {
      final facts = memoryAgentQueryFactsStore();
      await facts.writePayloads([
        for (final key in keys)
          (storageKey: key, payload: [1], schemaVersion: 3),
      ]);
      return facts;
    }

    AgentSqlBatchExecutionResult homeBatch() => _batchResult(
      commandCount: 2,
      rowsByIndex: {
        1: [
          {
            'CodEmpresa': 1,
            'CodFilial': 1,
            'Ano': 2026,
            'Mes': 3,
            'QtdVendas': 1,
            'ValorParcela': 75.0,
          },
        ],
      },
    );

    test('Home refresh replaces only requested closed monthly facts', () async {
      resolveTargets(1);
      final untouched = [
        dayKey,
        monthKey(agent: 'agent-2'),
        monthKey(seller: 5),
        monthKey(month: '2025-04'),
        monthKey(month: '2026-04'),
      ];
      final empty = monthKey(month: '2026-02');
      final facts = await seedFacts([...untouched, monthKey(), empty]);
      when(() => batchAgentQueriesRepository.executeSqlBatch(any())).thenAnswer(
        (_) async => Success(homeBatch()),
      );

      final result = await makeRepository(factsStore: facts).loadOverview(
        userId: 'u',
        sectionRequest: OverviewSectionRequest.home,
        policy: OverviewLoadPolicy.forceRefresh,
      );

      expect(result.isSuccess(), isTrue);
      for (final key in untouched) {
        expect(await facts.readPayload(storageKey: key), [1], reason: key);
      }
      expect(await facts.readPayload(storageKey: empty), isNull);
      final bytes = await facts.readPayload(
        storageKey: monthKey(),
        expectedSchemaVersion: monthly.schemaVersion,
      );
      expect(monthly.decodePayload(bytes!).single.valorParcela, 75);
      final request =
          verify(
                () => batchAgentQueriesRepository.executeSqlBatch(captureAny()),
              ).captured.single
              as AgentSqlExecuteBatchRequest;
      expect(request.skipTransportCache, isTrue);
      expect(request.commands, hasLength(2));
    });

    test(
      'Home SQL finishing after direct invalidation cannot restore facts',
      () async {
        resolveTargets(1);
        final facts = await seedFacts([monthKey()]);
        final started = Completer<void>();
        final release = Completer<void>();
        when(() => batchAgentQueriesRepository.executeSqlBatch(any()))
            .thenAnswer(
              (_) async {
                started.complete();
                await release.future;
                return Success(homeBatch());
              },
            );
        final pending = makeRepository(factsStore: facts).loadOverview(
          userId: 'u',
          sectionRequest: OverviewSectionRequest.home,
          policy: OverviewLoadPolicy.forceRefresh,
        );
        await started.future;
        await facts.removeMatchingFactKind(
          userId: 'u',
          factKind: AgentQueryFactKind.monthlyParcels,
        );
        release.complete();
        expect((await pending).isSuccess(), isTrue);
        expect(await facts.readPayload(storageKey: monthKey()), isNull);
      },
    );

    for (final progressive in [false, true]) {
      test(
        'refresh preserves failed monthly section and removes empty daily facts (progressive: $progressive)',
        () async {
          resolveTargets(1);
          final facts = await seedFacts([monthKey(), dayKey]);
          stubSuccessfulBatches(sectionFailedIndexes: {0});
          final repo = makeRepository(factsStore: facts);
          final overview = progressive
              ? (await repo
                        .loadOverviewProgressively(
                          userId: 'u',
                          policy: OverviewLoadPolicy.forceRefresh,
                        )
                        .last)
                    .getOrThrow()
                    .overview
              : (await repo.loadOverview(
                  userId: 'u',
                  policy: OverviewLoadPolicy.forceRefresh,
                )).getOrThrow();
          expect(overview.monthlyParcelTrendLoadFailed, isTrue);
          expect(await facts.readPayload(storageKey: monthKey()), [1]);
          expect(await facts.readPayload(storageKey: dayKey), isNull);
        },
      );
    }

    test('default load keeps existing facts on an empty response', () async {
      resolveTargets(1);
      final facts = await seedFacts([monthKey(), dayKey]);
      stubSuccessfulBatches();
      final result = await makeRepository(factsStore: facts)
          .loadOverview(userId: 'u');
      expect(result.isSuccess(), isTrue);
      expect(await facts.readPayload(storageKey: monthKey()), [1]);
      expect(await facts.readPayload(storageKey: dayKey), [1]);
    });

    test('a successful empty home report still means zero sales', () async {
      resolveTargets(1);
      when(() => batchAgentQueriesRepository.executeSqlBatch(any())).thenAnswer(
        (_) async => Success(_batchResult(commandCount: 1)),
      );
      final result = await makeRepository()
          .loadOverviewProgressively(
            userId: 'u',
            sectionRequest: OverviewSectionRequest.home,
          )
          .last;
      final overview = result.getOrThrow().overview;
      expect(overview.kpis.totalAmount, 0);
      expect(overview.hasPartialAgentQueryFailure, isFalse);
    });

    for (final home in [true, false]) {
      test(
        '${home ? 'home' : 'merged dashboard'} excludes failed agents '
        'from rankings when successful agents have no sales',
        () async {
          resolveTargets(2);
          when(
            () => batchAgentQueriesRepository.executeSqlBatch(any()),
          ).thenAnswer((call) async {
            final request =
                call.positionalArguments.single as AgentSqlExecuteBatchRequest;
            final failed = request.agentId == 'agent-2';
            final userIndex = home ? 0 : 1;
            return Success(
              _batchResult(
                commandCount: request.commands.length,
                rowsByIndex: {
                  if (failed && !home) 0: [_mainBatchRow()],
                },
                failedIndexes: {if (failed) userIndex},
              ),
            );
          });
          final repo = makeRepository();
          final overview = home
              ? (await repo
                        .loadOverviewProgressively(
                          userId: 'u',
                          sectionRequest: OverviewSectionRequest.home,
                        )
                        .last)
                    .getOrThrow()
                    .overview
              : (await repo.loadOverview(userId: 'u')).getOrThrow();

          expect(overview.kpis.totalAmount, 0);
          expect(overview.agentRankings.map((rank) => rank.agentId), [
            'agent-1',
          ]);
          expect(overview.agentIdsExcludedFromQueryFailure, ['agent-2']);
          expect(
            overview.partialQueryFailureDetails.single.source,
            OverviewAgentQueryFailureSource.userResumo,
          );
        },
      );
    }

    test('partial user failures exclude only the failed agent and identify the source', () async {
      resolveTargets(2);
      when(() => batchAgentQueriesRepository.executeSqlBatch(any()))
          .thenAnswer((call) async {
            final request =
                call.positionalArguments.single as AgentSqlExecuteBatchRequest;
            return Success(
              _batchResult(
                commandCount: request.commands.length,
                rowsByIndex: {
                  0: [_mainBatchRow()],
                  1: [_userRankingBatchRow()],
                },
                failedIndexes: request.agentId == 'agent-2' ? {1} : {},
              ),
            );
          });
      final result = await makeRepository().loadOverview(userId: 'u');
      final overview = result.getOrThrow();
      expect(overview.kpis.totalAmount, 100);
      expect(overview.kpis.totalSalesCount, 1);
      expect(overview.hasPartialAgentQueryFailure, isTrue);
      expect(overview.agentIdsExcludedFromQueryFailure, ['agent-2']);
      expect(
        overview.partialQueryFailureDetails.single.source,
        OverviewAgentQueryFailureSource.userResumo,
      );
    });

    test(
      'merged dashboard rejects a capped user item even with valid payments',
      () async {
        resolveTargets(1);
        when(
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((call) async {
          final request =
              call.positionalArguments.single as AgentSqlExecuteBatchRequest;
          return Success(
            _batchResult(
              commandCount: request.commands.length,
              rowsByIndex: {
                0: [_mainBatchRow()],
                1: List.filled(
                  AgentQueriesBoundedResultMaxRows.resumoParcelaPorUsuario,
                  _userRankingBatchRow(),
                ),
              },
            ),
          );
        });
        final result = await makeRepository().loadOverview(userId: 'u');
        expect(result.exceptionOrNull(), isA<UnknownFailure>());
      },
    );

    test(
      'an incomplete daily slot fails the chart without replacing valid KPIs',
      () async {
        resolveTargets(1);
        when(
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((call) async {
          final request =
              call.positionalArguments.single as AgentSqlExecuteBatchRequest;
          final daily = _overviewDailyCommandIndexInBatch(request);
          final batch = _batchResult(
            commandCount: request.commands.length,
            rowsByIndex: {
              0: [_mainBatchRow()],
              1: [_userRankingBatchRow()],
            },
          );
          batch.items[daily] = AgentSqlBatchExecutionItem(
            index: daily,
            ok: true,
            rowCount: 2,
            rows: [
              {
                'CodEmpresa': 1,
                'CodFilial': 1,
                'DataVenda': '2026-04-07',
                'QtdVendas': 1,
                'ValorTotalDiarioVenda': 10.0,
              },
            ],
          );
          return Success(batch);
        });
        final overview = (await makeRepository().loadOverview(userId: 'u'))
            .getOrThrow();
        expect(overview.dailySalesTrendLoadFailed, isTrue);
        expect(overview.dailySalesTrend, isEmpty);
        expect(overview.kpis.totalAmount, 100);
      },
    );
  });

  group('OverviewRepositoryImpl', () {
    test(
      'batch load resolves targets once and emits phased snapshots with merge flag',
      () async {
        dotenv.loadFromString(
          envString: '${EnvKeys.agentSqlOverviewMergeSqlBatchesPerTarget}=true',
        );
        addTearDown(() {
          dotenv.loadFromString(
            envString:
                '${EnvKeys.agentSqlOverviewMergeSqlBatchesPerTarget}=false',
          );
        });

        const target = AgentQueryTarget(
          agentId: 'agent-1',
          displayName: 'Agent 1',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-1',
          hubConnectedFromApprovedCatalogRow: true,
        );
        when(
          () => batchTargetResolver.resolve(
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
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((invocation) async {
          final request =
              invocation.positionalArguments.single
                  as AgentSqlExecuteBatchRequest;
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: request.commands.length,
              rowsByIndex: request.commands.length >= 2
                  ? <int, List<Map<String, dynamic>>>{
                      0: <Map<String, dynamic>>[_mainBatchRow()],
                      1: <Map<String, dynamic>>[_userRankingBatchRow()],
                    }
                  : const <int, List<Map<String, dynamic>>>{},
            ),
          );
        });

        final repository = makeRepository();
        final snapshots = await repository
            .loadOverviewProgressively(
              userId: 'user-1',
              filter: const DashboardFilter(
                selectedAgentIds: <String>{'agent-1'},
              ),
            )
            .toList();

        check(snapshots.length).equals(2);
        final summarySnapshot = snapshots.first.getOrThrow();
        check(summarySnapshot.isFinal).isFalse();
        check(summarySnapshot.completedSections.length).equals(4);
        final finalSnapshot = snapshots.last.getOrThrow();
        check(finalSnapshot.isFinal).isTrue();
        check(finalSnapshot.pendingSections).isEmpty();
        check(finalSnapshot.completedSections.length).equals(9);

        verify(
          () => batchTargetResolver.resolve(
            userId: 'user-1',
            selectedAgentIds: const <String>{'agent-1'},
          ),
        ).called(1);
        final capturedRequests = verify(
          () => batchAgentQueriesRepository.executeSqlBatch(captureAny()),
        ).captured.cast<AgentSqlExecuteBatchRequest>().toList(growable: false);
        check(capturedRequests.length).equals(2);
        check(capturedRequests[0].agentId).equals('agent-1');
        check(capturedRequests[0].clientToken).equals('token-1');
        check(capturedRequests[0].commands.length).equals(2);
        check(capturedRequests[1].commands.length).equals(5);
        check(capturedRequests[0].useRelay).isTrue();
        check(
          capturedRequests[0].options?.maxParallelReadOnlyBatchItems,
        ).equals(4);
      },
    );

    test(
      'batch load emits phased snapshots when merge flag is disabled',
      () async {
        const target = AgentQueryTarget(
          agentId: 'agent-1',
          displayName: 'Agent 1',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-1',
          hubConnectedFromApprovedCatalogRow: true,
        );
        when(
          () => batchTargetResolver.resolve(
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
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((invocation) async {
          final request =
              invocation.positionalArguments.single
                  as AgentSqlExecuteBatchRequest;
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: request.commands.length,
              rowsByIndex: request.commands.length == 2
                  ? <int, List<Map<String, dynamic>>>{
                      0: <Map<String, dynamic>>[_mainBatchRow()],
                      1: <Map<String, dynamic>>[_userRankingBatchRow()],
                    }
                  : const <int, List<Map<String, dynamic>>>{},
            ),
          );
        });

        final repository = makeRepository();
        final snapshots = await repository
            .loadOverviewProgressively(
              userId: 'user-1',
              filter: const DashboardFilter(
                selectedAgentIds: <String>{'agent-1'},
              ),
            )
            .toList();

        check(snapshots.length).equals(2);
        final summarySnapshot = snapshots.first.getOrThrow();
        check(summarySnapshot.isFinal).isFalse();
        check(summarySnapshot.completedSections.length).equals(4);
        final finalSnapshot = snapshots.last.getOrThrow();
        check(finalSnapshot.isFinal).isTrue();
        check(finalSnapshot.pendingSections).isEmpty();
        check(finalSnapshot.completedSections.length).equals(9);

        final capturedRequests = verify(
          () => batchAgentQueriesRepository.executeSqlBatch(captureAny()),
        ).captured.cast<AgentSqlExecuteBatchRequest>().toList(growable: false);
        check(capturedRequests.length).equals(2);
        check(capturedRequests[0].commands.length).equals(2);
        check(capturedRequests[1].commands.length).equals(5);
      },
    );

    test(
      'batch load marks only a secondary section when its item fails',
      () async {
        const target = AgentQueryTarget(
          agentId: 'agent-1',
          displayName: 'Agent 1',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-1',
          hubConnectedFromApprovedCatalogRow: true,
        );
        when(
          () => batchTargetResolver.resolve(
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
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((invocation) async {
          final request =
              invocation.positionalArguments.single
                  as AgentSqlExecuteBatchRequest;
          if (request.commands.length == 2) {
            return Success<AgentSqlBatchExecutionResult, AppFailure>(
              _batchResult(
                commandCount: 2,
                rowsByIndex: <int, List<Map<String, dynamic>>>{
                  0: <Map<String, dynamic>>[_mainBatchRow()],
                  1: <Map<String, dynamic>>[_userRankingBatchRow()],
                },
              ),
            );
          }
          final monthlyIndex = request.commands.length >= 7 ? 2 : 0;
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: request.commands.length,
              rowsByIndex: <int, List<Map<String, dynamic>>>{
                0: <Map<String, dynamic>>[_mainBatchRow()],
                1: <Map<String, dynamic>>[_userRankingBatchRow()],
              },
              failedIndexes: <int>{monthlyIndex},
            ),
          );
        });

        final repository = makeRepository();
        final result = await repository.loadOverview(
          userId: 'user-1',
          filter: const DashboardFilter(
            selectedAgentIds: <String>{'agent-1'},
          ),
        );

        check(result.isSuccess()).isTrue();
        final overview = result.getOrThrow();
        check(overview.kpis.totalSalesCount).equals(1);
        check(overview.monthlyParcelTrendLoadFailed).isTrue();
        check(overview.weekdaySalesTrendLoadFailed).isFalse();
        check(overview.dailySalesTrendLoadFailed).isFalse();
      },
    );

    test(
      'batch load fails when the main resumo fails for every agent',
      () async {
        const target = AgentQueryTarget(
          agentId: 'agent-1',
          displayName: 'Agent 1',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-1',
          hubConnectedFromApprovedCatalogRow: true,
        );
        when(
          () => batchTargetResolver.resolve(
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
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((invocation) async {
          final request =
              invocation.positionalArguments.single
                  as AgentSqlExecuteBatchRequest;
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: request.commands.length,
              failedIndexes: const <int>{0},
            ),
          );
        });

        final repository = makeRepository();
        final snapshots = await repository
            .loadOverviewProgressively(
              userId: 'user-1',
              filter: const DashboardFilter(
                selectedAgentIds: <String>{'agent-1'},
              ),
            )
            .toList();

        check(snapshots.length).equals(1);
        check(snapshots.single.isError()).isTrue();
        check(snapshots.single.exceptionOrNull()).isA<RpcFailure>();
      },
    );

    test(
      'batch load omits monthly lucratividade for multiple selected agents',
      () async {
        const first = AgentQueryTarget(
          agentId: 'agent-1',
          displayName: 'Agent 1',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-1',
          hubConnectedFromApprovedCatalogRow: true,
        );
        const second = AgentQueryTarget(
          agentId: 'agent-2',
          displayName: 'Agent 2',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-2',
          hubConnectedFromApprovedCatalogRow: true,
        );
        when(
          () => batchTargetResolver.resolve(
            userId: any(named: 'userId'),
            selectedAgentIds: any(named: 'selectedAgentIds'),
          ),
        ).thenAnswer(
          (_) async => const Success<AgentQueryTargetResolution, AppFailure>(
            AgentQueryTargetResolution(
              consideredApprovedTargets: <AgentQueryTarget>[first, second],
              missingClientTokenTargets: <AgentQueryTarget>[],
              consideredApprovedAgentCount: 2,
              selectedAgentIds: <String>{'agent-1', 'agent-2'},
              hubPresenceOnlineAgentIdsSnapshot: <String>{'agent-1', 'agent-2'},
            ),
          ),
        );
        when(
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((invocation) async {
          final request =
              invocation.positionalArguments.single
                  as AgentSqlExecuteBatchRequest;
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: request.commands.length,
              rowsByIndex: request.commands.length == 2
                  ? <int, List<Map<String, dynamic>>>{
                      0: <Map<String, dynamic>>[_mainBatchRow()],
                      1: <Map<String, dynamic>>[_userRankingBatchRow()],
                    }
                  : const <int, List<Map<String, dynamic>>>{},
            ),
          );
        });

        final repository = makeRepository();
        final result = await repository.loadOverview(
          userId: 'user-1',
          filter: const DashboardFilter(
            selectedAgentIds: <String>{'agent-1', 'agent-2'},
          ),
        );

        check(result.isSuccess()).isTrue();
        final captured = verify(
          () => batchAgentQueriesRepository.executeSqlBatch(captureAny()),
        ).captured;
        check(captured.length).equals(2);
        final requests = captured.cast<AgentSqlExecuteBatchRequest>().toList(
          growable: false,
        );
        for (final request in requests) {
          check(request.commands.length).equals(7);
        }
      },
    );

    test(
      'section batch daily item failure marks daily trend load failed',
      () async {
        const target = AgentQueryTarget(
          agentId: 'agent-1',
          displayName: 'Agent 1',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-1',
          hubConnectedFromApprovedCatalogRow: true,
        );
        when(
          () => batchTargetResolver.resolve(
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
        stubSuccessfulBatches(sectionFailedIndexes: const <int>{2});

        final repository = makeRepository();
        final result = await repository.loadOverview(
          userId: 'user-1',
          filter: const DashboardFilter(
            selectedAgentIds: <String>{'agent-1'},
          ),
        );

        final overview = result.getOrThrow();
        check(overview.dailySalesTrendLoadFailed).isTrue();
        check(overview.dailySalesTrend).isEmpty();
      },
    );

    test(
      'partial section daily failure surfaces detail and keeps successful agent data',
      () async {
        const first = AgentQueryTarget(
          agentId: 'agent-1',
          displayName: 'Agent 1',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-1',
          hubConnectedFromApprovedCatalogRow: true,
        );
        const second = AgentQueryTarget(
          agentId: 'agent-2',
          displayName: 'Agent 2',
          connectionStatus: AgentConnectionStatus.online,
          clientToken: 'token-2',
          hubConnectedFromApprovedCatalogRow: true,
        );
        when(
          () => batchTargetResolver.resolve(
            userId: any(named: 'userId'),
            selectedAgentIds: any(named: 'selectedAgentIds'),
          ),
        ).thenAnswer(
          (_) async => const Success<AgentQueryTargetResolution, AppFailure>(
            AgentQueryTargetResolution(
              consideredApprovedTargets: <AgentQueryTarget>[first, second],
              missingClientTokenTargets: <AgentQueryTarget>[],
              consideredApprovedAgentCount: 2,
              selectedAgentIds: <String>{'agent-1', 'agent-2'},
              hubPresenceOnlineAgentIdsSnapshot: <String>{'agent-1', 'agent-2'},
            ),
          ),
        );
        when(
          () => batchAgentQueriesRepository.executeSqlBatch(any()),
        ).thenAnswer((invocation) async {
          final request =
              invocation.positionalArguments.single
                  as AgentSqlExecuteBatchRequest;
          if (request.commands.length == 2) {
            return Success<AgentSqlBatchExecutionResult, AppFailure>(
              _batchResult(
                commandCount: 2,
                rowsByIndex: <int, List<Map<String, dynamic>>>{
                  0: <Map<String, dynamic>>[_mainBatchRow()],
                  1: <Map<String, dynamic>>[_userRankingBatchRow()],
                },
              ),
            );
          }
          final dailyIndex = _overviewDailyCommandIndexInBatch(request);
          final failedIndexes = request.agentId == 'agent-2'
              ? <int>{dailyIndex}
              : const <int>{};
          final rowsByIndex = <int, List<Map<String, dynamic>>>{
            0: <Map<String, dynamic>>[_mainBatchRow()],
            1: <Map<String, dynamic>>[_userRankingBatchRow()],
            if (request.agentId == 'agent-1')
              dailyIndex: <Map<String, dynamic>>[
                <String, dynamic>{
                  'CodEmpresa': 1,
                  'CodFilial': 1,
                  'DataVenda': '2026-04-07',
                  'QtdVendas': 3,
                  'ValorTotalDiarioVenda': 300.0,
                },
              ],
          };
          return Success<AgentSqlBatchExecutionResult, AppFailure>(
            _batchResult(
              commandCount: request.commands.length,
              rowsByIndex: rowsByIndex,
              failedIndexes: failedIndexes,
            ),
          );
        });

        final repository = makeRepository();
        final result = await repository.loadOverview(
          userId: 'user-1',
          filter: const DashboardFilter(
            selectedAgentIds: <String>{'agent-1', 'agent-2'},
          ),
        );

        final overview = result.getOrThrow();
        check(overview.dailySalesTrendLoadFailed).isFalse();
        check(
          overview.partialQueryFailureDetails.any(
            (detail) =>
                detail.source == OverviewAgentQueryFailureSource.dailyTrend &&
                detail.agentId == 'agent-2',
          ),
        ).isTrue();
        check(overview.dailySalesTrend).isNotEmpty();
      },
    );
  });
}

const int _overviewMainBatchCommandCount = 2;

Set<int> _overviewSectionFailedIndexesInBatch(
  AgentSqlExecuteBatchRequest request,
  Set<int> sectionFailedIndexes,
) {
  if (request.commands.length < _overviewMainBatchCommandCount + 5) {
    return sectionFailedIndexes;
  }
  return sectionFailedIndexes
      .map((index) => index + _overviewMainBatchCommandCount)
      .toSet();
}

int _overviewDailyCommandIndexInBatch(AgentSqlExecuteBatchRequest request) {
  if (request.commands.length >= _overviewMainBatchCommandCount + 5) {
    return _overviewMainBatchCommandCount + 2;
  }
  return 2;
}

AgentSqlBatchExecutionResult _batchResult({
  required int commandCount,
  Map<int, List<Map<String, dynamic>>> rowsByIndex =
      const <int, List<Map<String, dynamic>>>{},
  Set<int> failedIndexes = const <int>{},
}) {
  return AgentSqlBatchExecutionResult(
    totalCommands: commandCount,
    successfulCommands: commandCount - failedIndexes.length,
    failedCommands: failedIndexes.length,
    items: List<AgentSqlBatchExecutionItem>.generate(
      commandCount,
      (index) => AgentSqlBatchExecutionItem(
        index: index,
        ok: !failedIndexes.contains(index),
        rows: rowsByIndex[index] ?? const <Map<String, dynamic>>[],
        rowCount: rowsByIndex[index]?.length ?? 0,
        error: failedIndexes.contains(index) ? 'batch item failed' : null,
      ),
    ),
  );
}

Map<String, dynamic> _mainBatchRow() {
  return <String, dynamic>{
    'CodEmpresa': 1,
    'CodFilial': 1,
    'NomeUsuario': 'Caixa',
    'AnoDataVenda': 2026,
    'MesDataVenda': 4,
    'AnoMesDataVenda': '2026/04',
    'CodFormaPagamento': 'PIX',
    'DescricaoFormaPagamento': 'Pix',
    'QtdVendas': 1,
    'ValorParcela': 100.0,
  };
}

Map<String, dynamic> _userRankingBatchRow() {
  return <String, dynamic>{
    'CodEmpresa': 1,
    'CodFilial': 1,
    'NomeUsuario': 'Caixa',
    'QtdVendas': 1,
    'ValorParcela': 100.0,
  };
}
