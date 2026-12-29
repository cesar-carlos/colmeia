import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_resolution.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_eligibility_policy.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolution_cache.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/client_agents/domain/client_agent_display_name.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agent.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agents_list_page_size.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:colmeia/features/client_agents/domain/repositories/client_agents_repository.dart';
import 'package:colmeia/features/client_agents/domain/services/agent_connection_status_resolver.dart';
import 'package:colmeia/features/client_agents/domain/services/approved_agent_pages.dart';
import 'package:colmeia/shared/ports/agent_query_target_resolution_invalidator.dart';
import 'package:result_dart/result_dart.dart';

/// One user and invalidation generation. Requests arriving during pagination
/// combine their selections. Later arrivals only start missing token reads.
final class _PendingTargets {
  _PendingTargets(this.catalog);

  final Future<AppResult<List<AgentQueryTarget>>> catalog;
  int callers = 0;
  Set<String>? requested = {};
  Future<Set<String>?>? online;
  final tokenReads = <String, Future<Map<String, String>>>{};

  void join(Set<String>? selection) {
    callers++;
    if (selection == null) {
      requested = null;
    } else {
      requested?.addAll(selection);
    }
  }

  Future<Map<String, String>> tokensFor(
    List<AgentQueryTarget> agents,
    String userId,
    AgentClientTokenReader reader,
    Set<String>? selection,
  ) async {
    final missing = [
      for (final agent in agents)
        if ((requested?.contains(agent.agentId) ?? true) &&
            !tokenReads.containsKey(agent.agentId))
          agent.agentId,
    ];
    if (missing.isNotEmpty) {
      final batch = reader.readMany(userId: userId, agentIds: missing);
      for (final id in missing) {
        tokenReads[id] = batch;
      }
    }
    // A later, unrelated selection need not wait for earlier token requests.
    final reads = selection == null
        ? tokenReads.values.toSet()
        : {
            for (final id in selection) ?tokenReads[id],
          };
    if (reads.length == 1) return reads.single;
    return {for (final batch in await Future.wait(reads)) ...batch};
  }
}

