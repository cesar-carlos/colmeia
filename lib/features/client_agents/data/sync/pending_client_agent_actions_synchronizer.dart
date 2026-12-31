import 'dart:math' show min;

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_access_cache.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_local_datasource.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_remote_datasource.dart';
import 'package:colmeia/features/client_agents/data/sync/pending_client_agent_actions_queue.dart';
import 'package:colmeia/features/client_agents/data/sync/pending_client_agent_actions_sync_outcome_builder.dart';
import 'package:colmeia/features/client_agents/data/sync/pending_client_agent_actions_view.dart';
import 'package:colmeia/features/client_agents/domain/client_agents_failure_ui_key.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agents_list_page_size.dart';
import 'package:colmeia/features/client_agents/domain/entities/pending_agent_action.dart';
import 'package:colmeia/features/client_agents/domain/entities/sync_pending_agent_actions_result.dart';
import 'package:flutter/foundation.dart' show kDebugMode;

/// Claims each batch just before dispatch and reconciles only its own
/// attempts against the current queue when the hub replies.
class PendingClientAgentActionsSynchronizer {
  PendingClientAgentActionsSynchronizer({
    required ClientAgentsRemoteDataSource remoteDataSource,
    required ClientAgentsLocalDataSource localDataSource,
  }) : _remote = remoteDataSource,
       _local = localDataSource;

  final ClientAgentsRemoteDataSource _remote;
  final ClientAgentsLocalDataSource _local;

  Future<SyncPendingAgentActionsResult> synchronize({
    required String userId,
  }) => _local.runPendingSync(userId, () => _synchronize(userId));

  Future<SyncPendingAgentActionsResult> _synchronize(String userId) async {
    final initial = await _local.updatePendingActions(
      userId: userId,
      update: (actions) => _recoverStaleSyncing(userId, actions),
    );
    final outcome = PendingClientAgentActionsSyncOutcomeBuilder();
    for (final type in PendingAgentActionType.values) {
      final candidates = initial
          .where((a) => a.type == type && _canSync(a))
          .toList(growable: false);
      for (var start = 0; start < candidates.length;) {
        final end = min(
          start + kClientAgentsRequestAccessSyncBatchSize,
          candidates.length,
        );
        final chunk = await _claim(userId, candidates.sublist(start, end));
        start = end;
        if (chunk.isEmpty) continue;
        final view = PendingClientAgentActionsView(chunk);
        switch (type) {
          case PendingAgentActionType.requestAccess:
            await _syncRequestAccessChunk(
              userId: userId,
              chunk: chunk,
              view: view,
              outcome: outcome,
            );
          case PendingAgentActionType.removeAccess:
            await _syncRemoveAccessChunk(
              userId: userId,
              chunk: chunk,
              view: view,
              outcome: outcome,
            );
        }
        // A confirmed removal remains effective even if the queue cannot
        // be saved. Reconcile successful attempts even if the purge fails.
        final removed = type == PendingAgentActionType.removeAccess
            ? [
                for (final action in chunk)
                  if (outcome.succeeded(action.id)) action.agentId,
              ]
            : const <String>[];
        try {
          if (removed.isNotEmpty) {
            await _local.invalidateApprovedAgents(userId, removed);
          }
        } finally {
          await _reconcile(userId, view, outcome);
        }
      }
    }

    _logSummary(userId: userId, outcome: outcome);

    return outcome.build();
  }

  static bool _canSync(PendingAgentAction action) =>
      action.state == PendingAgentActionState.queued ||
      action.state == PendingAgentActionState.failed;

  Future<List<PendingAgentAction>> _claim(
    String userId,
    List<PendingAgentAction> candidates,
  ) async {
    final ids = candidates.map((a) => a.id).toSet();
    final claimed = <PendingAgentAction>[];
    await _local.updatePendingActions(
      userId: userId,
      update: (current) {
        final now = DateTime.now();
        final updated = current
            .map((action) {
              if (!ids.contains(action.id) || !_canSync(action)) return action;
              final attempt = action.copyWith(
                state: PendingAgentActionState.syncing,
                lastAttemptAt: now,
                attemptCount: action.attemptCount + 1,
                clearErrorMessage: true,
              );
              claimed.add(attempt);
              return attempt;
            })
            .toList(growable: false);
        return claimed.isEmpty ? current : updated;
      },
    );
    return claimed;
  }

