import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_sql_local_date.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_result_completeness.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_sql_repository_execution.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/scheduled_query_snapshots.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:result_dart/result_dart.dart';

/// Splits only between SQL groups. UTC here counts civil dates across DST,
/// without converting the user's local date to another time zone.
enum SalesCalendarRange {
  day,
  month;

  DateTime? _split(DateTime start, DateTime end) {
    if (this == month) {
      final months = (end.year - start.year) * 12 + end.month - start.month + 1;
      return months > 1
          ? DateTime.utc(start.year, start.month + months ~/ 2)
          : null;
    }
    final days = end.difference(start).inDays + 1;
    return days > 1 ? start.add(Duration(days: days ~/ 2)) : null;
  }

  Future<AppResult<List<Row>>> load<Row extends Object>({
    required AgentQueriesRepository repository,
    required AgentSqlExecuteRequest request,
    required DateTime start,
    required DateTime end,
    required String operation,
    required Duration emptyRetryDelay,
    required List<Row> Function(AgentSqlExecutionResult) mapExecution,
    required Comparator<Row> compare,
    required AgentQueriesCancelScope? cancelScope,
  }) {
    final limit = request.executeOptions!.maxRows!;
    final scope = cancelScope ?? ScheduledQueryCapture.current?.cancelScope;

    Future<AppResult<List<Row>>> read(
      AgentSqlExecuteRequest sql,
      DateTime from,
      DateTime through, {
      bool retryEmpty = true,
    }) async {
      if (scope?.isCancelled ?? false) {
        return const Failure(OperationCancelledFailure());
      }
      final result = await repository.executeSql(sql, cancelScope: scope);
      if (scope?.isCancelled ?? false) {
        return const Failure(OperationCancelledFailure());
      }
      final execution = result.getOrNull();
      if (execution == null) return Failure(result.exceptionOrNull()!);
      final replay = execution is ScheduledRangeResult;
      final mapped = AgentSqlRepositoryExecution.mapExecutionResult(
        execution,
        operation: operation,
        agentId: sql.trimmedAgentId,
        unexpectedRowsLogMessage: 'Unexpected row shape for $operation',
        maxRows: replay ? null : limit,
        mapExecution: mapExecution,
      );
      final rows = mapped.getOrNull();
      if (rows != null) {
        if (rows.isEmpty && retryEmpty) {
          return AgentSqlRepositoryExecution.retryEmptySuccess(
            executeOnce: () => read(sql, from, through, retryEmpty: false),
            delay: emptyRetryDelay,
            operation: operation,
            agentId: sql.trimmedAgentId,
            cancelScope: scope,
          );
        }
        if (replay) rows.sort(compare);
        return mapped;
      }
      if (execution.rowCount != limit ||
          execution.pagination != null ||
          !AgentSqlResultCompleteness.reachedRowLimit(
            mapped.exceptionOrNull(),
          )) {
        return mapped;
      }
      final split = _split(from, through);
      if (split == null) return mapped;

      Future<AppResult<List<Row>>> retry() async {
        final merged = <Row>[];
        for (final (first, last) in [
          (from, split.subtract(const Duration(days: 1))),
          (split, through),
        ]) {
          final child = sql.copyWith(
            // Both halves must reflect this refresh, even when an older
            // schedule exists for just one of them.
            allowScheduledSnapshot: false,
            namedParams: {
              ...sql.namedParams,
              'dataVendaInicio': AgentQueriesSqlLocalDate.format(first),
              'dataVendaFim': AgentQueriesSqlLocalDate.format(last),
            },
          );
          final part = await read(child, first, last);
          if (part.isError()) return part;
          merged.addAll(part.getOrThrow());
        }
        if (scope?.isCancelled ?? false) {
          return const Failure(OperationCancelledFailure());
        }
        // The discarded probe proved that at least this many rows exist.
        if (merged.length < limit) return mapped;
        if (identical(sql, request)) merged.sort(compare);
        return Success(merged);
      }

      final capture = ScheduledQueryCapture.current;
      return capture == null ? retry() : capture.recoverRange(sql, retry);
    }

    return read(
      request,
      DateTime.utc(start.year, start.month, start.day),
      DateTime.utc(end.year, end.month, end.day),
    );
  }
}
