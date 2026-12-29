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
  final Map<String, int> _generations = {};

  @override
  Future<AppResult<AgentQueryTargetResolution>> resolve({
    required String userId,
    Set<String>? selectedAgentIds,
  }) async {
    final stopwatch = Stopwatch()..start();
    final generation = _generations[userId] ?? 0;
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

    final baseResult = await _resolveAllApprovedTargets(userId: userId);
    if ((_generations[userId] ?? 0) != generation) {
      return const Failure(OperationCancelledFailure());
    }
    final base = baseResult.getOrNull();
    if (base == null) {
      return Failure<AgentQueryTargetResolution, AppFailure>(
        baseResult.exceptionOrNull()!,
      );
    }

    final resolution = _filterResolution(
      base.resolution,
      selectedAgentIds: normalizedSelectedIds,
    );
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
      cacheHit: base.cacheHit,
    );
    return Success<AgentQueryTargetResolution, AppFailure>(resolution);
  }

  Future<
    AppResult<
      ({
        AgentQueryTargetResolution resolution,
        bool cacheHit,
      })
    >
  >
  _resolveAllApprovedTargets({required String userId}) async {
    final generation = _generations[userId] ?? 0;
    final cached = _resolutionCache.read(userId: userId);
    if (cached != null) {
      return Success<
        ({AgentQueryTargetResolution resolution, bool cacheHit}),
        AppFailure
      >((resolution: cached, cacheHit: true));
    }

    final approvedAgentsResult = await loadApprovedAgentPages(
      repository: _clientAgentsRepository,
      userId: userId,
      query: const PaginatedQuery(pageSize: kClientAgentsListPageSize),
      includeOnlineStatus: false,
    );
    if ((_generations[userId] ?? 0) != generation) {
      return const Failure(OperationCancelledFailure());
    }
    final approvedAgents = approvedAgentsResult.getOrNull()?.items;
    if (approvedAgents == null) {
      return Failure<
        ({AgentQueryTargetResolution resolution, bool cacheHit}),
        AppFailure
      >(approvedAgentsResult.exceptionOrNull()!);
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

    final sortedAgents = approvedAgents
      ..sort((left, right) => left.agentId.compareTo(right.agentId));
    final parallel = await Future.wait(<Future<Object?>>[
      _clientTokenReader.readMany(
        userId: userId,
        agentIds: sortedAgents.map((agent) => agent.agentId),
      ),
      _clientAgentsRepository.loadOnlineAgentIds(userId: userId),
    ]);
    final tokensByAgentId = parallel[0]! as Map<String, String>;
    if ((_generations[userId] ?? 0) != generation) {
      return const Failure(OperationCancelledFailure());
    }
    final onlineIds = parallel[1] as Set<String>?;

    final consideredTargets = sortedAgents
        .map((agent) {
          final hubSignal = _hubSignalFromFastApprovedPresenceRow(
            agent.connectionStatus,
          );
          final presenceStatus = resolveAgentConnectionStatus(
            agentId: agent.agentId,
            isHubConnected: hubSignal,
            onlineAgentIds: onlineIds,
          );
          return AgentQueryTarget(
            agentId: agent.agentId,
            displayName: resolveClientAgentDisplayName(agent, agent.agentId),
            connectionStatus: presenceStatus,
            clientToken: tokensByAgentId[agent.agentId],
            hubConnectedFromApprovedCatalogRow: hubSignal,
          );
        })
        .toList(growable: false);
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

    if (skippedDueToHubPresenceTargets.isNotEmpty) {
      AppLogger.info(
        'Agent query targets skipped due to hub presence rules',
        context: <String, Object?>{
          'operation': 'resolveAgentQueryTargets',
          'userId': userId,
          'skippedAgentIds': skippedDueToHubPresenceTargets
              .map((t) => t.agentId)
              .join(', '),
          'skippedCount': skippedDueToHubPresenceTargets.length,
        },
      );
    }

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

    final resolution = AgentQueryTargetResolution(
      consideredApprovedTargets: consideredTargets,
      missingClientTokenTargets: missingClientTokenTargets,
      consideredApprovedAgentCount: consideredTargets.length,
      hubPresenceOnlineAgentIdsSnapshot: onlineIds == null
          ? null
          : <String>{
              for (final target in consideredTargets)
                if (target.connectionStatus == AgentConnectionStatus.online)
                  target.agentId,
            },
      skippedDueToHubPresenceTargets: skippedDueToHubPresenceTargets,
      sqlEligibleConsideredTargetCount: sqlEligibleConsideredTargetCount,
    );
    _resolutionCache.publish(
      userId: userId,
      resolution: resolution,
    );
    return Success<
      ({AgentQueryTargetResolution resolution, bool cacheHit}),
      AppFailure
    >((resolution: resolution, cacheHit: false));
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
    if (consideredTargets.isEmpty) {
      return AgentQueryTargetResolution(
        consideredApprovedTargets: const <AgentQueryTarget>[],
        missingClientTokenTargets: const <AgentQueryTarget>[],
        consideredApprovedAgentCount: 0,
        selectedAgentIds: selectedAgentIds,
        hubPresenceOnlineAgentIdsSnapshot:
            base.hubPresenceOnlineAgentIdsSnapshot,
        sqlEligibleConsideredTargetCount: 0,
      );
    }

    final missingClientTokenTargets = consideredTargets
        .where((target) => !target.hasClientToken)
        .toList(growable: false);
    final skippedDueToHubPresenceTargets =
        base.hubPresenceOnlineAgentIdsSnapshot == null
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
              (base.hubPresenceOnlineAgentIdsSnapshot == null ||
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
      hubPresenceOnlineAgentIdsSnapshot: base.hubPresenceOnlineAgentIdsSnapshot,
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
      },
    );
  }

  @override
  void invalidate({required String userId}) {
    _generations[userId] = (_generations[userId] ?? 0) + 1;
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
