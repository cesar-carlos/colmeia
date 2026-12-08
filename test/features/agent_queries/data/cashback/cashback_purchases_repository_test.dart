import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_execution.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_purchases_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_purchases_sql.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _Transport extends Mock implements AgentQueriesRepository {}

class _Tokens extends Mock implements AgentClientTokenReader {}

void main() {
  final filter = CashbackPurchasesFilter(
    branch: (companyId: 1, branchId: 1),
    period: CashbackPeriod(
      start: DateTime(2026, 11, 30),
      end: DateTime(2026, 12, 8),
    ),
  );
  const execution = CashbackExecution(
    userId: 'user',
    agentId: 'agent',
    clientToken: 'test',
    forceRefresh: true,
  );
  late _Transport transport;
  late AuthSessionEvents events;
  late CashbackQueryExecution gateway;
  late CashbackPurchasesRepositoryImpl repo;
  setUpAll(
    () => registerFallbackValue(
      const AgentSqlExecuteRequest(agentId: 'agent', sql: 'SELECT 1'),
    ),
  );
  setUp(() {
    transport = _Transport();
    events = AuthSessionEvents();
    gateway = CashbackQueryExecution(transport, _Tokens(), events);
    repo = CashbackPurchasesRepositoryImpl(gateway);
  });
  tearDown(() async {
    await gateway.dispose();
    await events.dispose();
  });
  Map<String, dynamic> meta() => {
    'ReferenceDate': '2026-12-08',
    'CollectedAt': '2026-12-08 15:00:00',
  };
  Map<String, dynamic> totals(String kind) => {
    ...meta(),
    'Kind': kind,
    'Ano': kind == 'month' ? 2026 : null,
    'Mes': kind == 'month' ? 12 : null,
    'ResultCount': 2,
    'SalesCount': 3,
    'SalesAmount': 300,
    'Customers': 1,
    'IdentifiedSales': 2,
    'IdentifiedAmount': 250,
    'CashbackAmount': 30,
    'OtherAmount': 270,
    'UnreconciledSales': 0,
  };
  Map<String, dynamic> sale(int rn) => {
    ...meta(),
    'Rn': rn,
    'TotalCount': 2,
    'CodEmpresa': 1,
    'CodFilial': 1,
    'CodProdutoVendido': rn,
    'DataVenda': '2026-12-08 23:59:59',
    'CodCliente': 2,
    'NomeCliente': 'Fixture',
    'ValorLiquido': 100,
    'CashbackAmount': 10,
    'OtherAmount': 90,
  };
  void respond(List<Map<String, dynamic>> rows) {
    when(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer(
      (_) async =>
          Success(AgentSqlExecutionResult(rows: rows, rowCount: rows.length)),
    );
  }

  test(
    'summary computes ticket and identified customer denominators',
    () async {
      respond([totals('total'), totals('month')]);
      final r = (await repo.loadSummary(
        execution: execution,
        filter: filter,
      )).getOrNull()!;
      expect(r.totals.averageTicket, 100);
      expect(r.totals.averageCustomerSpend, 250);
      expect(r.totals.purchasesPerCustomer, 2);
      expect(r.totals.unidentifiedSales, 1);
      expect(r.totals.cashbackPercent, 10);
      expect(r.includesPartialDay, isTrue);
      final req =
          verify(
                () => transport.executeSql(
                  captureAny(),
                  cancelScope: any(named: 'cancelScope'),
                ),
              ).captured.single
              as AgentSqlExecuteRequest;
      expect(req.namedParams['endExclusive'], '2026-12-09');
      expect(req.requestingUserId, 'user');
      expect(req.agentId, 'agent');
      expect(req.skipTransportCache, isTrue);
    },
  );
  test('zero denominators stay unavailable', () {
    const t = CashbackPurchaseTotals(
      sales: 0,
      amount: 0,
      customers: 0,
      identifiedSales: 0,
      identifiedAmount: 0,
      cashback: 0,
      otherPayments: 0,
      unreconciledSales: 0,
    );
    expect(t.averageTicket, isNull);
    expect(t.averageCustomerSpend, isNull);
    expect(t.purchasesPerCustomer, isNull);
    expect(t.cashbackPercent, isNull);
  });
  test('incomplete summary is rejected', () async {
    respond([totals('total')]);
    expect(
      (await repo.loadSummary(execution: execution, filter: filter)).isError(),
      isTrue,
    );
  });
  test('pages are bounded and a page beyond the end retains count', () async {
    respond([sale(1)]);
    final first = await repo.loadSales(
      execution: execution,
      filter: CashbackSalesFilter(
        purchases: filter,
        page: const CashbackPage(size: 1),
      ),
    );
    expect(first.getOrNull()!.items.single.saleId, 1);
    respond([
      {...meta(), 'Rn': null, 'TotalCount': 2},
    ]);
    final last = await repo.loadSales(
      execution: execution,
      filter: CashbackSalesFilter(
        purchases: filter,
        page: const CashbackPage(number: 3, size: 1),
      ),
    );
    expect(last.getOrNull()!.items, isEmpty);
    expect(last.getOrNull()!.totalCount, 2);
  });
  test(
    'wrong branch and missing page rows fail rather than becoming empty',
    () async {
      respond([
        {...sale(1), 'CodFilial': 9},
      ]);
      expect(
        (await repo.loadSales(
          execution: execution,
          filter: CashbackSalesFilter(purchases: filter),
        )).isError(),
        isTrue,
      );
      respond([sale(1)]);
      expect(
        (await repo.loadSales(
          execution: execution,
          filter: CashbackSalesFilter(purchases: filter),
        )).isError(),
        isTrue,
      );
    },
  );
  test('search uses bound escaped parameters and typed sorting', () {
    final sql = CashbackPurchasesSql.sales(
      CashbackSalesFilter(
        purchases: filter,
        search: "a%'_!",
        sort: CashbackSaleSort.amount,
      ),
    );
    expect(sql.parameters['search'], "%a!%'!_!!%");
    expect(sql.sql, contains('ROW_NUMBER()'));
    expect(sql.sql, contains('ValorLiquido DESC'));
    expect(sql.sql, contains('EXISTS'));
    expect(sql.sql, contains('GROUP BY p.CodEmpresa,p.CodProdutoVendido'));
    expect(sql.sql, contains('SELECT COUNT(*) AS TotalCount FROM Filtered'));
    expect(sql.sql, isNot(contains('Customizado.')));
  });
  test('invalid period never dispatches', () async {
    final invalid = CashbackPurchasesFilter(
      branch: filter.branch,
      period: CashbackPeriod(
        start: DateTime(2026, 12, 9),
        end: DateTime(2026, 12, 8),
      ),
    );
    expect(
      (await repo.loadSummary(
        execution: execution,
        filter: invalid,
      )).exceptionOrNull(),
      isA<ValidationFailure>(),
    );
    verifyNever(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    );
  });
  test('missing sales dependency maps to unavailable', () async {
    when(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer(
      (_) async => const Failure(
        RpcFailure(
          message: "Table 'Vale' not found",
          userMessage: 'Unavailable',
          rpcCode: -32101,
          retryable: false,
        ),
      ),
    );
    final f =
        (await repo.loadSummary(
              execution: execution,
              filter: filter,
            )).exceptionOrNull()!
            as RpcFailure;
    expect(f.reason, 'cashbackResourceUnavailable');
  });
  test('cancelled late response cannot publish', () async {
    final scope = AgentQueriesCancelScope();
    final pending =
        Completer<ResultDart<AgentSqlExecutionResult, AppFailure>>();
    when(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer((_) => pending.future);
    final request = repo.loadSummary(
      execution: CashbackExecution(
        userId: 'user',
        agentId: 'agent',
        clientToken: 'test',
        cancelScope: scope,
      ),
      filter: filter,
    );
    scope.cancelAll();
    pending.complete(
      Success(
        AgentSqlExecutionResult(
          rows: [totals('total'), totals('month')],
          rowCount: 2,
        ),
      ),
    );
    expect((await request).exceptionOrNull(), isA<OperationCancelledFailure>());
  });
}