  Future<void> _reconcile(
    String userId,
    PendingClientAgentActionsView view,
    PendingClientAgentActionsSyncOutcomeBuilder outcome,
  ) async {
    await _local.updatePendingActions(
      userId: userId,
      update: (current) {
        final updated = <PendingAgentAction>[];
        var changed = false;
        for (final action in current) {
          if (!view.ownsAttempt(action)) {
            updated.add(action);
            continue;
          }
          changed = true;
          if (!outcome.succeeded(action.id)) {
            updated.add(view[action.id]!);
          }
        }
        return changed ? updated : current;
      },
    );
  }

  // Acquiring the per-user sync lock ensures no live run owns these actions.
  List<PendingAgentAction> _recoverStaleSyncing(
    String userId,
    List<PendingAgentAction> actions,
  ) {
    final staleCount = actions
        .where((a) => a.state == PendingAgentActionState.syncing)
        .length;
    if (staleCount == 0) {
      return actions;
    }
    final recovered = actions
        .map(
          (a) => a.state == PendingAgentActionState.syncing
              ? a.copyWith(
                  state: PendingAgentActionState.queued,
                  clearErrorMessage: true,
                )
              : a,
        )
        .toList(growable: false);
    AppLogger.info(
      'Recovered orphaned syncing client-agent pending actions',
      context: <String, Object?>{
        'operation': 'recoverStaleSyncingPendingActions',
        'userId': userId,
        'recoveredCount': staleCount,
      },
    );
    return recovered;
  }

  Future<void> _syncRequestAccessChunk({
    required String userId,
    required List<PendingAgentAction> chunk,
    required PendingClientAgentActionsView view,
    required PendingClientAgentActionsSyncOutcomeBuilder outcome,
  }) async {
    final chunkAgentIds = chunk.map((a) => a.agentId).toSet();
    try {
      final response = await _remote.requestAccess(agentIds: chunkAgentIds);
      final unacknowledged = chunk
          .where((a) => !response.acknowledgesAgent(a.agentId))
          .toList(growable: false);

      if (unacknowledged.isNotEmpty) {
        const failure = ValidationFailure(
          message: 'POST /client/me/agents omitted an agent id in the body',
          userMessage:
              'The server did not confirm one or more access requests.',
        );
        for (final action in unacknowledged) {
          outcome.recordRequestAccessFailure(action.agentId);
        }
        view.updateAll(
          unacknowledged.map((a) => a.id),
          (a) => a.copyWith(
            state: PendingAgentActionState.failed,
            errorMessage: failure.displayMessage,
          ),
        );
      }

      final unacknowledgedIds = unacknowledged.map((a) => a.id).toSet();
      for (final action in chunk) {
        if (unacknowledgedIds.contains(action.id)) {
          continue;
        }
        outcome.recordRequestAccessSuccess(
          actionId: action.id,
          agentId: action.agentId,
          shouldPollApproval: response.shouldPollApprovalFor(action.agentId),
          alreadyApproved: response.alreadyApproved.contains(action.agentId),
          debounced: response.debounced.contains(action.agentId),
          isNewRequest: response.newRequests.contains(action.agentId),
        );
      }
      AppLogger.info(
        'Synced client agent request-access batch',
        context: <String, Object?>{
          'operation': 'syncPendingActions',
          'userId': userId,
          'batchSize': chunk.length,
        },
      );
    } on Object catch (error, stackTrace) {
      final failure = mapToAppFailure(
        error,
        stackTrace: stackTrace,
        fallbackMessage: 'Unable to sync agent action',
        fallbackUserMessage: 'Could not sync the change for this agent.',
        context: <String, Object?>{
          'operation': 'syncPendingAction',
          'userId': userId,
          'agentIds': kDebugMode
              ? chunkAgentIds.join(',')
              : '${chunkAgentIds.length} ids',
          'actionType': PendingAgentActionType.requestAccess.name,
          ClientAgentsFailureUiKey.field:
              ClientAgentsFailureUiKey.syncPendingAction,
        },
      );
      outcome.recordBatchFailure(failure);
      for (final action in chunk) {
        outcome.recordRequestAccessFailure(action.agentId);
      }
      view.updateAll(
        chunk.map((a) => a.id),
        (a) => a.copyWith(
          state: PendingAgentActionState.failed,
          errorMessage: failure.displayMessage,
        ),
      );
    }
  }

