import 'dart:async';

import 'package:colmeia/features/client_agents/data/datasources/client_agents_local_datasource.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_remote_datasource.dart';
import 'package:colmeia/features/client_agents/data/models/client_approved_agent_detail_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_approved_agents_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/owner_approved_clients_response_dto.dart';
import 'package:colmeia/features/client_agents/data/repositories/client_agents_repository_impl.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../../agent_queries/data/facts/memory_agent_query_facts_store.dart';

class _Remote extends Mock implements ClientAgentsRemoteDataSource {}

void main() {
  const user = 'user-1';
  const otherUser = 'user-1_p2';
  const agent = 'agent-1';
  const otherAgent = 'agent-10';
  const query = PaginatedQuery(page: 3, pageSize: 5);
  final agents = ClientApprovedAgentsResponseDto.fromJson({
    'agents': [
      {
        'agentId': agent,
        'name': 'Agent',
        'status': 'active',
        'createdAt': '2026-01-01T00:00:00Z',
        'updatedAt': '2026-01-01T00:00:00Z',
      },
    ],
  });
  final detail = ClientApprovedAgentDetailResponseDto(
    agent: agents.agents.single,
  );
  final clients = OwnerApprovedClientsResponseDto.fromJson({
    'clients': [
      {'clientId': 'client', 'clientName': 'Client'},
    ],
  });
  final offline = DioException(
    requestOptions: RequestOptions(path: '/agents'),
    type: DioExceptionType.connectionError,
  );
  late _Remote remote;
  late ClientAgentsLocalDataSource local;
  late ClientAgentsRepositoryImpl repository;

  setUpAll(() => registerFallbackValue(const PaginatedQuery()));
  setUp(() async {
    remote = _Remote();
    local = ClientAgentsLocalDataSource(MemoryAppCacheStore());
    repository = ClientAgentsRepositoryImpl(
      remoteDataSource: remote,
      localDataSource: local,
    );
    for (final id in [user, otherUser]) {
      await local.saveApprovedAgents(
        userId: id,
        query: const PaginatedQuery(),
        payload: agents,
      );
      await local.saveApprovedAgents(
        userId: id,
        query: query,
        search: 'foo',
        status: 'active',
        payload: agents,
      );
      await local.saveApprovedAgentDetail(
        userId: id,
        agentId: agent,
        payload: detail,
      );
      for (final a in [agent, otherAgent]) {
        await local.saveOwnerApprovedClients(
          userId: id,
          agentId: a,
          payload: clients,
        );
      }
    }
    when(() => remote.fetchApprovedAgentDetailOrNull(agent))
        .thenAnswer((_) async => null);
    when(
      () => remote.fetchApprovedAgents(
        query: any(named: 'query'),
        search: any(named: 'search'),
        status: any(named: 'status'),
        refresh: any(named: 'refresh'),
      ),
    ).thenThrow(offline);
    when(
      () => remote.fetchApprovedClientsForManagedAgent(
        agentId: any(named: 'agentId'),
      ),
    ).thenThrow(offline);
    when(
      () => remote.revokeManagedAgentClientAccess(
        agentId: agent,
        clientId: 'client',
      ),
    ).thenAnswer((_) async {});
  });

  Future<void> unlink() async {
    final result = await repository.probeApprovedAgentLink(
      userId: user,
      agentId: agent,
    );
    expect(result.getOrThrow().isLinked, isFalse);
  }

  Future<void> revoke() async {
    final result = await repository.revokeOwnerClientAccess(
      userId: user,
      agentId: ' $agent ',
      clientId: ' client ',
    );
    expect(result.isSuccess(), isTrue);
  }

  Future<bool> hasPage(String id) async =>
      (await repository.loadApprovedAgents(
        userId: id,
        query: query,
        search: 'foo',
        status: 'active',
        includeOnlineStatus: false,
      )).getOrNull()?.items.single.agentId ==
      agent;

  Future<bool> hasClient(String id, String a) async =>
      (await repository.loadOwnerApprovedClients(
        userId: id,
        agentId: a,
      )).getOrNull()?.single.clientId ==
      'client';

  Future<void> expectUnlinked() async {
    expect(await hasPage(user), isFalse);
    expect(
      await local.readApprovedAgents(
        userId: user,
        query: const PaginatedQuery(),
      ),
      isNull,
    );
    expect(
      await local.readApprovedAgentDetail(userId: user, agentId: agent),
      isNull,
    );
    expect(await hasPage(otherUser), isTrue);
    expect(await hasClient(user, agent), isTrue);
  }

  test('an absent detail must not fall back to a revoked profile', () async {
    final request = RequestOptions(path: '/agents/$agent');
    when(() => remote.fetchApprovedAgentById(agent)).thenThrow(
      DioException(
        requestOptions: request,
        type: DioExceptionType.badResponse,
        response: Response<void>(requestOptions: request, statusCode: 404),
      ),
    );
    final result = await repository.loadApprovedAgentById(
      userId: user,
      agentId: agent,
    );
    expect(result.isError(), isTrue);
    await expectUnlinked();
  });

  test('unlinking one agent must not cancel another link probe', () async {
    final pending = Completer<ClientApprovedAgentDetailResponseDto?>();
    when(() => remote.fetchApprovedAgentDetailOrNull(otherAgent))
        .thenAnswer((_) => pending.future);
    final loading = repository.probeApprovedAgentLink(
      userId: user,
      agentId: otherAgent,
    );
    await unlink();
    pending.complete(null);
    expect((await loading).getOrThrow().isLinked, isFalse);
  });

  test('a later confirmed link can populate the cache again', () async {
    await unlink();
    when(() => remote.fetchApprovedAgents(query: query))
        .thenAnswer((_) async => agents);
    final result = await repository.loadApprovedAgents(
      userId: user,
      query: query,
    );
    expect(result.getOrThrow().items.single.agentId, agent);
    expect(
      (await local.readApprovedAgents(userId: user, query: query))?.agentIds,
      {agent},
    );
  });

  test('a missing link removes every page and filter for its user', () async {
    expect(await hasPage(user), isTrue);
    await unlink();
    await expectUnlinked();
  });

  test(
    'a confirmed queued removal clears pages even if the refresh fails',
    () async {
      await repository.queueRemoveAccess(userId: user, agentIds: {agent});
      when(() => remote.removeAccess(agentIds: {agent}))
          .thenAnswer((_) async => {agent});
      final result = await repository.syncPendingActions(userId: user);
      expect(result.getOrThrow().successfulActionCount, 1);
      await expectUnlinked();
    },
  );

  test(
    'revoking a client removes only the matching owner and agent list',
    () async {
      expect(await hasClient(user, agent), isTrue);
      await revoke();
      expect(await hasClient(user, agent), isFalse);
      expect(await hasClient(user, otherAgent), isTrue);
      expect(await hasClient(otherUser, agent), isTrue);
      expect(await hasPage(user), isTrue);
    },
  );

  test(
    'transient probe and revoke failures preserve the offline lists',
    () async {
      when(() => remote.fetchApprovedAgentDetailOrNull(agent))
          .thenThrow(offline);
      when(
        () => remote.revokeManagedAgentClientAccess(
          agentId: agent,
          clientId: 'client',
        ),
      ).thenThrow(offline);
      expect(
        (await repository.probeApprovedAgentLink(
          userId: user,
          agentId: agent,
        )).isError(),
        isTrue,
      );
      expect(
        (await repository.revokeOwnerClientAccess(
          userId: user,
          agentId: agent,
          clientId: 'client',
        )).isError(),
        isTrue,
      );
      expect(await hasPage(user), isTrue);
      expect(await hasClient(user, agent), isTrue);
    },
  );

  test('a late list or detail cannot restore a removed link', () async {
    final page = Completer<ClientApprovedAgentsResponseDto>();
    final profile = Completer<ClientApprovedAgentDetailResponseDto>();
    when(() => remote.fetchApprovedAgents(query: query))
        .thenAnswer((_) => page.future);
    when(() => remote.fetchApprovedAgentById(agent))
        .thenAnswer((_) => profile.future);
    final loading = repository.loadApprovedAgents(userId: user, query: query);
    final reading = repository.loadApprovedAgentById(
      userId: user,
      agentId: agent,
    );
    await unlink();
    page.complete(agents);
    profile.complete(detail);
    expect((await loading).isError(), isTrue);
    expect((await reading).isError(), isTrue);
    expect(await local.readApprovedAgents(userId: user, query: query), isNull);
    await expectUnlinked();
  });

  test('a late owner response cannot restore revoked clients', () async {
    final response = Completer<OwnerApprovedClientsResponseDto>();
    when(() => remote.fetchApprovedClientsForManagedAgent(agentId: agent))
        .thenAnswer((_) => response.future);
    final loading = repository.loadOwnerApprovedClients(
      userId: user,
      agentId: agent,
    );
    await revoke();
    response.complete(clients);
    expect((await loading).isError(), isTrue);
    expect(
      await local.readOwnerApprovedClients(userId: user, agentId: agent),
      isNull,
    );
  });
}
