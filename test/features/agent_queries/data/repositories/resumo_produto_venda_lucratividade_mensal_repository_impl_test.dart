import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_produto_venda_lucratividade_mensal_sql.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_produto_venda_lucratividade_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _MockAgentQueriesRepository extends Mock
    implements AgentQueriesRepository {}

void main() {
  late _MockAgentQueriesRepository agentQueriesRepository;
  late ResumoProdutoVendaLucratividadeMensalRepositoryImpl repository;

  final periodStart = DateTime(2026);
  final periodEnd = DateTime(2026, 3, 31);

  const validRow = <String, dynamic>{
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
  };
  const limit =
      AgentQueriesBoundedResultMaxRows.resumoProdutoVendaLucratividadeMensal;

  setUpAll(() {
    registerFallbackValue(
      const AgentSqlExecuteRequest(
        agentId: 'fallback-agent',
        sql: 'SELECT 1',
      ),
    );
  });

  setUp(() {
    agentQueriesRepository = _MockAgentQueriesRepository();
    repository = ResumoProdutoVendaLucratividadeMensalRepositoryImpl(
      agentQueriesRepository,
    );
  });

  for (final (reason, count, declared) in [
    ('the declared count differs', 1, 2),
    ('the row limit is reached', limit, limit),
  ]) {
    test(
      'should reject incomplete results when $reason',
      () async {
        when(() => agentQueriesRepository.executeSql(any())).thenAnswer(
          (_) async => Success(
            AgentSqlExecutionResult(
              rows: List.filled(count, validRow),
              rowCount: declared,
            ),
          ),
        );

        final result = await repository.loadAll(
          userId: 'user-1',
          agentId: 'agent-1',
          filter: ResumoProdutoVendaLucratividadeMensalFilter(
            dataVendaInicio: periodStart,
            dataVendaFim: DateTime(2026, 1, 31),
          ),
        );

        final failure = result.exceptionOrNull();
        expect(failure, isA<UnknownFailure>());
        expect(failure!.context['receivedRows'], count);
        expect(failure.context['maxRows'], limit);
        verify(() => agentQueriesRepository.executeSql(any())).called(1);
      },
    );
  }

  for (final shortRetry in [false, true]) {
    test(
      'should split a capped monthly report at a year boundary (short retry: $shortRetry)',
      () async {
        final ranges = <String>[];
        when(() => agentQueriesRepository.executeSql(any())).thenAnswer((
          invocation,
        ) async {
          final request =
              invocation.positionalArguments.single as AgentSqlExecuteRequest;
          final params = request.namedParams;
          ranges.add(
            [params['dataVendaInicio'], params['dataVendaFim']].join('/'),
          );
          expect(params['origem'], 'Venda');
          expect(request.clientToken, 'token');
          final firstMonth = ranges.length == 2;
          final count = ranges.length == 1
              ? limit
              : shortRetry
              ? 1
              : limit ~/ 2 + 1;
          final rows = List.generate(
            count,
            (i) => <String, dynamic>{
              ...validRow,
              'CodFilial': i + 1,
              'Ano': firstMonth ? 2025 : 2026,
              'Mes': firstMonth ? 12 : 1,
              'AnoMes': firstMonth ? '2025/12' : '2026/01',
            },
          );
          return Success(
            AgentSqlExecutionResult(rows: rows, rowCount: rows.length),
          );
        });
        final result = await repository.loadAll(
          userId: 'user-1',
          agentId: 'agent-1',
          clientToken: 'token',
          filter: ResumoProdutoVendaLucratividadeMensalFilter(
            dataVendaInicio: DateTime(2025, 12, 15),
            dataVendaFim: DateTime(2026, 1, 20),
            origem: 'Venda',
          ),
        );
        expect(ranges, [
          '2025-12-15/2026-01-20',
          '2025-12-15/2025-12-31',
          '2026-01-01/2026-01-20',
        ]);
        if (shortRetry) {
          expect(result.exceptionOrNull(), isA<UnknownFailure>());
        } else {
          final rows = result.getOrThrow();
          expect(rows, hasLength(limit + 2));
          expect(rows.take(3).map((r) => (r.codFilial, r.anoMes)), [
            (1, '2025/12'),
            (1, '2026/01'),
            (2, '2025/12'),
          ]);
        }
      },
    );
  }

  test('returns validation failure when filter is invalid', () async {
    final result = await repository.loadAll(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: ResumoProdutoVendaLucratividadeMensalFilter(
        dataVendaInicio: periodEnd,
        dataVendaFim: periodStart,
      ),
    );

    check(result.isError()).isTrue();
    check(result.exceptionOrNull()).isA<ValidationFailure>();
    verifyNever(() => agentQueriesRepository.executeSql(any()));
  });

  test('returns empty list when agent returns no rows', () async {
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer(
      (_) async => const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(rows: <Map<String, dynamic>>[], rowCount: 0),
      ),
    );

    final result = await repository.loadAll(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: ResumoProdutoVendaLucratividadeMensalFilter(
        dataVendaInicio: periodStart,
        dataVendaFim: periodEnd,
      ),
    );

    check(result.isSuccess()).isTrue();
    check(result.getOrThrow()).isEmpty();
    // Empty unary success triggers one retry.
    verify(() => agentQueriesRepository.executeSql(any())).called(2);
  });

  test('retries once when first unary response is empty', () async {
    var calls = 0;
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer((_) async {
      calls++;
      if (calls == 1) {
        return const Success<AgentSqlExecutionResult, AppFailure>(
          AgentSqlExecutionResult(rows: <Map<String, dynamic>>[], rowCount: 0),
        );
      }
      return const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(
          rows: <Map<String, dynamic>>[
            validRow,
          ],
          rowCount: 1,
        ),
      );
    });

    final result = await repository.loadAll(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: ResumoProdutoVendaLucratividadeMensalFilter(
        dataVendaInicio: periodStart,
        dataVendaFim: periodEnd,
      ),
    );

    check(result.isSuccess()).isTrue();
    check(result.getOrThrow()).length.equals(1);
    check(result.getOrThrow().single.valorTotalItem).equals(200);
    verify(() => agentQueriesRepository.executeSql(any())).called(2);
  });

  test('execute sends correct SQL, dates, and options', () async {
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer(
      (_) async => const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(
          rows: <Map<String, dynamic>>[
            <String, dynamic>{
              'CodEmpresa': 1,
              'CodFilial': 1,
              'Ano': 2026,
              'Mes': 1,
              'AnoMes': '2026/01',
              'QtdVendas': 1,
              'QtdItensVendido': 1,
              'ValorTotalCustoMedio': 1,
              'CustoReposicao': 1,
              'PontoEquilibrio': 0,
              'ValorTotalItem': 2,
            },
          ],
          rowCount: 1,
        ),
      ),
    );

    await repository.loadAll(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: ResumoProdutoVendaLucratividadeMensalFilter(
        dataVendaInicio: periodStart,
        dataVendaFim: periodEnd,
      ),
    );

    final captured =
        verify(
              () => agentQueriesRepository.executeSql(captureAny()),
            ).captured.single
            as AgentSqlExecuteRequest;

    check(captured.sql).equals(ResumoProdutoVendaLucratividadeMensalSql.query);
    check(captured.namedParams['dataVendaInicio']).equals('2026-01-01');
    check(captured.namedParams['dataVendaFim']).equals('2026-03-31');
    check(captured.namedParams['origem']).equals('FrenteLoja');
    check(captured.namedParams.containsKey('startRow')).isFalse();
    check(captured.executeOptions?.maxRows).equals(
      AgentQueriesBoundedResultMaxRows.resumoProdutoVendaLucratividadeMensal,
    );
    check(captured.executeOptions?.sqlTimeoutMs).equals(108000);
    check(captured.executeOptions?.executionMode).equals(
      AgentSqlExecutionMode.preserve,
    );
    check(captured.executeOptions?.preferDbStreaming).equals(false);
    check(captured.useRelay).isTrue();
    check(captured.relayMode).equals(AgentSqlRelayMode.unary);
    check(captured.skipTransportCache).isTrue();
  });

  test('maps rows to entities correctly', () async {
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer(
      (_) async => const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(
          rows: <Map<String, dynamic>>[
            <String, dynamic>{
              'CodEmpresa': 1,
              'CodFilial': 2,
              'Ano': 2026,
              'Mes': 3,
              'AnoMes': '2026/03',
              'QtdVendas': 42,
              'QtdItensVendido': 150,
              'ValorTotalCustoMedio': 3000,
              'CustoReposicao': 2500,
              'PontoEquilibrio': 0,
              'ValorTotalItem': 5000,
            },
          ],
          rowCount: 1,
        ),
      ),
    );

    final result = await repository.loadAll(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: ResumoProdutoVendaLucratividadeMensalFilter(
        dataVendaInicio: periodStart,
        dataVendaFim: periodEnd,
      ),
    );

    check(result.isSuccess()).isTrue();
    final rows = result.getOrThrow();
    check(rows.length).equals(1);
    final row = rows.single;
    check(row.codEmpresa).equals(1);
    check(row.codFilial).equals(2);
    check(row.ano).equals(2026);
    check(row.mes).equals(3);
    check(row.anoMes).equals('2026/03');
    check(row.qtdVendas).equals(42);
    check(row.qtdItensVendido).equals(150);
    check(row.valorTotalCustoMedio).equals(3000);
    check(row.valorTotalItem).equals(5000);
    // percentualCustoSobreVenda: (custoReposicao / valorTotalItem) * 100 = 50
    check(row.percentualCustoSobreVenda).equals(50);
    check(row.margemLucroBrutoPercent).equals(50);
    check(row.markupSobreCustoPercent).equals(100);
  });
}