  Future<void> _syncRemoveAccessChunk({
    required String userId,
    required List<PendingAgentAction> chunk,
    required PendingClientAgentActionsView view,
    required PendingClientAgentActionsSyncOutcomeBuilder outcome,
  }) async {
    final agentIds = chunk.map((a) => a.agentId).toSet();
    Set<String> removed;
    try {
      removed = await _remote.removeAccess(agentIds: agentIds);
    } on Object catch (error) {
      AppLogger.warning(
        'Bulk removeAccess failed; falling back to per-id DELETE',
        context: <String, Object?>{
          'operation': 'syncPendingActions',
          'userId': userId,
          'batchSize': chunk.length,
          'error': error.toString(),
        },
      );
      removed = const {};
    }
    final missing = <PendingAgentAction>[];
    for (final action in chunk) {
      if (removed.contains(action.agentId)) {
        outcome.recordRemoveAccessSuccess(
          actionId: action.id,
          agentId: action.agentId,
        );
      } else {
        missing.add(action);
      }
    }
    if (missing.isNotEmpty) {
      await _syncRemoveAccessPerIdFallback(
        userId: userId,
        actions: missing,
        view: view,
        outcome: outcome,
      );
    }
  }

  Future<void> _syncRemoveAccessPerIdFallback({
    required String userId,
    required List<PendingAgentAction> actions,
    required PendingClientAgentActionsView view,
    required PendingClientAgentActionsSyncOutcomeBuilder outcome,
  }) async {
    for (var i = 0; i < actions.length;) {
      final end = min(
        i + kClientAgentsRemoveAccessSyncConcurrency,
        actions.length,
      );
      final current = await _local.readPendingActions(userId: userId);
      final activeIds = current
          .where(view.ownsAttempt)
          .map((a) => a.id)
          .toSet();
      final wave = actions
          .getRange(i, end)
          .where((a) => activeIds.contains(a.id));
      i = end;
      final outcomes = await Future.wait(
        wave.map(
          (action) => _attemptRemoveAccess(userId: userId, action: action),
        ),
      );
      for (final record in outcomes) {
        final action = record.$1;
        final failure = record.$2;
        if (failure == null) {
          outcome.recordRemoveAccessSuccess(
            actionId: action.id,
            agentId: action.agentId,
          );
        } else {
          outcome
            ..recordRemoveAccessFailure(action.agentId)
            ..recordBatchFailure(failure);
          view.update(
            action.id,
            (a) => a.copyWith(
              state: PendingAgentActionState.failed,
              errorMessage: failure.displayMessage,
            ),
          );
        }
      }
    }
  }

  Future<(PendingAgentAction, AppFailure?)> _attemptRemoveAccess({
    required String userId,
    required PendingAgentAction action,
  }) async {
    try {
      await _remote.removeApprovedAgentById(action.agentId);
      return (action, null);
    } on Object catch (error, stackTrace) {
      final failure = mapToAppFailure(
        error,
        stackTrace: stackTrace,
        fallbackMessage: 'Unable to sync agent action',
        fallbackUserMessage: 'Could not sync the change for this agent.',
        context: <String, Object?>{
          'operation': 'syncPendingAction',
          'userId': userId,
          'agentId': action.agentId,
          'actionType': action.type.name,
          ClientAgentsFailureUiKey.field:
              ClientAgentsFailureUiKey.syncPendingAction,
        },
      );
      return (action, failure);
    }
  }

  void _logSummary({
    required String userId,
    required PendingClientAgentActionsSyncOutcomeBuilder outcome,
  }) {
    AppLogger.info(
      'Client agents pending sync summary',
      context: <String, Object?>{
        'operation': 'syncPendingActions',
        'userId': userId,
        'requestAccessOk': outcome.successfulRequestAccessCount,
        'requestAccessFailed': outcome.failedRequestAccessCount,
        'removeAccessOk': outcome.successfulRemoveAccessCount,
        'removeAccessFailed': outcome.failedRemoveAccessCount,
        'approvalPollIds': outcome.requestAccessPollCount,
        'newRequestsIds': outcome.requestAccessNewRequestsCount,
      },
    );
  }
}
