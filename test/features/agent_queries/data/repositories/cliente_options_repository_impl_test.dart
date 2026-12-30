import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/queries/cliente_options_sql.dart';
import 'package:colmeia/features/agent_queries/data/repositories/cliente_options_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/resumo_vendas_diarias_suggestion_sql_params.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cliente_options_filter.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _MockAgentQueriesRepository extends Mock
    implements AgentQueriesRepository {}

void main() {
  late _MockAgentQueriesRepository agentQueriesRepository;
  late ClienteOptionsRepositoryImpl repository;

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
    repository = ClienteOptionsRepositoryImpl(agentQueriesRepository);
  });

  Map<String, dynamic> customer(int id, {num total = 2}) => {
    'TotalCount': total,
    'CodCliente': id,
    'NomeCliente': 'Customer $id',
    'NomeMunicipio': 'Curitiba',
    'UFMunicipio': 'PR',
  };

  void respond(List<Map<String, dynamic>> rows, {int? rowCount}) {
    when(() => agentQueriesRepository.executeSql(any())).thenAnswer(
      (_) async => Success(
        AgentSqlExecutionResult(
          rows: rows,
          rowCount: rowCount ?? rows.length,
        ),
      ),
    );
  }

  for (final entry in <String, List<Map<String, dynamic>>>{
    'missing total row': [],
    'empty first page with matches': [
      {'TotalCount': 3, 'CodCliente': null},
    ],
    'truncated first page': [customer(1)],
    'null code among valid rows': [
      customer(1),
      {'TotalCount': 2},
    ],
    'conflicting totals': [customer(1), customer(2, total: 3)],
    'negative total': [
      {'TotalCount': -1},
    ],
    'fractional total': [customer(1, total: 1.5)],
    'customer with zero total': [customer(1, total: 0)],
    'duplicate empty rows': [
      {'TotalCount': 0},
      {'TotalCount': 0},
    ],
    'more rows than requested': [
      customer(1, total: 3),
      customer(2, total: 3),
      customer(3, total: 3),
    ],
  }.entries) {
    test(
      'rejects ${entry.key} instead of returning partial customers',
      () async {
        respond(entry.value);
        final result = await repository.loadPage(
          userId: 'user',
          agentId: 'agent',
          filter: const ClienteOptionsFilter(pageSize: 2),
        );

        expect(result.exceptionOrNull(), isA<UnknownFailure>());
        verify(() => agentQueriesRepository.executeSql(any())).called(1);
      },
    );
  }

  test('rejects inconsistent transport row counts', () async {
    respond([customer(1, total: 1)], rowCount: 2);
    final result = await repository.loadPage(
      userId: 'user',
      agentId: 'agent',
      filter: const ClienteOptionsFilter(),
    );
    expect(result.exceptionOrNull(), isA<UnknownFailure>());
  });

  test('maps a short final page and keeps the total beyond it', () async {
    respond([customer(3, total: 3)]);
    final last = await repository.loadPage(
      userId: 'user',
      agentId: 'agent',
      filter: const ClienteOptionsFilter(page: 2, pageSize: 2),
    );
    expect(last.getOrThrow().items.single.codCliente, 3);
    expect(last.getOrThrow().totalCount, 3);

    respond([
      {'totalcount': '3', 'codcliente': null},
    ]);
    final beyond = await repository.loadPage(
      userId: 'user',
      agentId: 'agent',
      filter: const ClienteOptionsFilter(page: 3, pageSize: 2),
    );
    expect(beyond.getOrThrow().items, isEmpty);
    expect(beyond.getOrThrow().totalCount, 3);
  });

  test('returns validation failure when page is invalid', () async {
    final result = await repository.loadPage(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: const ClienteOptionsFilter(page: 0),
    );

    check(result.isError()).isTrue();
    check(result.exceptionOrNull()).isA<ValidationFailure>();
    verifyNever(() => agentQueriesRepository.executeSql(any()));
  });

  test('returns validation failure when pageSize exceeds max', () async {
    final result = await repository.loadPage(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: const ClienteOptionsFilter(
        pageSize: ClienteOptionsFilter.maxPageSize + 1,
      ),
    );

    check(result.isError()).isTrue();
    check(result.exceptionOrNull()).isA<ValidationFailure>();
    verifyNever(() => agentQueriesRepository.executeSql(any()));
  });

  test('total zero returns empty items in one execute', () async {
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer(
      (_) async => const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(
          rows: <Map<String, dynamic>>[
            <String, dynamic>{
              'TotalCount': 0,
            },
          ],
          rowCount: 1,
        ),
      ),
    );

    final result = await repository.loadPage(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: const ClienteOptionsFilter(),
    );

    check(result.isSuccess()).isTrue();
    check(result.getOrThrow().totalCount).equals(0);
    check(result.getOrThrow().items).isEmpty();
    verify(() => agentQueriesRepository.executeSql(any())).called(1);
  });

  test(
    'single execute sends pagedQuery, pagination and search params',
    () async {
      respond([
        {'TotalCount': 0},
      ]);

      await repository.loadPage(
        userId: 'user-1',
        agentId: 'agent-1',
        filter: const ClienteOptionsFilter(
          searchTerm: 'acme',
          page: 2,
          pageSize: 10,
        ),
      );

      final captured =
          verify(
                () => agentQueriesRepository.executeSql(captureAny()),
              ).captured.single
              as AgentSqlExecuteRequest;

      check(captured.sql).equals(ClienteOptionsSql.pagedQuery);
      check(captured.namedParams.keys.toSet()).deepEquals(<String>{
        'searchPattern',
        'searchDigitsPattern',
        'startRow',
        'endRow',
      });
      check(captured.namedParams['searchDigitsPattern']).isNull();
      check(captured.namedParams['searchPattern']).equals('%acme%');
      check(captured.namedParams['startRow']).equals(11);
      check(captured.namedParams['endRow']).equals(20);
      check(captured.executeOptions?.maxRows).equals(501);
      check(captured.useRelay).isTrue();
    },
  );

  test('blank searchTerm sends match-all varchar searchPattern', () async {
    respond([
      {'TotalCount': 0},
    ]);

    await repository.loadPage(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: const ClienteOptionsFilter(searchTerm: '   '),
    );

    final captured =
        verify(
              () => agentQueriesRepository.executeSql(captureAny()),
            ).captured.single
            as AgentSqlExecuteRequest;
    check(captured.namedParams['searchPattern']).equals(
      ResumoVendasDiariasSuggestionSqlParams.matchAllLikePattern,
    );
  });

  test('searchTerm escapes LIKE metacharacters', () async {
    respond([
      {'TotalCount': 0},
    ]);

    await repository.loadPage(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: const ClienteOptionsFilter(searchTerm: 'a%b_c[d'),
    );

    final captured =
        verify(
              () => agentQueriesRepository.executeSql(captureAny()),
            ).captured.single
            as AgentSqlExecuteRequest;
    check(captured.namedParams['searchPattern']).equals('%a[%]b[_]c[[]d%');
  });

  test('maps rows with CodCliente to entities', () async {
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer(
      (_) async => const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(
          rows: <Map<String, dynamic>>[
            <String, dynamic>{
              'TotalCount': 1,
              'CodCliente': 10,
              'NomeCliente': 'ACME LTDA',
              'NomeFantasia': 'ACME',
              'CNPJ_CPF': '123',
              'NomeMunicipio': 'Curitiba',
              'UFMunicipio': 'PR',
              'CodigoIBGE': '4106902',
            },
          ],
          rowCount: 1,
        ),
      ),
    );

    final result = await repository.loadPage(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: const ClienteOptionsFilter(),
    );

    check(result.isSuccess()).isTrue();
    check(result.getOrThrow().totalCount).equals(1);
    check(result.getOrThrow().items.single.codCliente).equals(10);
    check(result.getOrThrow().items.single.codigoIbge).equals('4106902');
    check(
      result.getOrThrow().items.single.displayLabel,
    ).equals('ACME LTDA (ACME)');
  });

  test('returns UnknownFailure when row shape is invalid', () async {
    when(
      () => agentQueriesRepository.executeSql(any()),
    ).thenAnswer(
      (_) async => const Success<AgentSqlExecutionResult, AppFailure>(
        AgentSqlExecutionResult(
          rows: <Map<String, dynamic>>[
            <String, dynamic>{
              'TotalCount': 1,
              'CodCliente': 1,
            },
          ],
          rowCount: 1,
        ),
      ),
    );

    final result = await repository.loadPage(
      userId: 'user-1',
      agentId: 'agent-1',
      filter: const ClienteOptionsFilter(),
    );

    check(result.isError()).isTrue();
    check(result.exceptionOrNull()).isA<UnknownFailure>();
  });
}
