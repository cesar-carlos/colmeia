import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_failure_mapper.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_sql.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_sql_repository_execution.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:result_dart/result_dart.dart';

/// Uses the existing authorized transport chain, with a logout publication fence.
class CashbackQueryExecution {
  CashbackQueryExecution(
    this._repository,
    this._tokens,
    AuthSessionEvents events,
  ) {
    _subscription = events.stream.listen((event) {
      if (event.type == AuthSessionEventType.invalidated) {
        _generation++;
        for (final scope in _active.toList()) {
          scope.cancelAll();
        }
      }
    });
  }
  final AgentQueriesRepository _repository;
  final AgentClientTokenReader _tokens;
  late final StreamSubscription<AuthSessionEvent> _subscription;
  final Set<AgentQueriesCancelScope> _active = {};
  int _generation = 0;
  bool _disposed = false;

  Future<void> dispose() async {
    _disposed = true;
    _generation++;
    for (final scope in _active.toList()) {
      scope.cancelAll();
    }
    await _subscription.cancel();
  }

  Future<AppResult<T>> run<T extends Object>({
    required CashbackExecution execution,
    required CashbackIndicator indicator,
    required String? validationError,
    required CashbackSqlStatement Function() statement,
    required T Function(AgentSqlExecutionResult, CashbackSqlStatement) decode,
    required int maxRows,
  }) async {
    final invalid =
        validationError ??
        (execution.userId.trim().isEmpty || execution.agentId.trim().isEmpty
            ? 'User and agent are required'
            : null);
    if (invalid != null) return Failure(ValidationFailure(message: invalid));
    final generation = _generation;
    final scope = AgentQueriesCancelScope();
    final unregister = execution.cancelScope?.registerLocalCancellation(
      scope.cancelAll,
    );
    _active.add(scope);
    bool cancelled() =>
        _disposed ||
        generation != _generation ||
        scope.isCancelled ||
        (execution.cancelScope?.isCancelled ?? false);
    try {
      if (cancelled()) return const Failure(OperationCancelledFailure());
      final token =
          execution.clientToken ??
          (await _tokens.readMany(
            userId: execution.userId,
            agentIds: [execution.agentId],
          ))[execution.agentId];
      if (cancelled()) return const Failure(OperationCancelledFailure());
      if (token == null || token.trim().isEmpty) {
        return const Failure(
          AuthorizationFailure(
            message: 'No authorized client token for cashback agent',
          ),
        );
      }
      final sql = statement();
      final request = AgentSqlExecuteRequest(
        agentId: execution.agentId,
        requestingUserId: execution.userId,
        clientToken: token,
        sql: sql.sql,
        namedParams: sql.parameters,
        bridgeTimeoutMs: execution.bridgeTimeoutMs,
        // Current-position reads must never reuse yesterday's transport cache.
        skipTransportCache:
            execution.forceRefresh ||
            CashbackCatalog.describe(indicator).temporalKind !=
                CashbackTemporalKind.historical,
        executeOptions: AgentSqlExecuteOptions(
          executionMode: AgentSqlExecutionMode.preserve,
          maxRows: maxRows,
          preferDbStreaming: true,
        ),
        useRelay: true,
        relayMode: AgentSqlRelayMode.streaming,
      );
      final requestError = request.validationError();
      if (requestError != null) {
        return Failure(ValidationFailure(message: requestError));
      }
      final result = await AgentSqlRepositoryExecution.execute<T>(
        agentQueriesRepository: _repository,
        request: request,
        cancelScope: scope,
        operation: CashbackCatalog.describe(indicator).id,
        agentId: execution.agentId,
        maxRows: maxRows,
        mapExecution: (response) => decode(response, sql),
      );
      if (cancelled()) return const Failure(OperationCancelledFailure());
      final mapped = result.fold<AppResult<T>>(
        Success<T, AppFailure>.new,
        (failure) => Failure(CashbackFailureMapper.map(failure, indicator)),
      );
      return mapped;
    } on AppFailure catch (failure) {
      return Failure(failure);
    } on Exception catch (error, stackTrace) {
      return Failure(
        UnknownFailure(
          message: 'Cashback execution setup failed',
          cause: error,
          stackTrace: stackTrace,
        ),
      );
    } finally {
      unregister?.call();
      _active.remove(scope);
    }
  }
}
