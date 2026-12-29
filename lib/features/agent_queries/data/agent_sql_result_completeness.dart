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
        result.totalCommands != commandCount ||
        result.successfulCommands != commandCount ||
        result.failedCommands != 0 ||
        result.items.length != commandCount) {
      return false;
    }
    final seen = <int>{};
    for (final item in result.items) {
      if (!item.ok ||
          item.index < 0 ||
          item.index >= commandCount ||
          !seen.add(item.index) ||
          item.rowCount != item.rows.length ||
          (maxRows != null && item.rows.length >= maxRows)) {
        return false;
      }
    }
    return true;
  }

  static AppFailure? failure({
    required int rowCount,
    required int receivedRows,
    required int maxRows,
  }) {
    if (rowCount == receivedRows && receivedRows < maxRows) return null;
    return UnknownFailure(
      message:
          'Incomplete aggregate result: refine the period or branch filters',
      context: <String, Object?>{
        'rowCount': rowCount,
        'receivedRows': receivedRows,
        'maxRows': maxRows,
        AgentSqlRpcFailureUiKey.field:
            AgentSqlRpcFailureUiKey.unexpectedAgentResponse,
      },
    );
  }
}
