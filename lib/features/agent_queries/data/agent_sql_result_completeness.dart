import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';

/// Rejects bounded aggregates whose completeness cannot be established.
abstract final class AgentSqlResultCompleteness {
  /// A successful RPC can still contain failed, missing or duplicate items.
  static bool canCacheBatch(
    AgentSqlBatchExecutionResult result, {
    required int commandCount,
    required int? maxRows,
  }) {
    if (commandCount == 0 ||
        result.successfulCommands != commandCount ||
        result.failedCommands != 0 ||
        result.indexByCommand(expectedCount: commandCount).isEmpty) {
      return false;
    }
    for (final item in result.items) {
      if (!item.ok ||
          item.rowCount != item.rows.length ||
          (maxRows != null && item.rows.length >= maxRows)) {
        return false;
      }
    }
    return true;
  }

  /// A bounded range can be retried as smaller queries only when it hit
  /// the cap. Other malformed or inconsistent responses remain failures.
  static bool reachedRowLimit(AppFailure? failure) {
    if (failure is! UnknownFailure) return false;
    final maxRows = failure.context['maxRows'];
    final received = failure.context['receivedRows'];
    return maxRows is int &&
        received is int &&
        received == failure.context['rowCount'] &&
        received >= maxRows;
  }

  static AppFailure? failure({
    required int rowCount,
    required int receivedRows,
    required int? maxRows,
  }) {
    if (rowCount == receivedRows &&
        (maxRows == null || receivedRows < maxRows)) {
      return null;
    }
    return UnknownFailure(
      message:
          'Incomplete aggregate result: refine the period or branch filters',
      context: <String, Object?>{
        'rowCount': rowCount,
        'receivedRows': receivedRows,
        'maxRows': ?maxRows,
        AgentSqlRpcFailureUiKey.field:
            AgentSqlRpcFailureUiKey.unexpectedAgentResponse,
      },
    );
  }
}
