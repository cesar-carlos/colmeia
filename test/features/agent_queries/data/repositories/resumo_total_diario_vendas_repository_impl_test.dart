import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_total_diario_vendas_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_total_diario_vendas_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

import '../facts/memory_agent_query_facts_store.dart';

class _MockAgentQueriesRepository extends Mock
    implements AgentQueriesRepository {}

void main() {
  late _MockAgentQueriesRepository agentQueriesRepository;
  late ResumoTotalDiarioVendasRepositoryImpl repository;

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
    repository = ResumoTotalDiarioVendasRepositoryImpl(agentQueriesRepository);
  });

  group('daily completeness', () {
    final filter = ResumoTotalDiarioVendasFilter(
      dataVendaInicio: DateTime(2026, 4),
      dataVendaFim: DateTime(2026, 4, 30),
    );
    final rows = List.generate(
      120,
      (i) => <String, dynamic>{
        'CodEmpresa': 1,
        'CodFilial': 1 + i ~/ 30,
        'DataVenda': '2026-04-${(i % 30 + 1).toString().padLeft(2, '0')}',
        'QtdVendas': 1,
        'ValorTotalDiarioVenda': 10.0,
      },
    );

    test(
      'all 120 branch-days replace obsolete daily facts and are reused',
      () async {
        final cached = CachingResumoTotalDiarioVendasRepositoryImpl(
          delegate: repository,
          factsStore: memoryAgentQueryFactsStore(),
          clock: () => DateTime(2026, 5),
        );
        final key = cached.strategy.storageKey(
          userId: 'u',
          agentId: 'a',
          bucketId: '2026-04-01',
          rangeFilter: filter,
        );
        await cached.factsStore.writePayload(
          storageKey: key,
          payload: cached.strategy.encodePayload([]),
          schemaVersion: 1,
        );
        when(() => agentQueriesRepository.executeSql(any())).thenAnswer((
          invocation,
        ) async {
          final request =
              invocation.positionalArguments.single as AgentSqlExecuteRequest;
          expect(request.namedParams['dataVendaInicio'], '2026-04-01');
          expect(request.namedParams['dataVendaFim'], '2026-04-30');
          final cap = request.executeOptions!.maxRows!;
          expect(request.sql, contains('SELECT TOP $cap'));
          expect(cap, greaterThan(rows.length));
          return Success(
            AgentSqlExecutionResult(rows: rows, rowCount: rows.length),
          );
        });
        for (var pass = 0; pass < 2; pass++) {
          final result = await cached.load(
            userId: 'u',
            agentId: 'a',
            filter: filter,
          );
          final sales = result.getOrThrow();
          expect(sales, hasLength(120));
          expect(
            sales.fold<double>(
              0,
              (sum, row) => sum + row.valorTotalDiarioVenda,
            ),
            1200,
          );
        }
        verify(() => agentQueriesRepository.executeSql(any())).called(1);
      },
    );

    for (final capped in [false, true]) {
      test(
        'rejects ${capped ? 'capped' : 'mismatched'} results before caching any days',
        () async {
          final cached = CachingResumoTotalDiarioVendasRepositoryImpl(
            delegate: repository,
            factsStore: memoryAgentQueryFactsStore(),
            clock: () => DateTime(2026, 5),
          );
          final response = capped
              ? List.filled(
                  AgentQueriesBoundedResultMaxRows.resumoTotalDiarioVendas,
                  rows.first,
                )
              : rows.take(100).toList();
          when(() => agentQueriesRepository.executeSql(any())).thenAnswer(
            (_) async => Success(
              AgentSqlExecutionResult(
                rows: response,
                rowCount: capped ? response.length : rows.length,
              ),
            ),
          );
          final result = await cached.load(
            userId: 'u',
            agentId: 'a',
            filter: filter,
          );
          expect(result.exceptionOrNull(), isA<UnknownFailure>());
          expect(
            await cached.factsStore.readPayload(
              storageKey: cached.strategy.storageKey(
                userId: 'u',
                agentId: 'a',
                bucketId: '2026-04-01',
                rangeFilter: filter,
              ),
            ),
            isNull,
          );
        },
      );
    }
  });

  test('returns validation failure when date range is invalid', () async {
    final result = await repository.load(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime.utc(2026, 4, 30),
        dataVendaFim: DateTime.utc(2026, 4),
      ),
    );

    check(result.isError()).isTrue();
    check(result.exceptionOrNull()).isA<ValidationFailure>();
    verifyNever(() => agentQueriesRepository.executeSql(any()));
  });

  test('builds request and maps rows for the report query', () async {
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer(
      (_) async => const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(
          rows: <Map<String, dynamic>>[
            <String, dynamic>{
              'CodEmpresa': 1,
              'CodFilial': 6,
              'DataVenda': '2026-04-08',
              'QtdVendas': 5,
              'ValorTotalDiarioVenda': 200.25,
            },
          ],
          rowCount: 1,
        ),
      ),
    );

    final result = await repository.load(
      userId: 'user-1',
      agentId: ' agent-1 ',
      clientToken: ' token-123 ',
      filter: ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime.utc(2026),
        dataVendaFim: DateTime.utc(2026, 12, 31),
      ),
    );

    check(result.isSuccess()).isTrue();
    final rows = result.getOrNull()!;
    check(rows).has((it) => it.length, 'length').equals(1);
    check(rows.single.codEmpresa).equals(1);
    check(rows.single.codFilial).equals(6);
    check(rows.single.qtdVendas).equals(5);
    check(rows.single.valorTotalDiarioVenda).equals(200.25);

    final capturedRequest =
        verify(
              () => agentQueriesRepository.executeSql(captureAny()),
            ).captured.single
            as AgentSqlExecuteRequest;
    check(capturedRequest.trimmedAgentId).equals('agent-1');
    check(capturedRequest.trimmedClientToken).equals('token-123');
    check(capturedRequest.useRelay).isTrue();
    check(capturedRequest.relayMode).equals(AgentSqlRelayMode.unary);
    check(capturedRequest.skipTransportCache).isTrue();
    check(capturedRequest.executeOptions!.preferDbStreaming).equals(false);
    check(capturedRequest.bridgeTimeoutMs).equals(120000);
    check(capturedRequest.executeOptions!.executionMode?.name).equals(
      'preserve',
    );
    check(capturedRequest.executeOptions!.maxRows).equals(
      AgentQueriesBoundedResultMaxRows.resumoTotalDiarioVendas,
    );
    check(capturedRequest.namedParams['dataVendaInicio']).equals('2026-01-01');
    check(capturedRequest.namedParams['dataVendaFim']).equals('2026-12-31');
    check(capturedRequest.namedParams.length).equals(5);
    check(capturedRequest.sql).contains('ResumoTotalDiarioVendasInner');
    check(capturedRequest.sql).contains(
      'pv.DataVenda >= CAST(:dataVendaInicio AS DATE)',
    );
    check(capturedRequest.sql).contains(
      'DATEADD(day, 1, CAST(:dataVendaFim AS DATE))',
    );
    check(capturedRequest.sql).contains('pv.Origem = :origem');
    check(capturedRequest.sql).contains(
      "COALESCE(tos.GeraFinanceiro, 'N') = :geraFinanceiro",
    );
    check(capturedRequest.sql).contains('tos.CodEmpresa = pv.CodEmpresa');
    check(capturedRequest.sql).contains(
      'tos.CodTipoOperacaoSaida = pv.CodTipoOperacaoSaida',
    );
    check(
      capturedRequest.sql.contains('tos.CodFilial = pv.CodFilial'),
    ).isFalse();
    check(
      capturedRequest.sql.contains(
        'CAST(pv.DataVenda AS DATE) BETWEEN :dataVendaInicio',
      ),
    ).isFalse();
    check(capturedRequest.sql.contains('WHERE pv.DataVenda BETWEEN')).isFalse();
    expect(capturedRequest.sql, isNot(contains(':codEmpresa')));
  });
}
