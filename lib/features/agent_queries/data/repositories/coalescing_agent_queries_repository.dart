import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_result_snapshot.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_request_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_progress.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:result_dart/result_dart.dart';

typedef _QueryKey = (String? user, String agent, String fingerprint);
typedef _Pending<T extends Object> = Map<_QueryKey, _Queries<T>>;

final class _Flight<T extends Object> {
  final result = Completer<AppResult<T>>();
  bool joined = false;
}

// A different trace or cache policy starts a new request. Older requests
// stay revocable but cannot be rejoined after a refresh or an eviction.
final class _Queries<T extends Object> {
  final active = <Completer<AppResult<T>>>{};
  (bool bypass, String? traceId, AgentQueryProgressObserver? observer)? scope;
  _Flight<T>? latest;
}

/// Deduplicates identical requests that are in-flight simultaneously.
///
/// A caller can join the latest SQL request with the same parameters, cache
/// policy and progress observer. A refresh never joins an ordinary read.
///
/// When [AgentQueriesCancelScope] is provided, coalescing is scoped to the
/// same [AgentQueriesCancelScope.traceId] so distinct UI loads never share work.
class CoalescingAgentQueriesRepository implements AgentQueriesRepository {
  CoalescingAgentQueriesRepository({
    required this._delegate,
  });

  final AgentQueriesRepository _delegate;

  final _Pending<AgentSqlExecutionResult> _inflight = {};
  final _Pending<AgentSqlBatchExecutionResult> _batchInflight = {};

  int _coalescedCount = 0;

  /// Visible for testing and observability.
  int get coalescedCount => _coalescedCount;

  @override
  Future<AppResult<AgentSqlExecutionResult>> executeSql(
    AgentSqlExecuteRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) => _share(
    _inflight,
    (
      request.trimmedRequestingUserId,
      request.trimmedAgentId,
      AgentQueriesRequestKey.build(request),
    ),
    bypass: request.skipTransportCache,
    cancelScope: cancelScope,
    operation: 'executeAgentSql',
    snapshot: AgentSqlResultSnapshot.of,
    execute: () => _delegate.executeSql(request, cancelScope: cancelScope),
  );

  @override
  Future<AppResult<AgentSqlBatchExecutionResult>> executeSqlBatch(
    AgentSqlExecuteBatchRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) => _share(
    _batchInflight,
    (
      request.trimmedRequestingUserId,
      request.trimmedAgentId,
      AgentQueriesRequestKey.buildBatch(request),
    ),
    bypass: request.skipTransportCache,
    cancelScope: cancelScope,
    operation: 'executeAgentSqlBatch',
    snapshot: AgentSqlBatchResultSnapshot.of,
    execute: () => _delegate.executeSqlBatch(request, cancelScope: cancelScope),
  );

  Future<AppResult<T>> _share<T extends Object>(
    _Pending<T> pending,
    _QueryKey key, {
    required bool bypass,
    required AgentQueriesCancelScope? cancelScope,
    required String operation,
    required T Function(T) snapshot,
    required Future<AppResult<T>> Function() execute,
  }) {
    final cancelled = cancelScope?.cancellationFailure;
    if (cancelled != null) return Future.value(Failure(cancelled));
    final queries = pending.putIfAbsent(key, _Queries<T>.new);
    final scope = (
      bypass,
      cancelScope?.coalescingTraceId,
      cancelScope?.progressObserver,
    );
    final existing = queries.latest;
    if (existing != null && queries.scope == scope) {
      _coalescedCount++;
      AppLogger.debug(
        'Coalescing duplicate in-flight request',
        context: <String, Object?>{
          'operation': operation,
          'agentId': key.$2,
          'coalescedCount': _coalescedCount,
          if (cancelScope != null) 'traceId': cancelScope.traceId,
        },
      );
      existing.joined = true;
      return existing.result.future;
    }

    final flight = _Flight<T>();
    final shared = flight.result;
    queries
      ..scope = scope
      ..latest = flight
      ..active.add(shared);

    void finish() {
      queries.active.remove(shared);
      if (queries.latest == flight) {
        queries
          ..latest = null
          ..scope = null;
      }
      if (queries.active.isEmpty) pending.remove(key);
    }

    // A transport may ignore cancellation. Detach the expired request now
    // so the next caller cannot join it while waiting for a late reply.
    final unregister = cancelScope?.registerLocalCancellation(() {
      if (shared.isCompleted) return;
      finish();
      shared.complete(Failure(cancelScope.cancellationFailure!));
    });

    Future<void> dispatch() async {
      try {
        final value = await execute();
        if (shared.isCompleted) return;
        // Isolate shared responses once, before any reader can mutate them.
        final result = flight.joined ? value.map(snapshot) : value;
        finish();
        shared.complete(result);
      } on Object catch (error, stack) {
        if (shared.isCompleted) return;
        finish();
        shared.completeError(error, stack);
      }
    }

    unawaited(dispatch());
    return unregister == null
        ? shared.future
        : shared.future.whenComplete(unregister);
  }

  /// Detach old work immediately. A late reply cannot complete a new request.
  void invalidateAgent(String user, String agent) {
    void reject<T extends Object>(_Pending<T> pending) {
      pending.removeWhere((key, queries) {
        if (key.$1 != user || key.$2 != agent) return false;
        for (final shared in queries.active) {
          shared.complete(
            const Failure(
              AuthorizationFailure(message: 'agent_access_revoked'),
            ),
          );
        }
        return true;
      });
    }

    reject(_inflight);
    reject(_batchInflight);
  }
}
