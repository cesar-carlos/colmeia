import 'package:colmeia/features/client_agents/data/datasources/client_agents_local_datasource.dart';
import 'package:colmeia/features/client_agents/data/models/client_agent_profile_dto.dart';
import 'package:colmeia/features/client_agents/data/models/online_agent_dto.dart';
import 'package:colmeia/features/client_agents/data/models/online_agents_response_dto.dart';
import 'package:colmeia/features/client_agents/data/repositories/client_agents_repository_cache_support.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../agent_queries/data/facts/memory_agent_query_facts_store.dart';

void main() {
  const fresh = ClientAgentsRepositoryCacheSupport.onlineStatusMaxAge;
  const offline =
      ClientAgentsRepositoryCacheSupport.onlineStatusOfflineFallbackMaxAge;
  late MemoryAppCacheStore memory;
  late ClientAgentsLocalDataSource local;
  late ClientAgentsRepositoryCacheSupport support;

  setUp(() {
    memory = MemoryAppCacheStore();
    local = ClientAgentsLocalDataSource(memory);
    support = ClientAgentsRepositoryCacheSupport(local);
  });

  ClientAgentProfileDto profile(String id, [bool? online = true]) =>
      ClientAgentProfileDto(
        agentId: id,
        name: id,
        status: 'active',
        createdAt: DateTime(2026),
        updatedAt: DateTime(2026),
        isHubConnected: online,
      );

  Future<void> update(List<ClientAgentProfileDto> page) => support
      .persistHubPresenceCacheFromProfiles(userId: 'user', profiles: page);

  Future<Set<String>?> read([Duration maxAge = fresh]) =>
      support.readOnlineAgentIds(userId: 'user', maxAge: maxAge);

  test(
    'a new page does not renew older agents or discard the offline window',
    () async {
      final old = DateTime.now().subtract(const Duration(days: 6));
      await local.saveOnlineAgents(
        userId: 'user',
        payload: OnlineAgentsResponseDto(
          agents: [
            OnlineAgentDto(agentId: 'a', connectedAt: old, lastSeenAt: old),
          ],
          count: 1,
        ),
      );
      expect(await read(), isNull);
      await update([profile('b'), profile('a', null)]);
      expect(await read(), {'b'});
      expect(await read(offline), {'a', 'b'});
      final current = await local.readOnlineAgents(
        userId: 'user',
        maxAge: fresh,
      );
      expect(current!.count, 1);
      expect(current.agents.single.agentId, 'b');
      await update([profile('a')]);
      expect(await read(), {'a', 'b'});
    },
  );

  test(
    'age filtering cannot hide duplicate IDs or an inconsistent count',
    () async {
      final now = DateTime.now();
      for (final duplicate in [false, true]) {
        await local.saveOnlineAgents(
          userId: 'user',
          payload: OnlineAgentsResponseDto(
            agents: [
              OnlineAgentDto(agentId: 'a', lastSeenAt: now),
              OnlineAgentDto(
                agentId: duplicate ? 'a' : 'b',
                lastSeenAt: now.subtract(const Duration(days: 2)),
              ),
            ],
            count: duplicate ? 2 : 1,
          ),
        );
        expect(await read(), isNull);
      }
    },
  );

  test('merging drops expired and impossible observations', () async {
    final now = DateTime.now();
    await local.saveOnlineAgents(
      userId: 'user',
      payload: OnlineAgentsResponseDto(
        agents: [
          OnlineAgentDto(
            agentId: 'old',
            lastSeenAt: now.subtract(const Duration(days: 8)),
          ),
          OnlineAgentDto(
            agentId: 'future',
            lastSeenAt: now.add(const Duration(days: 1)),
          ),
          const OnlineAgentDto(agentId: 'undated'),
        ],
        count: 3,
      ),
    );
    await update([profile('current')]);
    expect(await read(), {'current'});
    expect(await read(offline), {'current'});
    expect((await local.readOnlineAgents(userId: 'user'))!.count, 1);
  });

  test(
    'simultaneous pages from separate repositories retain every online agent',
    () async {
      final other = ClientAgentsRepositoryCacheSupport(
        ClientAgentsLocalDataSource(memory),
      );
      await Future.wait([
        update([profile('a')]),
        other.persistHubPresenceCacheFromProfiles(
          userId: 'user',
          profiles: [profile('b')],
        ),
        update([profile('c')]),
      ]);
      expect(await read(), {'a', 'b', 'c'});
    },
  );

  test('an overlapping page cannot restore a disconnected agent', () async {
    await update([profile('a'), profile('b')]);
    await Future.wait([
      update([profile('a', false)]),
      update([profile('c'), profile('b', null)]),
    ]);
    expect(await read(), {'b', 'c'});
    expect(await read(offline), {'b', 'c'});
  });

  test('missing flags leave both the stored observations and their timestamp intact', () async {
    await update([profile('a')]);
    memory.writes.clear();
    await update([profile('a', null)]);
    expect(memory.writes, isEmpty);
    expect(await read(), {'a'});
    await update([profile('a', false)]);
    expect(await read(), isEmpty);
  });
}
