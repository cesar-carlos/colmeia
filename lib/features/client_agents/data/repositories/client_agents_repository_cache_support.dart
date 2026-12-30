import 'package:colmeia/features/agent_meta/domain/entities/agent_profile_snapshot.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/cache_refresh_lock.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_local_datasource.dart';
import 'package:colmeia/features/client_agents/data/hub_presence_synthesizer.dart';
import 'package:colmeia/features/client_agents/data/models/client_accessible_agent_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_agent_profile_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_approved_agent_detail_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_approved_agents_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/online_agent_dto.dart';
import 'package:colmeia/features/client_agents/data/models/online_agents_response_dto.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agents_list_page_size.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';

/// Shared local-cache helpers for online presence and approved-agent snapshot
/// mirroring. Injected into the segregated repository implementations so hub
/// presence semantics stay consistent without duplicating the logic.
class ClientAgentsRepositoryCacheSupport {
  ClientAgentsRepositoryCacheSupport(this._localDataSource);

  static const Duration onlineStatusMaxAge = Duration(minutes: 1);

  /// When the hub cannot be reached, use cached online presence only if it is
  /// newer than this limit; otherwise treat presence as unknown.
  static const Duration onlineStatusOfflineFallbackMaxAge = Duration(days: 7);

  static const PaginatedQuery defaultRefreshQuery = PaginatedQuery(
    pageSize: kClientAgentsListPageSize,
  );

  final ClientAgentsLocalDataSource _localDataSource;
  static final CacheRefreshLock _presenceLocks = createCacheRefreshLock();

  /// Persists a synthetic `OnlineAgentsResponseDto` when [profiles] include
  /// `is_hub_connected`, merging into any existing presence snapshot so
  /// paginated loads do not wipe online ids from other pages.
  Future<void> persistHubPresenceCacheFromProfiles({
    required String userId,
    required Iterable<ClientAgentProfileDto> profiles,
  }) async {
    // Capture this page once, before waiting for other pages to finish.
    // Missing flags leave existing observations untouched.
    final updates = {
      for (final profile in profiles)
        if (profile.isHubConnected != null) profile.agentId: profile,
    };
    final pageDelta = synthesizeOnlineAgentsDtoFromProfiles(
      profiles: updates.values,
      stamp: DateTime.now(),
    );
    if (pageDelta == null) {
      return;
    }

    // Serialize the entire read-modify-write across repositories and tabs.
    await _presenceLocks.run('client-agents-presence-$userId', () async {
      final existing = await _localDataSource.readOnlineAgents(
        userId: userId,
        maxAge: onlineStatusOfflineFallbackMaxAge,
      );
      final merged = <OnlineAgentDto>[
        if (existing != null)
          for (final agent in existing.agents)
            if (!updates.containsKey(agent.agentId)) agent,
        ...pageDelta.agents,
      ];
      await _localDataSource.saveOnlineAgents(
        userId: userId,
        payload: OnlineAgentsResponseDto(agents: merged, count: merged.length),
      );
    });
  }

  /// Cached hub presence only (no `GET /api/v1/agents` — client JWT is 403).
  /// When [fallbackToOfflineCache] is true, falls back to the wider
  /// [onlineStatusOfflineFallbackMaxAge] window when the fresh window
  /// returns nothing.
  Future<Set<String>?> readOnlineAgentIds({
    required String userId,
    required Duration maxAge,
    bool fallbackToOfflineCache = false,
  }) async {
    final primary = await _localDataSource.readOnlineAgents(
      userId: userId,
      maxAge: maxAge,
    );
    if (primary != null) {
      return _completeOnlineAgentIds(primary);
    }
    if (!fallbackToOfflineCache) {
      return null;
    }
    final fallback = await _localDataSource.readOnlineAgents(
      userId: userId,
      maxAge: onlineStatusOfflineFallbackMaxAge,
    );
    if (fallback == null) {
      return null;
    }
    return _completeOnlineAgentIds(fallback);
  }

  Set<String>? _completeOnlineAgentIds(OnlineAgentsResponseDto snapshot) {
    final ids = snapshot.agents.map((agent) => agent.agentId).toSet();
    if (snapshot.malformedAgentRowCount != 0 ||
        snapshot.count != snapshot.agents.length ||
        ids.length != snapshot.agents.length) {
      return null;
    }
    return ids;
  }

  Future<void> applySnapshotToCachedAgentDetail({
    required String userId,
    required String agentId,
    required AgentProfileSnapshot snapshot,
  }) async {
    final cachedDetail = await _localDataSource.readApprovedAgentDetail(
      userId: userId,
      agentId: agentId,
    );
    if (cachedDetail == null) {
      return;
    }
    await _localDataSource.saveApprovedAgentDetail(
      userId: userId,
      agentId: agentId,
      payload: ClientApprovedAgentDetailResponseDto(
        agent: applySnapshotToAccessibleAgent(cachedDetail.agent, snapshot),
      ),
    );
  }

  Future<void> applySnapshotToCachedApprovedAgents({
    required String userId,
    required String agentId,
    required AgentProfileSnapshot snapshot,
  }) async {
    final approvedSnapshot = await _localDataSource.readApprovedAgents(
      userId: userId,
      query: defaultRefreshQuery,
    );
    if (approvedSnapshot == null) {
      return;
    }
    var changed = false;
    final updatedAgents = approvedSnapshot.agents
        .map((agent) {
          if (agent.agentId != agentId) {
            return agent;
          }
          changed = true;
          return applySnapshotToAccessibleAgent(agent, snapshot);
        })
        .toList(growable: false);
    if (!changed) {
      return;
    }
    await _localDataSource.saveApprovedAgents(
      userId: userId,
      query: defaultRefreshQuery,
      payload: ClientApprovedAgentsResponseDto(
        agents: updatedAgents,
        agentIds: approvedSnapshot.agentIds,
        count: approvedSnapshot.count,
        total: approvedSnapshot.total,
        page: approvedSnapshot.page,
        pageSize: approvedSnapshot.pageSize,
      ),
    );
  }

  ClientAccessibleAgentDto applySnapshotToAccessibleAgent(
    ClientAccessibleAgentDto base,
    AgentProfileSnapshot snapshot,
  ) {
    final normalizedDocument = snapshot.document?.trim();
    return base.copyWith(
      name: snapshot.name,
      tradeName: snapshot.tradeName,
      document: normalizedDocument,
      cnpjCpf: normalizedDocument,
      documentType: snapshot.documentType,
      phone: snapshot.phone,
      mobile: snapshot.mobile,
      email: snapshot.email,
      notes: snapshot.notes,
      observation: snapshot.observation,
      profileUpdatedAt: snapshot.profileUpdatedAt,
      profileVersion: snapshot.profileVersion,
    );
  }
}
