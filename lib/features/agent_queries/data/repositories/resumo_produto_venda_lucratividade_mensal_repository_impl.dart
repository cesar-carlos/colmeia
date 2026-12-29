import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_sql_local_date.dart';
import 'package:colmeia/features/agent_queries/data/models/resumo_produto_venda_lucratividade_mensal_row_model.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_produto_venda_lucratividade_mensal_sql.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_sql_repository_execution.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_mensal_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_produto_venda_lucratividade_mensal_repository.dart';
import 'package:result_dart/result_dart.dart';

/// Monthly product profitability (`ResumoProdutoVendaLucratividadeMensal`).
///
/// ## Transport
///
/// Uses relay **unary** with `preferDbStreaming: false`. Matches the period
/// lucratividade nested-subquery join shape with a middle `YEAR`/`MONTH`
/// layer. Uses `max_rows` 400 — higher caps (~1600+) returned empty success on
/// the E2E SQL Anywhere agent for heavy report shapes. Skips the short
/// transport cache and retries once on empty success because the agent can
/// still return an empty replay for the same `client_token`.
class ResumoProdutoVendaLucratividadeMensalRepositoryImpl
    implements ResumoProdutoVendaLucratividadeMensalRepository {
  ResumoProdutoVendaLucratividadeMensalRepositoryImpl(
    this._agentQueriesRepository,
  );

  /// Agent-side SQL timeout: 90 % of the active bridge timeout, capped here
  /// and floored at the minimum so very short bridge timeouts stay usable.
  static const int _defaultSqlTimeoutMs = 108000;
  static const int _minSqlTimeoutMs = 5000;

  /// Delay before retrying an empty success (agent replay / flakiness).
  static const Duration emptySuccessRetryDelay = Duration(seconds: 2);

  static const String _operation = 'loadResumoProdutoVendaLucratividadeMensal';

  final AgentQueriesRepository _agentQueriesRepository;

  @override
  Future<AppResult<List<ResumoProdutoVendaLucratividadeMensalRow>>> loadAll({
    required String userId,
    required String agentId,
    required ResumoProdutoVendaLucratividadeMensalFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final validationError = filter.validationError();
    if (validationError != null) {
      return AgentSqlRepositoryExecution.invalidFilters<
        List<ResumoProdutoVendaLucratividadeMensalRow>
      >(
        message: validationError,
        operation: _operation,
        agentId: agentId.trim(),
      );
    }

    final effectiveBridgeMs =
        bridgeTimeoutMs ?? AppEnvironment.agentSqlBridgeTimeoutMs;
    final effectiveSqlMs = (effectiveBridgeMs * 0.9).round().clamp(
      _minSqlTimeoutMs,
      _defaultSqlTimeoutMs,
    );

    Future<AppResult<List<ResumoProdutoVendaLucratividadeMensalRow>>>
    executeOnce() async {
      if (cancelScope?.isCancelled ?? false) {
        return const Failure(OperationCancelledFailure());
      }
      const maxRows = AgentQueriesBoundedResultMaxRows
          .resumoProdutoVendaLucratividadeMensal;
      final request = AgentSqlExecuteRequest(
        agentId: agentId,
        requestingUserId: userId,
        hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
        hubConnectedFromApprovedCatalogRow: hubConnectedFromApprovedCatalogRow,
        sql: ResumoProdutoVendaLucratividadeMensalSql.query,
        clientToken: clientToken,
        bridgeTimeoutMs: effectiveBridgeMs,
        namedParams: <String, Object?>{
          'dataVendaInicio': AgentQueriesSqlLocalDate.format(
            filter.dataVendaInicio,
          ),
          'dataVendaFim': AgentQueriesSqlLocalDate.format(filter.dataVendaFim),
          'origem': filter.trimmedOrigem,
        },
        executeOptions: AgentSqlExecuteOptions(
          executionMode: AgentSqlExecutionMode.preserve,
          maxRows: maxRows,
          sqlTimeoutMs: effectiveSqlMs,
          preferDbStreaming: false,
        ),
        useRelay: true,
        // Explicit unary: default is unary, but this report is a documented
        // streaming exception — keep the mode visible for readers and the
        // unary-report guard test.
        // ignore: avoid_redundant_argument_values
        relayMode: AgentSqlRelayMode.unary,
        skipTransportCache: true,
        allowScheduledSnapshot: true,
      );

      final result = await _agentQueriesRepository.executeSql(
        request,
        cancelScope: cancelScope,
      );
      final execution = result.getOrNull();
      if (execution == null) return Failure(result.exceptionOrNull()!);
      if (cancelScope?.isCancelled ?? false) {
        return const Failure(OperationCancelledFailure());
      }

      // Only whole month boundaries preserve the SQL grouping. Never merge
      // the capped rows themselves or accept a partial retry.
      if (execution.rows.length == maxRows && execution.rowCount == maxRows) {
        final start = filter.dataVendaInicio;
        final end = filter.dataVendaFim;
        final months =
            (end.year - start.year) * 12 + end.month - start.month + 1;
        if (months > 1) {
          final split = DateTime(start.year, start.month + months ~/ 2);
          final merged = <ResumoProdutoVendaLucratividadeMensalRow>[];
          for (final (from, through) in [
            (start, DateTime(split.year, split.month, 0)),
            (split, end),
          ]) {
            final part = await loadAll(
              userId: userId,
              agentId: agentId,
              filter: ResumoProdutoVendaLucratividadeMensalFilter(
                dataVendaInicio: from,
                dataVendaFim: through,
                origem: filter.origem,
              ),
              clientToken: clientToken,
              bridgeTimeoutMs: bridgeTimeoutMs,
              hubPresenceOnlineAgentIdsSnapshot:
                  hubPresenceOnlineAgentIdsSnapshot,
              hubConnectedFromApprovedCatalogRow:
                  hubConnectedFromApprovedCatalogRow,
              cancelScope: cancelScope,
            );
            if (part.isError()) return part;
            merged.addAll(part.getOrThrow());
          }
          // The first response already proved at least maxRows rows exist.
          if (merged.length >= maxRows) {
            merged.sort(_compareRows);
            return Success(merged);
          }
        }
      }

      return AgentSqlRepositoryExecution.mapExecutionResult(
        execution,
        operation: _operation,
        agentId: agentId.trim(),
        unexpectedRowsLogMessage: 'Unexpected row shape for $_operation',
        maxRows: maxRows,
        mapExecution: _mapExecution,
      );
    }

    final first = await executeOnce();
    if (first.isError()) {
      return first;
    }
    final firstRows = first.getOrThrow();
    if (firstRows.isNotEmpty) {
      return first;
    }

    AppLogger.info(
      'Retrying empty unary success for $_operation',
      context: <String, Object?>{
        'operation': _operation,
        'agentId': agentId.trim(),
        'retryDelayMs': emptySuccessRetryDelay.inMilliseconds,
      },
    );
    await Future<void>.delayed(emptySuccessRetryDelay);
    return executeOnce();
  }

  static int _compareRows(
    ResumoProdutoVendaLucratividadeMensalRow left,
    ResumoProdutoVendaLucratividadeMensalRow right,
  ) {
    final company = left.codEmpresa.compareTo(right.codEmpresa);
    if (company != 0) return company;
    final branch = left.codFilial.compareTo(right.codFilial);
    if (branch != 0) return branch;
    final year = left.ano.compareTo(right.ano);
    return year != 0 ? year : left.mes.compareTo(right.mes);
  }

  List<ResumoProdutoVendaLucratividadeMensalRow> _mapExecution(
    AgentSqlExecutionResult executionResult,
  ) {
    return executionResult.rows
        .map(
          (row) => ResumoProdutoVendaLucratividadeMensalRowModel.fromMap(
            row,
          ).toEntity(),
        )
        .toList(growable: false);
  }
}
