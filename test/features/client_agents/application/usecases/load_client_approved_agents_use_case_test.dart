import 'package:colmeia/features/client_agents/application/usecases/load_client_approved_agents_use_case.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_catalog_status.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agent.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_result.dart';
import 'package:colmeia/features/client_agents/domain/repositories/client_agents_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _Repository extends Mock implements ClientAgentsRepository {}

void main() {
  setUpAll(() => registerFallbackValue(const PaginatedQuery()));

  test('should report the effective size for a complete single page', () async {
    final repository = _Repository();
    when(
      () => repository.loadApprovedAgents(
        userId: 'user',
        query: any(named: 'query'),
      ),
    ).thenAnswer(
      (_) async => const Success(
        PaginatedResult<ClientAgent>(
          items: [],
          count: 0,
          total: 0,
          page: 1,
          pageSize: 20,
        ),
      ),
    );
    final result = await LoadClientApprovedAgentsUseCase(repository)(
      userId: 'user',
      query: const PaginatedQuery(pageSize: 50),
    );
    expect(result.getOrThrow().pageSize, 20);
    expect(result.getOrThrow().isResultTruncated, isFalse);
  });

  for (final all in [true, false]) {
    test(
      'should refresh only the first page and expose truncation when loading all pages ($all)',
      () async {
        final repository = _Repository();
        final calls = <(int, bool)>[];
        final agent = ClientAgent(
          agentId: 'a',
          name: 'Agent A',
          catalogStatus: AgentCatalogStatus.active,
          connectionStatus: AgentConnectionStatus.online,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        );
        when(
          () => repository.loadApprovedAgents(
            userId: 'user',
            query: any(named: 'query'),
            refresh: any(named: 'refresh'),
          ),
        ).thenAnswer((invocation) async {
          final page =
              (invocation.namedArguments[#query] as PaginatedQuery).page;
          calls.add((page, invocation.namedArguments[#refresh] as bool));
          return Success(
            PaginatedResult(
              items: [agent],
              count: 1,
              total: 2,
              page: page,
              pageSize: 1,
              isStaleCache: page > 1,
            ),
          );
        });

        final result = await LoadClientApprovedAgentsUseCase(repository)(
          userId: 'user',
          query: const PaginatedQuery(pageSize: 50),
          refresh: true,
          loadAllPages: all,
        );
        final page = result.getOrThrow();
        expect(calls, [(1, true), if (all) (2, false)]);
        expect(page.items, [agent]);
        expect(page.count, 1);
        expect(page.total, 2);
        expect(page.isStaleCache, all);
        expect(page.isResultTruncated, all);
      },
    );
  }
}
