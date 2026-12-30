import 'dart:async';
import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/di/injector_agent_queries.dart';
import 'package:colmeia/core/di/injector_cache_refresh.dart';
import 'package:colmeia/core/di/injector_cache_refresh_reports.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/pwa/pwa_platform.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_repository_chain_factory.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_request_key.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/margem_produto_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/notas_entrada_itens_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/notas_entrada_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/notas_entrada_resumo_fornecedor_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/ranking_produtos_faturamento_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_produto_venda_lucratividade_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_produto_venda_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/cache_refresh_lock_native.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/catalog_cache_refresh_presence.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/local_cache_refresh_schedule_repository.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/scheduled_query_snapshots.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/scheduled_report_refresh_executor.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_key_prefix.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/notas_entrada_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/margem_produto_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/notas_entrada_itens_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/notas_entrada_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/notas_entrada_resumo_fornecedor_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/ranking_produtos_faturamento_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_produto_venda_lucratividade_mensal_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_produto_venda_repository.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_report.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_schedule.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agent.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_approved_agent_probe_outcome.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:colmeia/features/client_agents/domain/repositories/client_agents_repository.dart';
import 'package:colmeia/features/pwa/application/pwa_package_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

import '../facts/memory_agent_query_facts_store.dart';

class _Tokens implements AgentClientTokenReader {
  @override
  Future<Map<String, String>> readMany({
    required String userId,
    required Iterable<String> agentIds,
  }) async => {for (final agent in agentIds) agent: 'token'};
}

class Queries extends Mock implements AgentQueriesRepository {}

class Store extends Mock implements CacheRefreshScheduleRepository {}

class Presence extends Mock implements CacheRefreshPresence {}

class _ApprovedAgents extends Mock implements ClientAgentsRepository {}

class _Platform extends Mock implements PwaPlatform {}

class _Packages extends Mock implements PwaPackageService {}

class _Agent extends Mock implements ClientAgent {}

