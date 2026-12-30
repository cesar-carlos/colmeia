import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_request_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:result_dart/result_dart.dart';

typedef _QueryKey = (String? user, String agent, String fingerprint);
typedef _Pending<T extends Object> = Map<_QueryKey, Completer<AppResult<T>>>;

/// Deduplicates identical requests that are in-flight simultaneously.
///
/// When multiple callers issue the same SQL query (same agentId, sql, params,
/// options) at nearly the same time, this decorator ensures only ONE request
/// is sent to the hub, and all callers share the same Future result.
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
  }) async {
    final key = (
      request.trimmedRequestingUserId,
      request.trimmedAgentId,
      _buildSqlKey(request, cancelScope),
    );

    final existing = _inflight[key];
    if (existing != null) {
      _coalescedCount++;
      AppLogger.debug(
        'Coalescing duplicate in-flight request',
        context: <String, Object?>{
          'operation': 'executeAgentSql',
          'agentId': request.trimmedAgentId,
          'coalescedCount': _coalescedCount,
          if (cancelScope != null) 'traceId': cancelScope.traceId,
        },
      );
      return existing.future;
    }

    final future = _delegate.executeSql(request, cancelScope: cancelScope);
    return _share(_inflight, key, future);
  }

  @override
  Future<AppResult<AgentSqlBatchExecutionResult>> executeSqlBatch(
    AgentSqlExecuteBatchRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final key = (
      request.trimmedRequestingUserId,
      request.trimmedAgentId,
      _buildBatchKey(request, cancelScope),
    );

    final existing = _batchInflight[key];
    if (existing != null) {
      _coalescedCount++;
      AppLogger.debug(
        'Coalescing duplicate in-flight batch request',
        context: <String, Object?>{
          'operation': 'executeAgentSqlBatch',
          'agentId': request.trimmedAgentId,
          'coalescedCount': _coalescedCount,
          if (cancelScope != null) 'traceId': cancelScope.traceId,
        },
      );
      return existing.future;
    }

    final future = _delegate.executeSqlBatch(request, cancelScope: cancelScope);
    return _share(_batchInflight, key, future);
  }

  static String _buildSqlKey(
    AgentSqlExecuteRequest request,
    AgentQueriesCancelScope? cancelScope,
  ) {
    final base = AgentQueriesRequestKey.build(request);
    final traceId = cancelScope?.traceId;
    if (traceId == null) {
      return base;
    }
    final observer = cancelScope?.progressObserver;
    return observer == null
        ? '$traceId|$base'
        : '$traceId|progress:${identityHashCode(observer)}|$base';
  }

  static String _buildBatchKey(
    AgentSqlExecuteBatchRequest request,
    AgentQueriesCancelScope? cancelScope,
  ) {
    final base = AgentQueriesRequestKey.buildBatch(request);
    final traceId = cancelScope?.traceId;
    if (traceId == null) {
      return base;
    }
    final observer = cancelScope?.progressObserver;
    return observer == null
        ? '$traceId|$base'
        : '$traceId|progress:${identityHashCode(observer)}|$base';
  }

  Future<AppResult<T>> _share<T extends Object>(
    _Pending<T> pending,
    _QueryKey key,
    Future<AppResult<T>> future,
  ) {
    final shared = pending[key] = Completer<AppResult<T>>();
    unawaited(
      future.then<void>(
        (value) {
          if (shared.isCompleted) return;
          pending.remove(key);
          shared.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          if (shared.isCompleted) return;
          pending.remove(key);
          shared.completeError(error, stack);
        },
      ),
    );
    return shared.future;
  }

  /// Detach old work immediately. A late reply cannot complete a new request.
  void invalidateAgent(String user, String agent) {
    void reject<T extends Object>(_Pending<T> pending) {
      pending.removeWhere((key, shared) {
        if (key.$1 != user || key.$2 != agent) return false;
        shared.complete(
          const Failure(AuthorizationFailure(message: 'agent_access_revoked')),
        );
        return true;
      });
    }

    reject(_inflight);
    reject(_batchInflight);
  }
}
