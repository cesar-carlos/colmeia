import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_batch_item_rpc_failure_mapper.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_details_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_execution.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_failure_mapper.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_sql.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_summary_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _Repository extends Mock implements AgentQueriesRepository {}

class _Tokens extends Mock implements AgentClientTokenReader {}

void main() {
  final scope = CashbackScope([
    (companyId: 1, branchId: 2),
    (companyId: 2, branchId: 1),
  ]);
  final history = CashbackHistoryFilter(
    scope: scope,
    period: CashbackPeriod(
      start: DateTime(2026, 11),
      end: DateTime(2026, 11, 30),
    ),
  );
  const execution = CashbackExecution(
    userId: 'user',
    agentId: 'agent',
    clientToken: 'test-token',
  );
  late _Repository transport;
  late AuthSessionEvents events;
  late CashbackQueryExecution gateway;
  late CashbackSummaryRepositoryImpl summaries;
  late CashbackDetailsRepositoryImpl details;
  final queries = <CashbackSummaryQuery>[
    CashbackFlowQuery(history),
    CashbackBalanceQuery(CashbackBalanceFilter(scope: scope)),
    CashbackCohortQuery(CashbackCohortFilter(history: history)),
    CashbackRedemptionTimeQuery(history),
    CashbackExpiryEstimateQuery(history),
    CashbackReviewQuery(CashbackReviewFilter(scope: scope)),
    CashbackSituationsQuery(scope),
  ];
  setUpAll(
    () => registerFallbackValue(
      const AgentSqlExecuteRequest(agentId: 'a', sql: 'SELECT 1'),
    ),
  );
  setUp(() {
    transport = _Repository();
    events = AuthSessionEvents();
    gateway = CashbackQueryExecution(transport, _Tokens(), events);
    summaries = CashbackSummaryRepositoryImpl(gateway);
    details = CashbackDetailsRepositoryImpl(gateway);
  });
  tearDown(() async {
    await gateway.dispose();
    await events.dispose();
  });

  Map<String, dynamic> metadata() => {
    'ReferenceDate': '2026-12-08',
    'CollectedAt': '2026-12-08 10:00:00',
  };
  Map<String, dynamic> summaryRow(CashbackIndicator indicator) => {
    ...metadata(),
    'GroupingKind': 'total',
    'CodEmpresa': null,
    'CodFilial': null,
    'Ano': null,
    'Mes': null,
    'Category': null,
    for (final metric in CashbackCatalog.describe(indicator).metrics)
      metric.name: 0,
  };
  void respond(List<Map<String, dynamic>> rows, {int? count}) {
    when(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer(
      (_) async => Success(
        AgentSqlExecutionResult(rows: rows, rowCount: count ?? rows.length),
      ),
    );
  }

  for (final query in queries) {
    test(
      'should bind scope and return typed ${query.indicator.name} summary',
      () async {
        respond([summaryRow(query.indicator)]);
        final result = await summaries.load(execution: execution, query: query);
        expect(result.isSuccess(), isTrue);
        final request =
            verify(
                  () => transport.executeSql(
                    captureAny(),
                    cancelScope: any(named: 'cancelScope'),
                  ),
                ).captured.single
                as AgentSqlExecuteRequest;
        expect(request.agentId, 'agent');
        expect(request.requestingUserId, 'user');
        expect(request.namedParams['company0'], 1);
        expect(request.namedParams['branch0'], 2);
        expect(request.namedParams['company1'], 2);
        expect(request.namedParams['branch1'], 1);
        expect(request.namedParams.containsKey('agentId'), isFalse);
        expect(request.sql, isNot(contains('ROW_NUMBER')));
        expect(
          request.executeOptions!.maxRows,
          CashbackSql.summaryRowLimit(query),
        );
        expect(
          request.sql,
          contains('TOP ${request.executeOptions!.maxRows} '),
        );
        if (CashbackCatalog.describe(query.indicator).temporalKind !=
            CashbackTemporalKind.current) {
          expect(request.namedParams['endExclusive'], '2026-12-01');
        } else {
          expect(request.namedParams.containsKey('start'), isFalse);
        }
      },
    );
  }
  test(
    'should size summaries by branches, months and categories with a spare row',
    () {
      expect(queries.map(CashbackSql.summaryRowLimit).toList(), [
        7,
        4,
        7,
        4,
        7,
        19,
        22,
      ]);
      final acrossYears = CashbackFlowQuery(
        CashbackHistoryFilter(
          scope: scope,
          period: CashbackPeriod(
            start: DateTime(2026, 12, 31),
            end: DateTime(2027, 2),
          ),
        ),
      );
      expect(CashbackSql.summaryRowLimit(acrossYears), 13);
      expect(
        CashbackSql.summaryRowLimit(
          CashbackReviewQuery(
            CashbackReviewFilter(
              scope: scope,
              reasons: {CashbackReviewReason.nullBalance},
            ),
          ),
        ),
        4,
      );
    },
  );
  test('should reject summaries reaching the materialized cap instead of publishing partial totals', () async {
    final query = CashbackSituationsQuery(
      CashbackScope([
        for (var i = 1; i <= 100; i++) (companyId: 1, branchId: i),
      ]),
    );
    expect(CashbackSql.summaryRowLimit(query), 400);
    respond(List.generate(400, (_) => summaryRow(query.indicator)));
    final result = await summaries.load(execution: execution, query: query);
    expect(result.isError(), isTrue);
    expect(result.exceptionOrNull()!.message, contains('Incomplete aggregate'));
    expect(result.exceptionOrNull()!.context['maxRows'], 400);
  });
  test('should not dispatch invalid scope', () async {
    final result = await summaries.load(
      execution: execution,
      query: CashbackSituationsQuery(CashbackScope([])),
    );
    expect(result.exceptionOrNull(), isA<ValidationFailure>());
    verifyNever(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    );
  });
  test(
    'should preserve SQL errors and classify an absent optional table',
    () async {
      when(
        () =>
            transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
      ).thenAnswer(
        (_) async => const Failure(
          RpcFailure(
            message: "Table 'Customizado.Cashback' not found",
            userMessage: 'query failed',
            rpcCode: -32102,
            retryable: true,
          ),
        ),
      );
      final result = await summaries.load(
        execution: execution,
        query: queries.first,
      );
      final failure = result.exceptionOrNull()! as RpcFailure;
      expect(failure.reason, 'cashbackResourceUnavailable');
      expect(failure.isTransient, isFalse);
      expect(failure.message, contains('Customizado.Cashback'));
    },
  );
  test(
    'should not hide permission syntax or unrelated missing-object errors',
    () {
      for (final failure in [
        const RpcFailure(
          message: 'Syntax error',
          userMessage: '',
          rpcCode: -32102,
          retryable: false,
        ),
        const RpcFailure(
          message: "Table 'Other' not found",
          userMessage: '',
          rpcCode: -32102,
          retryable: false,
        ),
        const RpcFailure(
          message: "Table 'Cashback' not found",
          userMessage: '',
          rpcCode: -32002,
          retryable: false,
        ),
        const RpcFailure(
          message: "Table 'Cashback' not found",
          userMessage: '',
          rpcCode: -32102,
          retryable: false,
          context: {
            'agentSqlRpcErrorData': {'odbc_reason': 'invalid_policy'},
          },
        ),
      ]) {
        expect(
          CashbackFailureMapper.map(failure, CashbackIndicator.flow),
          same(failure),
        );
      }
    },
  );
  test('should classify a known missing column as incompatible', () {
    const failure = RpcFailure(
      message: "Column 'DataLiberacao' not found",
      userMessage: '',
      rpcCode: -32102,
      retryable: false,
    );
    expect(
      (CashbackFailureMapper.map(
        failure,
        CashbackIndicator.balance,
      ) as RpcFailure).reason,
      'cashbackIncompatibleSchema',
    );
  });
  test('should classify item-level batch failures with the same policy', () {
    const item = AgentSqlBatchExecutionItem(
      index: 0,
      ok: false,
      rows: [],
      rowCount: 0,
      errorPayload: {
        'code': -32102,
        'message': 'SQL execution failed',
        'data': {
          'reason': 'sql_execution_failed',
          'odbc_sql_state': '42S02',
        },
      },
    );
    final failure = AgentSqlBatchItemRpcFailureMapper.fromFailedItem(
      item: item,
      operation: 'cashback',
    );
    expect(
      (CashbackFailureMapper.map(
        failure,
        CashbackIndicator.balance,
      ) as RpcFailure).reason,
      'cashbackResourceUnavailable',
    );
  });
  test('should reject incomplete summary before publication', () async {
    respond([summaryRow(CashbackIndicator.flow)], count: 2);
    expect(
      (await summaries.load(
        execution: execution,
        query: queries.first,
      )).isError(),
      isTrue,
    );
  });
  test(
    'should reject malformed numeric data instead of showing zero',
    () async {
      respond([
        {...summaryRow(CashbackIndicator.flow), 'generated': 'invalid'},
      ]);
      expect(
        (await summaries.load(
          execution: execution,
          query: queries.first,
        )).isError(),
        isTrue,
      );
    },
  );
  test('should fence a result returned after logout', () async {
    final pending = Completer<AgentSqlExecutionResult>();
    when(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    ).thenAnswer((_) async => Success(await pending.future));
    final loading = summaries.load(execution: execution, query: queries.first);
    events.notifyInvalidated();
    await Future<void>.delayed(Duration.zero);
    pending.complete(
      AgentSqlExecutionResult(
        rows: [summaryRow(CashbackIndicator.flow)],
        rowCount: 1,
      ),
    );
    expect((await loading).exceptionOrNull(), isA<OperationCancelledFailure>());
  });
  test('should not start a cancelled request', () async {
    final cancel = AgentQueriesCancelScope()..cancelAll();
    final result = await summaries.load(
      execution: CashbackExecution(
        userId: 'user',
        agentId: 'agent',
        clientToken: 'test',
        cancelScope: cancel,
      ),
      query: queries.first,
    );
    expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
    verifyNever(
      () => transport.executeSql(any(), cancelScope: any(named: 'cancelScope')),
    );
  });
  test(
    'should return the count on an empty page and bind literal search',
    () async {
      respond([
        {...metadata(), 'TotalCount': 12, 'Rn': null},
      ]);
      final result = await details.loadCustomers(
        execution: execution,
        filter: CashbackCustomersFilter(
          balance: CashbackBalanceFilter(scope: scope),
          page: const CashbackPage(number: 2),
          search: "O'Brien%_",
        ),
      );
      expect(result.getOrNull()!.totalCount, 12);
      expect(result.getOrNull()!.items, isEmpty);
      final request =
          verify(
                () => transport.executeSql(
                  captureAny(),
                  cancelScope: any(named: 'cancelScope'),
                ),
              ).captured.single
              as AgentSqlExecuteRequest;
      expect(request.sql, isNot(contains("O'Brien")));
      expect(request.namedParams['search'], "%O'Brien!%!_%");
      expect(request.namedParams['startRow'], 21);
    },
  );
  test('should reject a truncated customer page', () async {
    respond([
      {...metadata(), 'TotalCount': 12, 'Rn': null},
    ]);
    final result = await details.loadCustomers(
      execution: execution,
      filter: CashbackCustomersFilter(
        balance: CashbackBalanceFilter(scope: scope),
      ),
    );
    expect(result.isError(), isTrue);
  });

  test(
    'should decode a customer page without exposing a phone number',
    () async {
      respond([
        {
          ...metadata(),
          'TotalCount': 1,
          'Rn': 1,
          'CodEmpresa': 1,
          'CodFilial': 2,
          'CodCliente': 10,
          'NomeCliente': 'Cliente',
          'ProximoVencimento': '2026-12-09',
          'ValorNoProximoVencimento': '12.50',
          'ValorAVencerNaJanela': '20.00',
          'ItensAVencer': 2,
          'TemCelular': 1,
        },
      ]);
      final result = await details.loadCustomers(
        execution: execution,
        filter: CashbackCustomersFilter(
          balance: CashbackBalanceFilter(scope: scope),
        ),
      );
      final page = result.getOrNull()!;
      expect(page.totalCount, 1);
      expect(page.items.single.nextExpiryAmount, 12.5);
      expect(page.items.single.hasMobile, isTrue);
      final request =
          verify(
                () => transport.executeSql(
                  captureAny(),
                  cancelScope: any(named: 'cancelScope'),
                ),
              ).captured.single
              as AgentSqlExecuteRequest;
      expect(request.sql, contains("COALESCE(c.Telefone,'')"));
      expect(request.sql, isNot(contains('c.Celular')));
    },
  );

  test(
    'should decode null-balance review items and bind reason filters',
    () async {
      respond([
        {
          ...metadata(),
          'TotalCount': 1,
          'Rn': 1,
          'CodEmpresa': 1,
          'CodFilial': 2,
          'CodCashback': 3,
          'Item': 1,
          'Motivo': 'nullBalance',
          'DataLiberacao': '2026-12-01',
          'DataValidade': null,
          'SaldoConciliado': null,
        },
      ]);
      final result = await details.loadReviewItems(
        execution: execution,
        filter: CashbackReviewPageFilter(
          review: CashbackReviewFilter(
            scope: scope,
            reasons: [CashbackReviewReason.nullBalance],
          ),
        ),
      );
      expect(result.getOrNull()!.items.single.balance, isNull);
      expect(
        result.getOrNull()!.items.single.reason,
        CashbackReviewReason.nullBalance,
      );
      final request =
          verify(
                () => transport.executeSql(
                  captureAny(),
                  cancelScope: any(named: 'cancelScope'),
                ),
              ).captured.single
              as AgentSqlExecuteRequest;
      expect(request.namedParams['reason0'], 'nullBalance');
      expect(request.sql, contains('ROW_NUMBER()'));
    },
  );

  test(
    'should map real SQL Server object errors without mapping syntax errors',
    () {
      const absent = RpcFailure(
        message: 'SQL validation failed',
        userMessage: 'query failed',
        rpcCode: -32101,
        retryable: false,
        technicalMessage: "State: 42S02, Native error: 208, Message: Invalid object name 'Customizado.Cashback'.",
        context: {
          'agentSqlRpcErrorData': {
            'odbc_native_code': 208,
            'odbc_sql_state': '42S02',
          },
        },
      );
      expect(
        (CashbackFailureMapper.map(
          absent,
          CashbackIndicator.flow,
        ) as RpcFailure).reason,
        'cashbackResourceUnavailable',
      );
      const syntax = RpcFailure(
        message: 'SQL validation failed',
        userMessage: 'query failed',
        rpcCode: -32101,
        retryable: false,
        technicalMessage: "Incorrect syntax near the keyword 'CURRENT'.",
        context: {
          'agentSqlRpcErrorData': {
            'odbc_native_code': 156,
            'odbc_sql_state': '42000',
          },
        },
      );
      expect(
        CashbackFailureMapper.map(syntax, CashbackIndicator.flow),
        same(syntax),
      );
    },
  );
  test('should use forced refresh and keep estimates labelled', () async {
    respond([summaryRow(CashbackIndicator.expiryEstimate)]);
    final result = await summaries.load(
      execution: const CashbackExecution(
        userId: 'user',
        agentId: 'agent',
        clientToken: 'test',
        forceRefresh: true,
      ),
      query: CashbackExpiryEstimateQuery(history),
    );
    expect(result.getOrNull()!.metadata.requiresBusinessValidation, isTrue);
    final request =
        verify(
              () => transport.executeSql(
                captureAny(),
                cancelScope: any(named: 'cancelScope'),
              ),
            ).captured.single
            as AgentSqlExecuteRequest;
    expect(request.skipTransportCache, isTrue);
  });
  test(
    'should retain disjoint maturity buckets and per-scope distinct counts',
    () {
      final sql = CashbackSql.summary(
        CashbackBalanceQuery(CashbackBalanceFilter(scope: scope)),
      ).sql;
      expect(sql, contains('DATEADD(day,8,Hoje)'));
      expect(sql, contains('DATEADD(day,31,Hoje)'));
      expect(sql, contains('COUNT(DISTINCT CASE'));
      final cohort = CashbackSql.summary(
        CashbackCohortQuery(CashbackCohortFilter(history: history)),
      ).sql;
      expect(cohort, contains('COUNT(DISTINCT CodCliente)'));
      expect(cohort, contains('DATEADD(day,P.Dias,i.InicioUso)<=P.Hoje'));
    },
  );
}