void main() {
  const request = AgentSqlExecuteRequest(
    agentId: 'agent',
    requestingUserId: 'user',
    sql: 'SELECT value FROM report',
  );
  const response = AgentSqlExecutionResult(
    rows: [
      {'value': 12},
    ],
    rowCount: 1,
  );
  setUpAll(() {
    registerFallbackValue(request);
    registerFallbackValue(
      const AgentSqlExecuteBatchRequest(
        agentId: 'agent',
        commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
      ),
    );
  });
  late Queries queries;
  late Store store;
  late Presence presence;
  late ScheduledQuerySnapshots repository;
  late CacheRefreshSchedule schedule;
  setUp(() {
    queries = Queries();
    store = Store();
    presence = Presence();
    repository = ScheduledQuerySnapshots(queries, store, presence, () => true);
    schedule = CacheRefreshSchedule(
      id: 'job',
      userId: 'user',
      agentId: 'agent',
      reportId: 'report',
    );
    when(() => store.queryIndexRevision(any())).thenAnswer((_) async => null);
    when(() => store.list(any())).thenAnswer((_) async => []);
    when(
      () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer((_) async => const Success(response));
    when(() => presence.reconcile('user', 'agent'))
        .thenAnswer((_) async => RefreshAgentAvailability.online);
  });
  test(
    'registered SQL and batch deadlines cover the scheduled index lookup',
    () {
      dotenv.loadFromString(envString: 'USE_FAKE_BACKEND=true');
      addTearDown(dotenv.clean);
      final getIt = GetIt.asNewInstance();
      addTearDown(getIt.reset);
      final platform = _Platform();
      when(() => platform.online).thenReturn(true);
      getIt
        ..registerSingleton<CacheRefreshScheduleRepository>(store)
        ..registerSingleton<CacheRefreshPresence>(presence)
        ..registerSingleton<PwaPlatform>(platform)
        ..registerSingleton<ClientAgentsRepository>(_ApprovedAgents());
      registerInjectorAgentQueries(getIt);
      final sql = getIt<AgentQueriesRepository>();

      fakeAsync((time) {
        final blocked = Completer<String?>();
        when(() => store.queryIndexRevision('user'))
            .thenAnswer((_) => blocked.future);
        final failures = <AppFailure?>[];
        unawaited(
          sql
              .executeSql(request.copyWith(totalTimeoutMs: 1000))
              .then<void>((value) => failures.add(value.exceptionOrNull())),
        );
        unawaited(
          sql
              .executeSqlBatch(
                const AgentSqlExecuteBatchRequest(
                  agentId: 'agent',
                  requestingUserId: 'user',
                  totalTimeoutMs: 1000,
                  commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
                ),
              )
              .then<void>((value) => failures.add(value.exceptionOrNull())),
        );
        time.elapse(const Duration(seconds: 1));
        expect(failures, hasLength(2));
        for (final failure in failures) {
          expect(failure?.context['deadlineExceeded'], isTrue);
        }
        blocked.complete(null);
        time.flushMicrotasks();
        verifyNever(() => store.list('user'));
        final cache = getIt<AgentQueriesRepositoryChain>().cachingRepository;
        expect(cache.cacheMisses, 0);
        expect(cache.batchCacheMisses, 0);
        expect(time.nonPeriodicTimerCount, 0);
      });
    },
  );

  test(
    'capture forces transport refresh and propagates cancellation',
    () async {
      final scope = AgentQueriesCancelScope();
      final capture = ScheduledQueryCapture(cancelScope: scope);
      await capture.run(() => repository.executeSql(request));
      final call =
          verify(() => queries.executeSql(captureAny(), cancelScope: scope))
                  .captured
                  .single
              as AgentSqlExecuteRequest;
      expect(call.skipTransportCache, isTrue);
      expect(capture.queries, hasLength(1));
      expect(capture.queries.toString(), isNot(contains('SELECT')));
    },
  );
  test('inconsistent row counts reject complete publication', () async {
    when(
      () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer(
      (_) async =>
          const Success(AgentSqlExecutionResult(rows: [], rowCount: 10)),
    );
    final executor = RegisteredReportRefreshExecutor(
      [const CacheRefreshReport('report', 'Report')],
      {
        'report': (s, p, c) async {
          (await repository.executeSql(request)).getOrThrow();
        },
      },
    );
    await expectLater(
      executor.execute(
        schedule,
        schedule.resolvePeriod(DateTime.now()),
        AgentQueriesCancelScope(),
      ),
      throwsA(isA<NetworkFailure>()),
    );
  });
  test('a failed item prevents publishing a scheduled batch even with a successful RPC', () async {
    const batch = AgentSqlExecuteBatchRequest(
      agentId: 'agent',
      commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
    );
    when(
      () => queries.executeSqlBatch(
        any(),
        cancelScope: any(named: 'cancelScope'),
      ),
    ).thenAnswer(
      (_) async => const Success(
        AgentSqlBatchExecutionResult(
          items: [
            AgentSqlBatchExecutionItem(
              index: 0,
              ok: false,
              rows: [],
              rowCount: 0,
            ),
          ],
          totalCommands: 1,
          successfulCommands: 0,
          failedCommands: 1,
        ),
      ),
    );
    final capture = ScheduledQueryCapture();
    final result = await capture.run(() => repository.executeSqlBatch(batch));
    expect(result.getOrThrow().items.single.ok, isFalse);
    expect(capture.incomplete, isTrue);
    expect(capture.queries, isEmpty);
  });

  for (final suppliers in [false, true]) {
    final reportId = suppliers ? 'purchaseSuppliers' : 'purchaseNotes';
    test(
      'publishes a full 50-row page for $reportId without changing the SQL window',
      () async {
        final rows = List.generate(
          50,
          (i) => <String, dynamic>{
            'TotalCount': 120,
            'TotalValorCompra': 1200.0,
            'CodEmpresa': 1,
            'CodFilial': 1,
            'NomeFilial': 'Matriz',
            'CodFornecedor': i + 1,
            'NomeFornecedor': 'Fornecedor',
            'ValorTotalCompra': 10.0,
            if (suppliers) ...{
              'QtdNotas': 1,
              'TicketMedio': 10.0,
            } else ...{
              'CompraId': i + 1,
              'CodTipoOperacaoCompra': 2,
              'DescricaoTipoOperacaoCompra': 'Compra',
              'NumeroDocumento': '100',
              'DataEmissao': '2026-02-01',
              'DataEntrada': '2026-02-02',
              'DataLancamento': '2026-02-03',
            },
          },
        );
        when(
          () =>
              queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
        ).thenAnswer((call) async {
          final request =
              call.positionalArguments.single as AgentSqlExecuteRequest;
          expect(request.namedParams['startRow'], 51);
          expect(request.namedParams['endRow'], 100);
          expect(request.skipTransportCache, isTrue);
          return Success(
            AgentSqlExecutionResult(rows: rows, rowCount: rows.length),
          );
        });
        final executor = RegisteredReportRefreshExecutor(
          [CacheRefreshReport(reportId, 'Purchases')],
          {
            reportId: (s, period, scope) async {
              final filter = NotasEntradaFilter(page: 2);
              if (suppliers) {
                final page =
                    await NotasEntradaResumoFornecedorRepositoryImpl(repository)
                        .loadPage(
                          userId: s.userId,
                          agentId: s.agentId,
                          filter: filter,
                          cancelScope: scope,
                        );
                expect(page.getOrThrow().items, hasLength(50));
              } else {
                final page = await NotasEntradaRepositoryImpl(repository)
                    .loadPage(
                      userId: s.userId,
                      agentId: s.agentId,
                      filter: filter,
                      cancelScope: scope,
                    );
                expect(page.getOrThrow().items, hasLength(50));
              }
            },
          },
        );
        final job = CacheRefreshSchedule(
          id: 'purchases',
          userId: 'user',
          agentId: 'agent',
          reportId: reportId,
        );
        final result = await executor.execute(
          job,
          job.resolvePeriod(DateTime.now()),
          AgentQueriesCancelScope(),
        );
        final snapshot = (result['queries'] as Map).values.single as Map;
        expect(snapshot['rowCount'], 50);
        expect(snapshot['rows'], hasLength(50));
      },
    );
  }

  for (final report in [
    'purchaseNotes',
    'purchaseSuppliers',
    'purchaseItems',
    'productSales',
    'productMargin',
    'monthlyProfit',
    'productRevenueRanking',
  ]) {
    test(
      'should reuse scheduled $report after authorization even with the transport cache disabled',
      () async {
        final getIt = GetIt.asNewInstance();
        addTearDown(getIt.reset);
        getIt
          ..registerSingleton<AgentClientTokenReader>(_Tokens())
          ..registerSingleton<MargemProdutoRepository>(
            MargemProdutoRepositoryImpl(repository),
          )
          ..registerSingleton<ResumoProdutoVendaRepository>(
            ResumoProdutoVendaRepositoryImpl(repository),
          )
          ..registerSingleton<ResumoProdutoVendaLucratividadeMensalRepository>(
            ResumoProdutoVendaLucratividadeMensalRepositoryImpl(repository),
          )
          ..registerSingleton<RankingProdutosFaturamentoRepository>(
            RankingProdutosFaturamentoRepositoryImpl(repository),
          )
          ..registerSingleton<NotasEntradaRepository>(
            NotasEntradaRepositoryImpl(repository),
          )
          ..registerSingleton<NotasEntradaResumoFornecedorRepository>(
            NotasEntradaResumoFornecedorRepositoryImpl(repository),
          )
          ..registerSingleton<NotasEntradaItensRepository>(
            NotasEntradaItensRepositoryImpl(repository),
          );
        final executor = createReportRefreshExecutor(getIt);
        final job = CacheRefreshSchedule(
          id: 'job',
          userId: 'user',
          agentId: 'agent',
          reportId: report,
          filters: {if (report == 'purchaseItems') 'compraId': 413},
        );
        final now = DateTime.now();
        final period = job.resolvePeriod(now);
        final rows = <Map<String, dynamic>>[
          if (report == 'monthlyProfit')
            {
              'CodEmpresa': 1,
              'CodFilial': 1,
              'Ano': 2026,
              'Mes': 7,
              'AnoMes': '2026/07',
              'QtdVendas': 10,
              'QtdItensVendido': 10,
              'ValorTotalCustoMedio': 100,
              'CustoReposicao': 80,
              'PontoEquilibrio': 0,
              'ValorTotalItem': 200,
            }
          else if (report == 'productRevenueRanking')
            {
              'CodEmpresa': 1,
              'CodFilial': 1,
              'CodProduto': 100,
              'NomeProduto': 'Produto A',
              'CodUnidadeMedida': 'UN',
              'CodGrupoProduto': 10,
              'NomeGrupoProduto': 'Grupo',
              'ValorVenda': 50.5,
              'Posicao': 1,
              'Percentual': 100.0,
            }
          else if (report == 'purchaseNotes' || report == 'purchaseSuppliers')
            {'TotalCount': 0, 'TotalValorCompra': 0}
          else if (report == 'productSales' || report == 'productMargin')
            {'TotalCount': 0},
        ];
        when(
          () =>
              queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
        ).thenAnswer(
          (_) async => Success(
            AgentSqlExecutionResult(rows: rows, rowCount: rows.length),
          ),
        );

        final data = await executor.execute(
          job,
          period,
          AgentQueriesCancelScope(),
        );
        final key = (data['queries'] as Map).keys.single as String;
        final metadata = CacheRefreshRecord(
          schedule: job,
          revision: 'r1',
          state: CacheRefreshState(lastSuccess: now.toUtc()),
          queryKeys: [key],
        );
        final stored = CacheRefreshRecord(
          schedule: job,
          revision: metadata.revision,
          state: metadata.state,
          snapshot: {
            'complete': true,
            'periodStart': period.start.toIso8601String(),
            'periodEnd': period.end.toIso8601String(),
            'data': data,
          },
        );
        when(() => store.list('user')).thenAnswer((_) async => [metadata]);
        when(() => store.read('user', 'job')).thenAnswer((_) async => stored);
        when(() => store.read('user', 'job', includeSnapshot: false))
            .thenAnswer((_) async => metadata);

        // Same repository and filter as the job, outside scheduled capture.
        await executor.handlers[report]!(
          job,
          period,
          AgentQueriesCancelScope(),
        );

        final call =
            verify(
                  () => queries.executeSql(
                    captureAny(),
                    cancelScope: any(named: 'cancelScope'),
                  ),
                ).captured.single
                as AgentSqlExecuteRequest;
        expect(call.skipTransportCache, isTrue);
        verify(() => presence.reconcile('user', 'agent')).called(1);
        verify(() => store.read('user', 'job', includeSnapshot: false))
            .called(1);
      },
    );
  }

  test('hitting the row limit is conservatively incomplete', () async {
    final capture = ScheduledQueryCapture();
    await capture.run(
      () => repository.executeSql(
        const AgentSqlExecuteRequest(
          agentId: 'agent',
          sql: 'SELECT value FROM report',
          executeOptions: AgentSqlExecuteOptions(maxRows: 1),
        ),
      ),
    );
    expect(capture.incomplete, isTrue);
    expect(capture.queries, isEmpty);
  });
  Future<void> seed({
    Duration age = Duration.zero,
    bool complete = true,
    Map<String, dynamic>? queriesByKey,
  }) async {
    final now = DateTime.now();
    final period = schedule.resolvePeriod(now);
    final record = CacheRefreshRecord(
      schedule: schedule,
      revision: 'revision',
      state: CacheRefreshState(lastSuccess: now.toUtc().subtract(age)),
      snapshot: {
        'complete': complete,
        'periodStart': period.start.toIso8601String(),
        'periodEnd': period.end.toIso8601String(),
        'data': {
          'queries':
              queriesByKey ??
              {
                AgentQueriesRequestKey.build(request): {
                  'kind': 'sql',
                  'rows': response.rows,
                  'rowCount': 1,
                },
              },
        },
      },
    );
    when(() => store.list('user')).thenAnswer((_) async => [record]);
    when(() => store.read('user', 'job', includeSnapshot: false))
        .thenAnswer((_) async => record);
  }

  group('scheduled monthly profit', () {
    final start = DateTime(2024, 1, 12);
    final end = DateTime(2024, 12, 20);
    final filter = ResumoProdutoVendaLucratividadeMensalFilter(
      dataVendaInicio: start,
      dataVendaFim: end,
    );
    late ResumoProdutoVendaLucratividadeMensalRepositoryImpl monthly;
    late RegisteredReportRefreshExecutor executor;
    late List<AgentSqlExecuteRequest> calls;

    setUp(() {
      calls = [];
      monthly = ResumoProdutoVendaLucratividadeMensalRepositoryImpl(repository);
      final getIt = GetIt.asNewInstance();
      addTearDown(getIt.reset);
      getIt
        ..registerSingleton<AgentClientTokenReader>(_Tokens())
        ..registerSingleton<ResumoProdutoVendaLucratividadeMensalRepository>(
          monthly,
        );
      executor = createReportRefreshExecutor(getIt);
      schedule = CacheRefreshSchedule(
        id: 'job',
        userId: 'user',
        agentId: 'agent',
        reportId: 'monthlyProfit',
        period: CacheRefreshPeriod.fixed,
        start: start,
        end: end,
      );
    });

    void stubMonths({int branches = 34, bool shortRetry = false}) {
      when(
        () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
      ).thenAnswer((call) async {
        final sql = call.positionalArguments.single as AgentSqlExecuteRequest;
        calls.add(sql);
        final first = DateTime.parse(
          sql.namedParams['dataVendaInicio']! as String,
        );
        final last = DateTime.parse(sql.namedParams['dataVendaFim']! as String);
        final limit = sql.executeOptions!.maxRows!;
        final length = (last.month - first.month + 1) * branches;
        final count = length >= limit
            ? limit
            : shortRetry
            ? 1
            : length;
        final rows = List.generate(count, (i) {
          final month = first.month + i ~/ branches;
          return <String, dynamic>{
            'CodEmpresa': 1,
            'CodFilial': length >= limit ? 999 : i % branches + 1,
            'Ano': 2024,
            'Mes': month,
            'AnoMes': '2024/${month.toString().padLeft(2, '0')}',
            'QtdVendas': 1,
            'QtdItensVendido': 1,
            'ValorTotalCustoMedio': 100,
            'CustoReposicao': 80,
            'PontoEquilibrio': 0,
            'ValorTotalItem': 200,
          };
        });
        return Success(AgentSqlExecutionResult(rows: rows, rowCount: count));
      });
    }

    Future<Map<String, dynamic>> refresh() => executor.execute(
      schedule,
      schedule.resolvePeriod(DateTime.now()),
      AgentQueriesCancelScope(),
    );

    for (final branches in [34, 68]) {
      test(
        'publishes and replays all ${12 * branches} rows without repeating capped SQL',
        () async {
          stubMonths(branches: branches);
          final data = await refresh();
          final expectedCalls = branches == 34 ? 3 : 7;
          expect(calls, hasLength(expectedCalls));
          final saved =
              jsonDecode(jsonEncode(data['queries'])) as Map<String, dynamic>;
          expect(saved.keys, [AgentQueriesRequestKey.build(calls.first)]);
          expect(saved.toString(), isNot(contains('SELECT')));
          expect(saved.toString(), isNot(contains('token')));
          expect(saved.toString(), isNot(contains('CodFilial: 999')));
          await seed(queriesByKey: saved);
          final result = await monthly.loadAll(
            userId: 'user',
            agentId: 'agent',
            clientToken: 'token',
            filter: filter,
          );
          final rows = result.getOrThrow();
          expect(rows, hasLength(12 * branches));
          expect(rows.map((r) => (r.codFilial, r.mes)), [
            for (var branch = 1; branch <= branches; branch++)
              for (var month = 1; month <= 12; month++) (branch, month),
          ]);
          expect(calls, hasLength(expectedCalls));
          verify(() => presence.reconcile('user', 'agent')).called(1);
        },
      );
    }

    test('a split that recovers too few rows cannot publish', () async {
      stubMonths(shortRetry: true);
      await expectLater(refresh(), throwsA(isA<UnknownFailure>()));
      expect(calls, hasLength(3));
    });

    for (final counts in [
      [400, 8],
      [204, 203],
    ]) {
      test(
        'rejects invalid saved part counts $counts and refreshes the range',
        () async {
          stubMonths();
          final data = await refresh();
          final saved =
              jsonDecode(jsonEncode(data['queries'])) as Map<String, dynamic>;
          (saved.values.single as Map)['partCounts'] = counts;
          await seed(queriesByKey: saved);
          final result = await monthly.loadAll(
            userId: 'user',
            agentId: 'agent',
            clientToken: 'token',
            filter: filter,
          );
          expect(result.getOrThrow(), hasLength(408));
          expect(calls, hasLength(6));
          expect(
            calls.skip(4).every((sql) => sql.allowScheduledSnapshot == false),
            isTrue,
          );
        },
      );
    }

    test(
      'recovering a range cannot clear an unrelated incomplete query',
      () async {
        stubMonths();
        final capture = ScheduledQueryCapture();
        await capture.run(() async {
          when(
            () => queries.executeSql(
              any(
                that: isA<AgentSqlExecuteRequest>().having(
                  (r) => r.sql,
                  'sql',
                  request.sql,
                ),
              ),
            ),
          ).thenAnswer(
            (_) async =>
                const Success(AgentSqlExecutionResult(rows: [], rowCount: 2)),
          );
          await repository.executeSql(request);
          (await monthly.loadAll(
            userId: 'user',
            agentId: 'agent',
            clientToken: 'token',
            filter: filter,
          )).getOrThrow();
        });
        expect(capture.incomplete, isTrue);
      },
    );
  });

  group('overlapping schedules', () {
    const batch = AgentSqlExecuteBatchRequest(
      agentId: 'agent',
      requestingUserId: 'user',
      commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT value FROM report')],
    );
    final singleKey = AgentQueriesRequestKey.build(request);
    final batchKey = AgentQueriesRequestKey.buildBatch(batch);
    final capturedAt = DateTime.now();

    CacheRefreshRecord candidate(
      String id, {
      required int minutesAgo,
      bool inline = false,
      bool complete = true,
      bool corrupt = false,
      int rowCount = 1,
      Duration interval = const Duration(hours: 2),
      CacheRefreshStatus status = CacheRefreshStatus.waiting,
    }) {
      final job = CacheRefreshSchedule(
        id: id,
        userId: 'user',
        agentId: 'agent',
        reportId: 'report',
        interval: interval,
      );
      final period = job.resolvePeriod(capturedAt);
      final state = CacheRefreshState(
        status: status,
        lastSuccess: capturedAt.toUtc().subtract(Duration(minutes: minutesAgo)),
      );
      final rows = [
        if (corrupt) 'invalid row' else {'value': id},
      ];
      final payload = CacheRefreshRecord(
        schedule: job,
        revision: 'r-$id',
        snapshotId: 's-$id',
        state: state,
        snapshot: {
          'complete': complete,
          'periodStart': period.start.toIso8601String(),
          'periodEnd': period.end.toIso8601String(),
          'data': {
            'queries': {
              singleKey: {'kind': 'sql', 'rows': rows, 'rowCount': rowCount},
              batchKey: {
                'kind': 'batch',
                'items': [
                  {
                    'index': 0,
                    'rows': rows,
                    'rowCount': rowCount,
                    'columns': <Object?>[],
                  },
                ],
              },
            },
          },
        },
      );
      final metadata = CacheRefreshRecord(
        schedule: job,
        revision: payload.revision,
        snapshotId: payload.snapshotId,
        state: state,
        queryKeys: [singleKey, batchKey],
      );
      when(() => store.read('user', id)).thenAnswer((_) async => payload);
      when(() => store.read('user', id, includeSnapshot: false))
          .thenAnswer((_) async => metadata);
      return inline ? payload : metadata;
    }

    Future<Object?> readSingle() async =>
        (await repository.executeSql(request))
            .getOrThrow()
            .rows
            .single['value'];
    Future<Object?> readBatch() async =>
        (await repository.executeSqlBatch(batch))
            .getOrThrow()
            .items
            .single
            .rows
            .single['value'];

    for (final inline in [false, true]) {
      test(
        'should choose the latest successful single and batch results (inline: $inline)',
        () async {
          final older = candidate('a', minutesAgo: 32, inline: inline);
          final newest = candidate('b', minutesAgo: 1, inline: inline);
          final other = candidate('c', minutesAgo: 14, inline: inline);
          when(() => store.list('user'))
              .thenAnswer((_) async => [older, newest, other]);

          expect(await readSingle(), 'b');
          expect(await readBatch(), 'b');
          verify(() => store.list('user')).called(1);
          verifyNever(() => store.read('user', 'a'));
          verifyNever(() => store.read('user', 'c'));
          verify(() => store.read('user', 'b', includeSnapshot: false))
              .called(2);
          verify(() => presence.reconcile('user', 'agent')).called(2);
          verifyZeroInteractions(queries);
        },
      );
    }

    test('should skip malformed rows in a more recent snapshot', () async {
      final records = [
        candidate('damaged', minutesAgo: 1, corrupt: true),
        candidate('intact', minutesAgo: 2),
      ];
      when(() => store.list('user')).thenAnswer((_) async => records);
      expect(await readSingle(), 'intact');
      expect(await readBatch(), 'intact');
      verifyZeroInteractions(queries);
    });

    test(
      'should resolve tied timestamps consistently regardless of store order',
      () async {
        final b = candidate('b', minutesAgo: 1);
        final a = candidate('a', minutesAgo: 1);
        when(() => store.list('user')).thenAnswer((_) async => [b, a]);
        expect(await readSingle(), 'a');
        when(() => store.queryIndexRevision('user'))
            .thenAnswer((_) async => 'next');
        when(() => store.list('user')).thenAnswer((_) async => [a, b]);
        expect(await readSingle(), 'a');
        verifyZeroInteractions(queries);
      },
    );

    test('should skip newer unavailable, incomplete, expired or inconsistent results', () async {
      final records = [
        candidate(
          'unavailable',
          minutesAgo: 1,
          status: CacheRefreshStatus.accessUnavailable,
        ),
        candidate('incomplete', minutesAgo: 2, complete: false),
        candidate('inconsistent', minutesAgo: 3, rowCount: 2),
        candidate(
          'expired',
          minutesAgo: 16,
          interval: const Duration(minutes: 15),
        ),
        candidate('usable', minutesAgo: 17),
      ];
      when(() => store.list('user')).thenAnswer((_) async => records);

      expect(await readSingle(), 'usable');
      expect(await readBatch(), 'usable');
      verifyNever(() => store.read('user', 'expired'));
      verifyNever(() => store.read('user', 'unavailable'));
      verifyZeroInteractions(queries);
    });

    test(
      'should update the preferred schedule when the shared revision changes',
      () async {
        var revision = '1';
        final earlier = candidate('old', minutesAgo: 38);
        final newer = candidate('new', minutesAgo: 15);
        final records = [earlier, newer];
        when(() => store.queryIndexRevision('user'))
            .thenAnswer((_) async => revision);
        when(() => store.list('user')).thenAnswer((_) async => records);
        expect(await readSingle(), 'new');

        records[0] = candidate('old', minutesAgo: 1);
        revision = '2';
        expect(await readSingle(), 'old');
        verify(() => store.list('user')).called(2);
        verifyZeroInteractions(queries);
      },
    );

    test(
      'should stop when the latest generation is revoked during authorization',
      () async {
        final older = candidate('old', minutesAgo: 10);
        final newer = candidate('new', minutesAgo: 1);
        when(() => store.list('user')).thenAnswer((_) async => [older, newer]);
        when(() => store.read('user', 'new', includeSnapshot: false))
            .thenAnswer((_) async => null);

        expect(await readSingle(), 12);
        verifyNever(() => store.read('user', 'old'));
        verify(() => queries.executeSql(request)).called(1);
      },
    );
  });

  group('scheduled query index', () {
    test(
      'ten identical requests list once but recheck each authorization',
      () async {
        await seed();
        for (var i = 0; i < 10; i++) {
          expect(
            (await repository.executeSql(request)).getOrThrow().rows,
            response.rows,
          );
        }
        verify(() => store.list('user')).called(1);
        verify(() => presence.reconcile('user', 'agent')).called(10);
        verify(() => store.read('user', 'job', includeSnapshot: false))
            .called(10);
        verifyZeroInteractions(queries);
      },
    );

    test(
      'concurrent misses share one scan and a failed scan can be retried',
      () async {
        var calls = 0;
        when(() => store.list('user')).thenAnswer((_) async {
          if (++calls == 1) throw const StorageFailure(message: 'not ready');
          return [];
        });
        final failure = await repository.executeSql(request);
        expect(failure.exceptionOrNull(), isA<StorageFailure>());
        final results = await Future.wait(
          List.generate(10, (_) => repository.executeSql(request)),
        );
        expect(results.every((result) => result.isSuccess()), isTrue);
        expect(calls, 2);
        verifyZeroInteractions(presence);
      },
    );

    test(
      'reads only matching metadata and rechecks generation on every hit',
      () async {
        final key = AgentQueriesRequestKey.build(request);
        final now = DateTime.now();
        final period = schedule.resolvePeriod(now);
        final metadata = CacheRefreshRecord(
          schedule: schedule,
          revision: 'r',
          state: CacheRefreshState(lastSuccess: now.toUtc()),
          queryKeys: [key],
        );
        final unrelated = CacheRefreshRecord(
          schedule: CacheRefreshSchedule(
            id: 'other',
            userId: 'user',
            agentId: 'other',
            reportId: 'report',
          ),
          revision: 'r',
          state: metadata.state,
          queryKeys: [key],
        );
        when(() => store.list('user'))
            .thenAnswer((_) async => [unrelated, metadata]);
        when(() => store.read('user', 'job')).thenAnswer(
          (_) async => CacheRefreshRecord(
            schedule: schedule,
            revision: 'r',
            state: metadata.state,
            snapshot: {
              'complete': true,
              'periodStart': period.start.toIso8601String(),
              'periodEnd': period.end.toIso8601String(),
              'data': {
                'queries': {
                  key: {'kind': 'sql', 'rows': response.rows, 'rowCount': 1},
                },
              },
            },
          ),
        );
        when(() => store.read('user', 'job', includeSnapshot: false))
            .thenAnswer((_) async => metadata);
        await repository.executeSql(request);
        await repository.executeSql(
          request.copyWith(sql: 'SELECT other FROM report'),
        );
        await repository.executeSql(request);
        verify(() => store.list('user')).called(1);
        verifyNever(() => store.read('user', 'other'));
        verify(() => store.read('user', 'job')).called(2);
        verify(() => store.read('user', 'job', includeSnapshot: false))
            .called(2);
        verify(() => presence.reconcile('user', 'agent')).called(2);
      },
    );

    group('published snapshots', () {
      const batch = AgentSqlExecuteBatchRequest(
        agentId: 'agent',
        requestingUserId: 'user',
        commands: [
          AgentSqlExecuteBatchCommand(sql: 'SELECT value FROM report'),
        ],
      );
      late MemoryAppCacheStore memory;
      late LocalCacheRefreshScheduleRepository writer;
      setUp(() {
        memory = MemoryAppCacheStore();
        final lock = LocalCacheRefreshLock();
        writer = LocalCacheRefreshScheduleRepository(memory, lock);
        repository = ScheduledQuerySnapshots(
          queries,
          LocalCacheRefreshScheduleRepository(memory, lock),
          presence,
          () => true,
        );
      });

      Iterable<String> payloadReads() =>
          memory.reads.where((key) => key.contains('/snapshots/'));

      Future<int> readValue() async {
        final result = await repository.executeSql(request);
        return result.getOrThrow().rows.single['value'] as int;
      }

      Future<void> publish(int value) async {
        final previous = (await writer.read(
          'user',
          'job',
          includeSnapshot: false,
        ))!;
        final now = DateTime.now();
        final period = schedule.resolvePeriod(now);
        final rows = [
          {'value': value},
        ];
        expect(
          await writer.commit(
            previous,
            CacheRefreshState(lastSuccess: now.toUtc()),
            snapshot: {
              'complete': true,
              'periodStart': period.start.toIso8601String(),
              'periodEnd': period.end.toIso8601String(),
              'data': {
                'queries': {
                  AgentQueriesRequestKey.build(request): {
                    'kind': 'sql',
                    'rows': rows,
                    'rowCount': 1,
                  },
                  AgentQueriesRequestKey.buildBatch(batch): {
                    'kind': 'batch',
                    'items': [
                      {
                        'index': 0,
                        'rows': rows,
                        'rowCount': 1,
                        'columns': <Object?>[],
                      },
                    ],
                  },
                },
              },
            },
          ),
          isTrue,
        );
      }

      test(
        'invalid query keys do not block another snapshot or live SQL',
        () async {
          await writer.save(schedule);
          await publish(42);
          final bad = CacheRefreshSchedule(
            id: 'bad',
            userId: 'user',
            agentId: 'agent',
            reportId: 'other',
          );
          await writer.save(bad);
          final metadata =
              CacheRefreshRecord(
                  schedule: bad,
                  revision: 'broken',
                  state: CacheRefreshState(lastSuccess: DateTime.now().toUtc()),
                ).toJson()
                ..['queryKeys'] = [AgentQueriesRequestKey.build(request), 1];
          await memory.putString(
            key: 'refresh/v1/user/job/bad',
            value: jsonEncode(metadata),
          );

          expect(await readValue(), 42);
          final other = request.copyWith(sql: 'SELECT other FROM report');
          expect(
            (await repository.executeSql(other)).getOrThrow(),
            same(response),
          );
          verify(() => queries.executeSql(other)).called(1);
          expect((await writer.read('user', 'bad'))!.isQuarantined, isTrue);
        },
      );

      test('should purge the revoked link through the registered query chain', () async {
        dotenv.loadFromString(envString: 'USE_FAKE_BACKEND=true');
        addTearDown(dotenv.clean);
        final getIt = GetIt.asNewInstance();
        addTearDown(getIt.reset);
        final platform = _Platform();
        final packages = _Packages();
        final approved = _ApprovedAgents();
        when(() => platform.online).thenReturn(true);
        when(() => packages.remove('user', 'agent')).thenAnswer((_) async {});
        when(
          () =>
              approved.probeApprovedAgentLink(userId: 'user', agentId: 'agent'),
        ).thenAnswer(
          (_) async =>
              const Success(ClientApprovedAgentProbeOutcome.notLinked()),
        );
        getIt
          ..registerSingleton<AppCacheStore>(memory)
          ..registerSingleton<PwaPlatform>(platform)
          ..registerSingleton<PwaPackageService>(packages)
          ..registerSingleton<ClientAgentsRepository>(approved)
          ..registerSingleton<ClientApprovedAgentsRepository>(approved);
        registerInjectorCacheRefresh(getIt);
        registerInjectorAgentQueries(getIt);
        await getIt.unregister<CacheRefreshScheduleRepository>();
        getIt.registerSingleton<CacheRefreshScheduleRepository>(writer);
        await writer.save(schedule);
        await publish(42);
        final sqlCache = getIt<AgentQueriesRepositoryChain>().cachingRepository;
        await sqlCache.executeSql(request);
        expect(sqlCache.cacheSize, 1);
        final facts = getIt<AgentQueryFactsStore>();
        String fact(String id) =>
            '${AgentQueryFactsKeyPrefix.forAgent(userId: 'user', agentId: id)}dailySales:day';
        for (final id in ['agent', 'other']) {
          await facts.writePayload(
            storageKey: fact(id),
            payload: [42],
            schemaVersion: 1,
          );
        }

        final result = await getIt<AgentQueriesRepository>().executeSql(
          request,
        );
        expect(result.exceptionOrNull(), isA<AuthorizationFailure>());
        expect(sqlCache.cacheSize, 0);
        expect((await writer.read('user', 'job'))!.snapshot, isNull);
        expect(await facts.readPayload(storageKey: fact('agent')), isNull);
        expect(await facts.readPayload(storageKey: fact('other')), [42]);
        verify(() => packages.remove('user', 'agent')).called(1);
      });

      test('concurrent SQL and batch reads share one payload and one pending permission check', () async {
        await writer.save(schedule);
        await publish(42);
        memory.reads.clear();
        final probe = Completer<RefreshAgentAvailability>();
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) => probe.future);

        Future<int> readBatch() async {
          final result = await repository.executeSqlBatch(batch);
          return result.getOrThrow().items.single.rows.single['value'] as int;
        }

        final results = Future.wait([
          for (var i = 0; i < 5; i++) ...[readValue(), readBatch()],
        ]);
        await pumpEventQueue();
        probe.complete(RefreshAgentAvailability.online);

        expect(await results, everyElement(42));
        expect(payloadReads(), hasLength(1));
        verify(() => presence.reconcile('user', 'agent')).called(1);
        verifyZeroInteractions(queries);
      });

      test('should isolate returned rows and reject a warm result when access changes', () async {
        await writer.save(schedule);
        await publish(42);
        memory.reads.clear();
        final result = (await repository.executeSql(request)).getOrThrow();
        result.rows.single['value'] = -1;
        expect(await readValue(), 42);

        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) async => RefreshAgentAvailability.denied);
        final denied = await repository.executeSql(request);
        expect(denied.exceptionOrNull(), isA<AuthorizationFailure>());
        verifyZeroInteractions(queries);
        expect(payloadReads(), hasLength(1));
      });

      test('should reject the warm generation if another tab republishes during authorization', () async {
        await writer.save(schedule);
        await publish(42);
        expect(await readValue(), 42);
        when(() => presence.reconcile('user', 'agent')).thenAnswer((_) async {
          await publish(43);
          return RefreshAgentAvailability.online;
        });
        expect(await readValue(), 12);
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) async => RefreshAgentAvailability.online);
        expect(await readValue(), 43);
      });

      test('separate stores see publication, edits, removal and logout without another full scan on hits', () async {
        expect(await readValue(), 12);
        await writer.save(schedule);
        expect(await readValue(), 12);
        await publish(42);
        memory.reads.clear();
        for (var i = 0; i < 10; i++) {
          expect(await readValue(), 42);
        }
        expect(
          memory.reads.where((key) => key.endsWith('/index')),
          hasLength(1),
        );
        expect(payloadReads(), hasLength(1));
        await publish(43);
        expect(await readValue(), 43);
        await writer.save(
          CacheRefreshSchedule(
            id: 'job',
            userId: 'user',
            agentId: 'agent',
            reportId: 'report',
            enabled: false,
          ),
        );
        expect(await readValue(), 12);
        await writer.save(schedule);
        expect(await readValue(), 43);
        await writer.remove('user', 'job');
        expect(await readValue(), 12);
        await writer.save(schedule);
        await publish(44);
        expect(await readValue(), 44);
        await writer.clearUser('user');
        expect(await readValue(), 12);
      });
    });
  });

  group('snapshot authorization errors', () {
    const batch = AgentSqlExecuteBatchRequest(
      agentId: 'agent',
      requestingUserId: 'user',
      commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT value FROM report')],
    );

    setUp(() async {
      await seed(
        queriesByKey: {
          AgentQueriesRequestKey.build(request): {
            'kind': 'sql',
            'rows': response.rows,
            'rowCount': 1,
          },
          AgentQueriesRequestKey.buildBatch(batch): {
            'kind': 'batch',
            'items': [
              {
                'index': 0,
                'rows': response.rows,
                'rowCount': 1,
                'columns': <Map<String, dynamic>>[],
              },
            ],
          },
        },
      );
    });

    test('parallel authorization is isolated by both user and agent', () async {
      final otherAgent = request.copyWith(agentId: 'other');
      final otherUser = request.copyWith(requestingUserId: 'other');
      final now = DateTime.now();
      final period = schedule.resolvePeriod(now);
      for (final user in ['user', 'other']) {
        final records = <CacheRefreshRecord>[];
        for (final query in [request, otherAgent, otherUser]) {
          if (query.requestingUserId != user) continue;
          final agent = query.agentId;
          final record = CacheRefreshRecord(
            schedule: CacheRefreshSchedule(
              id: agent,
              userId: user,
              agentId: agent,
              reportId: 'report',
            ),
            revision: 'revision',
            state: CacheRefreshState(lastSuccess: now.toUtc()),
            snapshot: {
              'complete': true,
              'periodStart': period.start.toIso8601String(),
              'periodEnd': period.end.toIso8601String(),
              'data': {
                'queries': {
                  AgentQueriesRequestKey.build(query): {
                    'kind': 'sql',
                    'rows': response.rows,
                    'rowCount': 1,
                  },
                },
              },
            },
          );
          records.add(record);
          when(() => store.read(user, agent, includeSnapshot: false))
              .thenAnswer((_) async => record);
        }
        when(() => store.list(user)).thenAnswer((_) async => records);
      }
      final probe = Completer<RefreshAgentAvailability>();
      when(() => presence.reconcile('user', 'agent'))
          .thenAnswer((_) => probe.future);
      when(() => presence.reconcile('user', 'other'))
          .thenAnswer((_) async => RefreshAgentAvailability.denied);
      when(() => presence.reconcile('other', 'agent'))
          .thenAnswer((_) async => RefreshAgentAvailability.denied);
      final allowed = repository.executeSql(request);
      await pumpEventQueue();
      final denied = [
        repository.executeSql(otherAgent),
        repository.executeSql(otherUser),
      ];
      await pumpEventQueue();
      probe.complete(RefreshAgentAvailability.online);
      expect((await allowed).isSuccess(), isTrue);
      for (final result in await Future.wait(denied)) {
        expect(result.exceptionOrNull(), isA<AuthorizationFailure>());
      }
      verifyZeroInteractions(queries);
    });

    test(
      'each reader rechecks its generation after shared authorization',
      () async {
        final probe = Completer<RefreshAgentAvailability>();
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) => probe.future);
        final first = repository.executeSql(request);
        final second = repository.executeSqlBatch(batch);
        await pumpEventQueue();
        probe.complete(RefreshAgentAvailability.online);
        expect((await first).isSuccess(), isTrue);
        expect((await second).isSuccess(), isTrue);
        verify(() => presence.reconcile('user', 'agent')).called(1);
        verify(() => store.read('user', 'job', includeSnapshot: false))
            .called(2);
        verifyZeroInteractions(queries);
      },
    );

    test('cancelling one reader leaves the other authorized', () async {
      final probe = Completer<RefreshAgentAvailability>();
      final scope = AgentQueriesCancelScope();
      when(() => presence.reconcile('user', 'agent'))
          .thenAnswer((_) => probe.future);
      final first = repository.executeSql(request, cancelScope: scope);
      final second = repository.executeSqlBatch(batch);
      await pumpEventQueue();
      scope.cancelAll();
      probe.complete(RefreshAgentAvailability.online);
      expect((await first).exceptionOrNull(), isA<OperationCancelledFailure>());
      expect((await second).getOrThrow().items.single.rows, response.rows);
      verify(() => presence.reconcile('user', 'agent')).called(1);
      verify(() => store.read('user', 'job', includeSnapshot: false)).called(1);
      verifyZeroInteractions(queries);
    });

    test('a retry does not join an abandoned presence check', () async {
      final probe = Completer<RefreshAgentAvailability>();
      final scope = AgentQueriesCancelScope();
      when(() => presence.reconcile('user', 'agent'))
          .thenAnswer((_) => probe.future);
      final abandoned = repository.executeSql(request, cancelScope: scope);
      await pumpEventQueue();
      scope.cancelAll();
      when(() => presence.reconcile('user', 'agent'))
          .thenAnswer((_) async => RefreshAgentAvailability.denied);
      final retry = repository.executeSql(request);
      await pumpEventQueue();
      probe.complete(RefreshAgentAvailability.online);
      expect(
        (await abandoned).exceptionOrNull(),
        isA<OperationCancelledFailure>(),
      );
      expect((await retry).exceptionOrNull(), isA<AuthorizationFailure>());
      verify(() => presence.reconcile('user', 'agent')).called(2);
      verifyZeroInteractions(queries);
    });

    test(
      'a shared denial revokes once and the next request checks again',
      () async {
        final revoked = <(String, String)>[];
        repository = ScheduledQuerySnapshots(
          queries,
          store,
          presence,
          () => true,
          onRevoked: (user, agent) async => revoked.add((user, agent)),
        );
        final probe = Completer<RefreshAgentAvailability>();
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) => probe.future);
        final first = repository.executeSql(request);
        final second = repository.executeSqlBatch(batch);
        await pumpEventQueue();
        probe.complete(RefreshAgentAvailability.denied);
        expect((await first).exceptionOrNull(), isA<AuthorizationFailure>());
        expect((await second).exceptionOrNull(), isA<AuthorizationFailure>());
        expect(revoked, [('user', 'agent')]);
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) async => RefreshAgentAvailability.online);
        expect((await repository.executeSql(request)).isSuccess(), isTrue);
        verify(() => presence.reconcile('user', 'agent')).called(2);
        verifyZeroInteractions(queries);
      },
    );

    test(
      'a shared network failure reaches both readers and permits a retry',
      () async {
        final probe = Completer<RefreshAgentAvailability>();
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) => probe.future);
        final first = repository.executeSql(request);
        final second = repository.executeSqlBatch(batch);
        await pumpEventQueue();
        const failure = NetworkFailure(message: 'offline');
        probe.completeError(failure);
        expect((await first).exceptionOrNull(), same(failure));
        expect((await second).exceptionOrNull(), same(failure));
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) async => RefreshAgentAvailability.online);
        expect((await repository.executeSql(request)).isSuccess(), isTrue);
        verify(() => presence.reconcile('user', 'agent')).called(2);
        verifyZeroInteractions(queries);
      },
    );

    for (final batchMode in [false, true]) {
      final mode = batchMode ? 'batch' : 'single';
      Future<AppFailure?> execute({AgentQueriesCancelScope? scope}) async =>
          batchMode
          ? (await repository.executeSqlBatch(
              batch,
              cancelScope: scope,
            )).exceptionOrNull()
          : (await repository.executeSql(
              request,
              cancelScope: scope,
            )).exceptionOrNull();

      test('$mode should stop before SQL when access is denied', () async {
        when(() => presence.reconcile('user', 'agent'))
            .thenAnswer((_) async => RefreshAgentAvailability.denied);
        expect(await execute(), isA<AuthorizationFailure>());
        verifyZeroInteractions(queries);
      });

      test(
        '$mode preserves network failure and retry metadata without SQL fallback',
        () async {
          const failure = NetworkFailure(
            message: 'hub offline',
            retryAfter: Duration(seconds: 45),
            context: {'refreshHubUnavailable': true},
          );
          when(() => presence.reconcile('user', 'agent'))
              .thenAnswer((_) async => throw failure);
          final result = await execute();
          expect(result, isA<NetworkFailure>());
          expect((result! as NetworkFailure).retryAfter, failure.retryAfter);
          expect(result.context['refreshHubUnavailable'], isTrue);
          verify(() => presence.reconcile('user', 'agent')).called(1);
          verifyNever(() => store.read('user', 'job', includeSnapshot: false));
          verifyZeroInteractions(queries);
        },
      );

      test(
        '$mode returns a thrown authorization failure without using the snapshot',
        () async {
          const failure = AuthorizationFailure(message: 'revoked');
          when(() => presence.reconcile('user', 'agent')).thenThrow(failure);
          expect(await execute(), same(failure));
          verifyZeroInteractions(queries);
        },
      );

      test('$mode stops when cancelled during the presence check', () async {
        final scope = AgentQueriesCancelScope();
        when(() => presence.reconcile('user', 'agent')).thenAnswer((_) async {
          scope.cancelAll();
          return RefreshAgentAvailability.online;
        });
        expect(await execute(scope: scope), isA<OperationCancelledFailure>());
        verifyZeroInteractions(queries);
      });

      test(
        '$mode maps unexpected errors rechecking the authorized generation',
        () async {
          final error = StateError('failed to recheck snapshot');
          when(() => store.read('user', 'job', includeSnapshot: false))
              .thenThrow(error);
          final failure = await execute();
          expect(failure, isA<UnknownFailure>());
          expect(failure?.cause, same(error));
          verify(() => presence.reconcile('user', 'agent')).called(1);
          verifyZeroInteractions(queries);
        },
      );
    }
  });

  test('should reload a scheduled batch with duplicate slots', () async {
    const batch = AgentSqlExecuteBatchRequest(
      agentId: 'agent',
      requestingUserId: 'user',
      commands: [
        AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
        AgentSqlExecuteBatchCommand(sql: 'SELECT 2'),
      ],
    );
    await seed(
      queriesByKey: {
        AgentQueriesRequestKey.buildBatch(batch): {
          'kind': 'batch',
          'items': List.filled(2, {
            'index': 0,
            'rows': response.rows,
            'rowCount': 1,
            'columns': <Object?>[],
          }),
        },
      },
    );
    const fresh = AgentSqlBatchExecutionResult(
      items: [
        AgentSqlBatchExecutionItem(index: 1, ok: true, rows: [], rowCount: 0),
        AgentSqlBatchExecutionItem(index: 0, ok: true, rows: [], rowCount: 0),
      ],
      totalCommands: 2,
      successfulCommands: 2,
      failedCommands: 0,
    );
    when(() => queries.executeSqlBatch(batch))
        .thenAnswer((_) async => const Success(fresh));

    expect((await repository.executeSqlBatch(batch)).getOrThrow(), same(fresh));
    verify(() => queries.executeSqlBatch(batch)).called(1);
  });

  test(
    'compatible snapshots avoid SQL after permission revalidation',
    () async {
      await seed();
      expect(
        (await repository.executeSql(request)).getOrThrow().rows,
        response.rows,
      );
      verifyNever(
        () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
      );
      verify(() => presence.reconcile('user', 'agent')).called(1);
    },
  );
  final scheduledOnly = request.copyWith(
    skipTransportCache: true,
    allowScheduledSnapshot: true,
  );

  test('an explicit reload bypasses an opted-in scheduled result and the transport TTL', () async {
    await seed();
    final scope = AgentQueriesCancelScope(skipScheduledSnapshots: true);
    await repository.executeSql(scheduledOnly, cancelScope: scope);
    verify(() => queries.executeSql(scheduledOnly, cancelScope: scope))
        .called(1);
    verifyZeroInteractions(store);
    verifyZeroInteractions(presence);
  });

  test(
    'should keep transport cache available when scheduled reads are disabled',
    () async {
      await seed();
      final transportOnly = request.copyWith(allowScheduledSnapshot: false);
      await repository.executeSql(transportOnly);
      verify(() => queries.executeSql(transportOnly)).called(1);
      expect(transportOnly.skipTransportCache, isFalse);
      verifyZeroInteractions(store);
    },
  );

  test(
    'should bypass existing scheduled data when capturing a fresh query',
    () async {
      await seed();
      final capture = ScheduledQueryCapture();
      await capture.run(() => repository.executeSql(scheduledOnly));
      final fresh =
          verify(() => queries.executeSql(captureAny())).captured.single
              as AgentSqlExecuteRequest;
      expect(fresh.skipTransportCache, isTrue);
      expect(fresh.allowScheduledSnapshot, isFalse);
      expect(
        capture.queries.keys.single,
        AgentQueriesRequestKey.build(request),
      );
      verifyZeroInteractions(store);
    },
  );

  test(
    'should reject a warm SQL cache hit when access is denied',
    () async {
      await seed();
      final cache = CachingAgentQueriesRepository(delegate: queries);
      await cache.executeSql(request);
      expect(cache.cacheSize, 1);
      repository = ScheduledQuerySnapshots(
        cache,
        store,
        presence,
        () => true,
        onRevoked: (user, agent) async => cache.invalidateAgent(user, agent),
      );
      when(() => presence.reconcile('user', 'agent'))
          .thenAnswer((_) async => RefreshAgentAvailability.denied);
      final result = await repository.executeSql(request);
      expect(result.exceptionOrNull(), isA<AuthorizationFailure>());
      expect(cache.cacheHits, 0);
      expect(cache.cacheSize, 0);
      verify(() => presence.reconcile('user', 'agent')).called(1);
      verify(() => queries.executeSql(request)).called(1);
    },
  );

  test('should preserve denial when revocation cleanup fails', () async {
    await seed();
    when(() => presence.reconcile('user', 'agent'))
        .thenAnswer((_) async => RefreshAgentAvailability.denied);
    repository = ScheduledQuerySnapshots(
      queries,
      store,
      presence,
      () => true,
      onRevoked: (_, _) async =>
          throw const StorageFailure(message: 'unavailable'),
    );
    final result = await repository.executeSql(request);
    expect(result.exceptionOrNull(), isA<AuthorizationFailure>());
    verifyZeroInteractions(queries);
  });

  test(
    'should refuse the snapshot when the catalog confirms another agent',
    () async {
      await seed();
      final agents = _ApprovedAgents();
      final other = _Agent();
      when(() => other.agentId).thenReturn('other');
      when(() => other.connectionStatus)
          .thenReturn(AgentConnectionStatus.online);
      when(
        () => agents.probeApprovedAgentLink(userId: 'user', agentId: 'agent'),
      ).thenAnswer(
        (_) async => Success(ClientApprovedAgentProbeOutcome.linked(other)),
      );
      repository = ScheduledQuerySnapshots(
        queries,
        store,
        CatalogCacheRefreshPresence(agents),
        () => true,
      );
      final result = await repository.executeSql(scheduledOnly);
      expect(result.exceptionOrNull(), isA<AuthorizationFailure>());
      verifyZeroInteractions(queries);
    },
  );

  test(
    'should recheck the active snapshot after permission validation',
    () async {
      await seed();
      when(() => store.read('user', 'job', includeSnapshot: false)).thenAnswer(
        (_) async => CacheRefreshRecord(
          schedule: schedule,
          revision: 'revision',
          snapshotId: 'new-generation',
          state: CacheRefreshState(lastSuccess: DateTime.now().toUtc()),
        ),
      );
      await repository.executeSql(scheduledOnly);
      verify(() => presence.reconcile('user', 'agent')).called(1);
      verify(() => queries.executeSql(scheduledOnly)).called(1);
    },
  );

  for (final expired in [true, false]) {
    test(
      'should ignore ${expired ? "expired" : "incomplete"} scheduled results',
      () async {
        await seed(
          age: expired ? schedule.interval : Duration.zero,
          complete: expired,
        );
        await repository.executeSql(scheduledOnly);
        verify(() => queries.executeSql(scheduledOnly)).called(1);
        verifyZeroInteractions(presence);
      },
    );
  }

  test(
    'should keep filters, client token and agent in scheduled request identity',
    () async {
      await seed();
      for (final other in [
        scheduledOnly.copyWith(namedParams: {'page': 2}),
        scheduledOnly.copyWith(clientToken: 'changed'),
        scheduledOnly.copyWith(agentId: 'other'),
      ]) {
        await repository.executeSql(other);
        verify(() => queries.executeSql(other)).called(1);
      }
      verifyZeroInteractions(presence);
    },
  );

  test(
    'should honor independent scheduled and transport policies on batch copies',
    () async {
      const batch = AgentSqlExecuteBatchRequest(
        requestingUserId: 'user',
        agentId: 'agent',
        commands: [
          AgentSqlExecuteBatchCommand(sql: 'SELECT value FROM report'),
        ],
      );
      final optedIn = batch
          .copyWith(skipTransportCache: true, allowScheduledSnapshot: true)
          .copyWith(useRelay: false);
      await seed(
        queriesByKey: {
          AgentQueriesRequestKey.buildBatch(batch): {
            'kind': 'batch',
            'items': [
              {
                'index': 0,
                'rows': response.rows,
                'rowCount': 1,
                'columns': <Map<String, dynamic>>[],
              },
            ],
          },
        },
      );
      final saved = await repository.executeSqlBatch(optedIn);
      expect(saved.getOrThrow().items.single.rows, response.rows);
      verify(() => presence.reconcile('user', 'agent')).called(1);
      verifyZeroInteractions(queries);
      final fresh = optedIn.copyWith(allowScheduledSnapshot: false);
      when(() => queries.executeSqlBatch(fresh)).thenAnswer(
        (_) async => const Failure(NetworkFailure(message: 'fresh')),
      );
      final result = await repository.executeSqlBatch(fresh);
      expect(result.exceptionOrNull(), isA<NetworkFailure>());
      verify(() => queries.executeSqlBatch(fresh)).called(1);
    },
  );

  test(
    'should never use online scheduled data as an offline package',
    () async {
      await seed();
      final offline = ScheduledQuerySnapshots(
        queries,
        store,
        presence,
        () => false,
      );
      await offline.executeSql(scheduledOnly);
      verify(() => queries.executeSql(scheduledOnly)).called(1);
      verifyZeroInteractions(store);
      verifyZeroInteractions(presence);
    },
  );

  test('manual refresh bypasses snapshots', () async {
    await seed();
    await repository.executeSql(request.copyWith(skipTransportCache: true));
    verify(
      () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).called(1);
  });
  test('logout during validation prevents a snapshot read', () async {
    await seed();
    when(() => store.read('user', 'job', includeSnapshot: false))
        .thenAnswer((_) async => null);
    await repository.executeSql(request);
    verify(
      () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).called(1);
  });
  test('a different user cannot reuse another user snapshot', () async {
    await seed();
    await repository.executeSql(request.copyWith(requestingUserId: 'other'));
    verify(
      () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).called(1);
  });
}
