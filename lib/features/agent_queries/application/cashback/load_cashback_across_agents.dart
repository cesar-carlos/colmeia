import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_executor.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_plan_builder.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_consolidated.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_execution_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_key.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:result_dart/result_dart.dart';

/// Resolves authorized agents before execution. Each agent receives its own
/// explicitly resolved branch pairs; failures remain visible beside successes.
class LoadCashbackAcrossAgents {
  const LoadCashbackAcrossAgents(
    this._resolver,
    this._plans,
    this._executor,
    this._repository,
    this._sessionEvents,
  );
  final AgentQueryTargetResolver _resolver;
  final AgentQueryPlanBuilder _plans;
  final AgentQueryExecutor<CashbackAgentOutcome> _executor;
  final CashbackSummaryRepository _repository;
  final AuthSessionEvents _sessionEvents;

  Future<AppResult<CashbackConsolidated>> call({
    required String userId,
    required Map<String, CashbackSummaryQuery> queriesByAgent,
    AgentQueriesCancelScope? cancelScope,
    bool forceRefresh = false,
    int? bridgeTimeoutMs,
  }) async {
    final scope = AgentQueriesCancelScope();
    final unregister = cancelScope?.registerLocalCancellation(scope.cancelAll);
    final subscription = _sessionEvents.stream.listen((event) {
      if (event.type == AuthSessionEventType.invalidated) scope.cancelAll();
    });
    try {
      final result = await _load(
        userId: userId,
        queriesByAgent: queriesByAgent,
        cancelScope: scope,
        forceRefresh: forceRefresh,
        bridgeTimeoutMs: bridgeTimeoutMs,
      );
      if (scope.isCancelled) return const Failure(OperationCancelledFailure());
      return result;
    } finally {
      unregister?.call();
      await subscription.cancel();
    }
  }

  Future<AppResult<CashbackConsolidated>> _load({
    required String userId,
    required Map<String, CashbackSummaryQuery> queriesByAgent,
    AgentQueriesCancelScope? cancelScope,
    bool forceRefresh = false,
    int? bridgeTimeoutMs,
  }) async {
    final queries = Map<String, CashbackSummaryQuery>.unmodifiable(
      queriesByAgent,
    );
    if (queries.isEmpty ||
        queries.values.map((q) => q.comparisonKey).toSet().length != 1 ||
        queries.values.any((q) => q.validationError() != null)) {
      return const Failure(
        ValidationFailure(
          message:
              'Select agents with valid filters for one cashback indicator',
        ),
      );
    }
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }
    final resolved = await _resolver.resolve(
      userId: userId,
      selectedAgentIds: queries.keys.toSet(),
    );
    if (resolved.isError()) return Failure(resolved.exceptionOrNull()!);
    final planned = _plans.build(
      queryKey: AgentQueryKey.cashback,
      strategy: AgentQueryExecutionStrategy.mergeAll,
      resolution: resolved.getOrNull()!,
      bridgeTimeoutMs: bridgeTimeoutMs,
      dedupePlannedTargetsByAgentId: true,
    );
    if (planned.isError()) return Failure(planned.exceptionOrNull()!);
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }
    final plan = planned.getOrNull()!;
    final result = await _executor.execute(
      plan: plan,
      loadTarget: (target) async {
        if (cancelScope?.isCancelled ?? false) {
          return const Failure(OperationCancelledFailure());
        }
        final query = queries[target.agentId];
        if (query == null) {
          return const Failure(
            AuthorizationFailure(message: 'Unexpected cashback target'),
          );
        }
        final loaded = await _repository.load(
          execution: CashbackExecution(
            userId: userId,
            agentId: target.agentId,
            clientToken: target.clientToken,
            cancelScope: cancelScope,
            forceRefresh: forceRefresh,
            bridgeTimeoutMs: plan.bridgeTimeoutMs,
          ),
          query: query,
        );
        return Success([
          loaded.fold(
            (summary) =>
                CashbackAgentOutcome(agentId: target.agentId, summary: summary),
            (failure) =>
                CashbackAgentOutcome(agentId: target.agentId, failure: failure),
          ),
        ]);
      },
    );
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }
    return result.fold((report) {
      final outcomes = <CashbackAgentOutcome>[];
      for (final participant in report.participants) {
        outcomes.addAll(participant.rows);
        if (participant.failure != null) {
          outcomes.add(
            CashbackAgentOutcome(
              agentId: participant.agentId,
              failure: participant.failure,
            ),
          );
        }
      }
      for (final id in queries.keys) {
        if (outcomes.any((o) => o.agentId == id)) continue;
        final offline = report.skippedDueToHubPresenceTargets.any(
          (t) => t.agentId == id,
        );
        outcomes.add(
          CashbackAgentOutcome(
            agentId: id,
            failure: offline
                ? const NetworkFailure(
                    message: 'Cashback agent is disconnected',
                  )
                : const AuthorizationFailure(
                    message: 'Cashback agent not authorized or missing token',
                  ),
          ),
        );
      }
      return Success(CashbackConsolidated(outcomes));
    }, Failure<CashbackConsolidated, AppFailure>.new);
  }
}
