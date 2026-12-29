import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_request_key.dart';
import 'package:colmeia/features/agent_queries/data/repositories/notas_entrada_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/notas_entrada_resumo_fornecedor_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/scheduled_query_snapshots.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/scheduled_report_refresh_executor.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/notas_entrada_filter.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_report.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_schedule.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class Queries extends Mock implements AgentQueriesRepository {}

class Store extends Mock implements CacheRefreshScheduleRepository {}

class Presence extends Mock implements CacheRefreshPresence {}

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
    when(() => store.list(any())).thenAnswer((_) async => []);
    when(
      () => queries.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer((_) async => const Success(response));
    when(() => presence.reconcile('user', 'agent'))
        .thenAnswer((_) async => RefreshAgentAvailability.online);
  });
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
  });
  Future<void> seed() async {
    final now = DateTime.now();
    final period = schedule.resolvePeriod(now);
    final record = CacheRefreshRecord(
      schedule: schedule,
      revision: 'revision',
      state: CacheRefreshState(lastSuccess: now.toUtc()),
      snapshot: {
        'complete': true,
        'periodStart': period.start.toIso8601String(),
        'periodEnd': period.end.toIso8601String(),
        'data': {
          'queries': {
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