class AgentQueryTargetResolverImpl
    implements AgentQueryTargetResolver, AgentQueryTargetResolutionInvalidator {
  AgentQueryTargetResolverImpl({
    required this._clientAgentsRepository,
    required this._clientTokenReader,
    required this._resolutionCache,
    AgentSqlExecutionEligibilityPolicy policy =
        const AgentSqlExecutionEligibilityPolicy(),
  }) : _presencePolicy = policy;

  final ClientAgentsRepository _clientAgentsRepository;
  final AgentClientTokenReader _clientTokenReader;
  final AgentQueryTargetResolutionCache _resolutionCache;
  final AgentSqlExecutionEligibilityPolicy _presencePolicy;
  final _pending = <(String, int), _PendingTargets>{};

  @override
  Future<AppResult<AgentQueryTargetResolution>> resolve({
    required String userId,
    Set<String>? selectedAgentIds,
  }) async {
    final stopwatch = Stopwatch()..start();
    final generation = _resolutionCache.generationFor(userId);
    final normalizedSelectedIds = _normalizeSelectedIds(selectedAgentIds);
    if (normalizedSelectedIds != null && normalizedSelectedIds.isEmpty) {
      return const Success<AgentQueryTargetResolution, AppFailure>(
        AgentQueryTargetResolution(
          consideredApprovedTargets: <AgentQueryTarget>[],
          missingClientTokenTargets: <AgentQueryTarget>[],
          consideredApprovedAgentCount: 0,
          selectedAgentIds: <String>{},
          sqlEligibleConsideredTargetCount: 0,
        ),
      );
    }

    final cachedSelection = _resolutionCache.read(
      userId: userId,
      selectedAgentIds: normalizedSelectedIds,
    );
    if (cachedSelection != null) {
      stopwatch.stop();
      _logResolutionSummary(
        userId: userId,
        selectedAgentIds: normalizedSelectedIds,
        resolution: cachedSelection,
        elapsedMs: stopwatch.elapsedMilliseconds,
        cacheHit: true,
      );
      return Success<AgentQueryTargetResolution, AppFailure>(cachedSelection);
    }

    final all = normalizedSelectedIds == null
        ? null
        : _resolutionCache.read(userId: userId);
    final AgentQueryTargetResolution resolution;
    if (all != null) {
      resolution = _filterResolution(
        all,
        selectedAgentIds: normalizedSelectedIds,
      );
    } else {
      final key = (userId, generation);
      final pending = _pending.putIfAbsent(
        key,
        () => _PendingTargets(_loadCatalog(userId, generation)),
      )..join(normalizedSelectedIds);
      try {
        final catalog = await pending.catalog;
        if (_resolutionCache.generationFor(userId) != generation) {
          return const Failure(OperationCancelledFailure());
        }
        final agents = catalog.getOrNull();
        if (agents == null) return Failure(catalog.exceptionOrNull()!);
        final parallel = await Future.wait<Object?>([
          pending.tokensFor(
            agents,
            userId,
            _clientTokenReader,
            normalizedSelectedIds,
          ),
          pending.online ??= _clientAgentsRepository.loadOnlineAgentIds(
            userId: userId,
          ),
        ]);
        if (_resolutionCache.generationFor(userId) != generation) {
          return const Failure(OperationCancelledFailure());
        }
        resolution = _resolveSelection(
          agents,
          normalizedSelectedIds,
          parallel.first! as Map<String, String>,
          parallel.last as Set<String>?,
        );
      } finally {
        if (--pending.callers == 0) _pending.remove(key);
      }
    }
    _resolutionCache.publish(
      userId: userId,
      resolution: resolution,
      selectedAgentIds: normalizedSelectedIds,
    );
    stopwatch.stop();
    _logResolutionSummary(
      userId: userId,
      selectedAgentIds: normalizedSelectedIds,
      resolution: resolution,
      elapsedMs: stopwatch.elapsedMilliseconds,
      cacheHit: all != null,
    );
    return Success<AgentQueryTargetResolution, AppFailure>(resolution);
  }

  Future<AppResult<List<AgentQueryTarget>>> _loadCatalog(
    String userId,
    int generation,
  ) async {
    final cached = _resolutionCache.readCatalog(userId);
    if (cached != null) return Success(cached);
    final approvedAgentsResult = await loadApprovedAgentPages(
      repository: _clientAgentsRepository,
      userId: userId,
      query: const PaginatedQuery(pageSize: kClientAgentsListPageSize),
      includeOnlineStatus: false,
    );
    if (_resolutionCache.generationFor(userId) != generation) {
      return const Failure(OperationCancelledFailure());
    }
    final approvedAgents = approvedAgentsResult.getOrNull()?.items;
    if (approvedAgents == null) {
      return Failure(approvedAgentsResult.exceptionOrNull()!);
    }

    if (approvedAgents.isEmpty) {
      return Failure(
        ValidationFailure(
          message: 'No approved agents available for agent query',
          context: <String, Object?>{
            'operation': 'resolveAgentQueryTargets',
            'userId': userId,
            'reason': 'no_approved_agents',
          },
        ),
      );
    }

    final agents = [
      for (final agent in approvedAgents)
        AgentQueryTarget(
          agentId: agent.agentId,
          displayName: resolveClientAgentDisplayName(agent, agent.agentId),
          connectionStatus: agent.connectionStatus,
          hubConnectedFromApprovedCatalogRow:
              _hubSignalFromFastApprovedPresenceRow(agent.connectionStatus),
        ),
    ]..sort((left, right) => left.agentId.compareTo(right.agentId));
    _resolutionCache.publishCatalog(userId, agents);
    return Success(agents);
  }

  AgentQueryTargetResolution _resolveSelection(
    List<AgentQueryTarget> agents,
    Set<String>? selection,
    Map<String, String> tokens,
    Set<String>? onlineIds,
  ) {
    final targets = <AgentQueryTarget>[];
    final online = onlineIds == null ? null : <String>{};
    for (final agent in agents) {
      final status = resolveAgentConnectionStatus(
        agentId: agent.agentId,
        isHubConnected: agent.hubConnectedFromApprovedCatalogRow,
        onlineAgentIds: onlineIds,
      );
      if (status == AgentConnectionStatus.online) online?.add(agent.agentId);
      if (selection != null && !selection.contains(agent.agentId)) continue;
      targets.add(
        AgentQueryTarget(
          agentId: agent.agentId,
          displayName: agent.displayName,
          connectionStatus: status,
          hubConnectedFromApprovedCatalogRow:
              agent.hubConnectedFromApprovedCatalogRow,
          clientToken: tokens[agent.agentId],
        ),
      );
    }
    return _buildResolution(targets, selection, online);
  }

  Set<String>? _normalizeSelectedIds(Set<String>? selectedAgentIds) {
    if (selectedAgentIds == null) {
      return null;
    }
    final ids = selectedAgentIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    return ids;
  }

  AgentQueryTargetResolution _filterResolution(
    AgentQueryTargetResolution base, {
    required Set<String>? selectedAgentIds,
  }) {
    final consideredTargets = selectedAgentIds == null
        ? base.consideredApprovedTargets
        : base.consideredApprovedTargets
              .where((target) => selectedAgentIds.contains(target.agentId))
              .toList(growable: false);
    return _buildResolution(
      consideredTargets,
      selectedAgentIds,
      base.hubPresenceOnlineAgentIdsSnapshot,
    );
  }

  AgentQueryTargetResolution _buildResolution(
    List<AgentQueryTarget> consideredTargets,
    Set<String>? selectedAgentIds,
    Set<String>? onlineIds,
  ) {
    final missingClientTokenTargets = consideredTargets
        .where((target) => !target.hasClientToken)
        .toList(growable: false);
    final skippedDueToHubPresenceTargets = onlineIds == null
        ? const <AgentQueryTarget>[]
        : consideredTargets
              .where(
                (target) =>
                    target.hasClientToken &&
                    !_presencePolicy.sqlAllowedForStatus(
                      target.connectionStatus,
                    ),
              )
              .toList(growable: false);
    final sqlEligibleConsideredTargetCount = consideredTargets
        .where(
          (target) =>
              target.hasClientToken &&
              (onlineIds == null ||
                  _presencePolicy.sqlAllowedForStatus(
                    target.connectionStatus,
                  )),
        )
        .length;

    return AgentQueryTargetResolution(
      consideredApprovedTargets: consideredTargets,
      missingClientTokenTargets: missingClientTokenTargets,
      consideredApprovedAgentCount: consideredTargets.length,
      selectedAgentIds: selectedAgentIds,
      hubPresenceOnlineAgentIdsSnapshot: onlineIds,
      skippedDueToHubPresenceTargets: skippedDueToHubPresenceTargets,
      sqlEligibleConsideredTargetCount: sqlEligibleConsideredTargetCount,
    );
  }

  void _logResolutionSummary({
    required String userId,
    required Set<String>? selectedAgentIds,
    required AgentQueryTargetResolution resolution,
    required int elapsedMs,
    required bool cacheHit,
  }) {
    AppLogger.info(
      'Agent query target resolution completed',
      context: <String, Object?>{
        'operation': 'resolveAgentQueryTargets',
        'userId': userId,
        'elapsedMs': elapsedMs,
        'cacheHit': cacheHit,
        'selectedAgentCount': selectedAgentIds?.length ?? 0,
        'consideredApprovedAgentCount': resolution.consideredApprovedAgentCount,
        'sqlEligibleConsideredTargetCount':
            resolution.sqlEligibleConsideredTargetCount,
        'missingClientTokenCount': resolution.missingClientTokenTargets.length,
        'skippedDueToHubPresenceCount':
            resolution.skippedDueToHubPresenceTargets.length,
        if (resolution.skippedDueToHubPresenceTargets.isNotEmpty)
          'skippedAgentIds': resolution.skippedDueToHubPresenceTargets
              .map((target) => target.agentId)
              .join(', '),
      },
    );
  }

  @override
  void invalidate({required String userId}) {
    _resolutionCache.invalidate(userId: userId);
  }
}

/// Infers the per-row hub flag from [ClientAgentsRepository.loadApprovedAgents]
/// when `includeOnlineStatus` is false (onlineIds null during that mapping).
///
/// **Contract coupling:** if `loadApprovedAgents` ever changes what
/// [ClientAgent.connectionStatus] means when `includeOnlineStatus` is false,
/// this mapping must be updated or replaced with an explicit DTO field.
bool? _hubSignalFromFastApprovedPresenceRow(AgentConnectionStatus status) {
  return switch (status) {
    AgentConnectionStatus.online => true,
    AgentConnectionStatus.offline => false,
    AgentConnectionStatus.unknown => null,
  };
}
