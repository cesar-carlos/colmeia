import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/models/nota_entrada_resumo_fornecedor_row_model.dart';
import 'package:colmeia/features/agent_queries/data/notas_entrada_sql_page_totals.dart';
import 'package:colmeia/features/agent_queries/data/notas_entrada_sql_params.dart';
import 'package:colmeia/features/agent_queries/data/queries/notas_entrada_sql.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_sql_repository_execution.dart';
import 'package:colmeia/features/agent_queries/data/repositories/paged_report_progress_loader.dart';
import 'package:colmeia/features/agent_queries/data/repositories/scoped_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_progress.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/nota_entrada_resumo_fornecedor_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/notas_entrada_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/notas_entrada_resumo_fornecedor_page_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/notas_entrada_resumo_fornecedor_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/paged_progressive_report_repository.dart';

/// Numbered supplier totals for non-cancelled entrada notes.
class NotasEntradaResumoFornecedorRepositoryImpl
    implements
        NotasEntradaResumoFornecedorRepository,
        PagedProgressiveReportRepository<
          NotasEntradaFilter,
          NotaEntradaResumoFornecedorRow
        > {
  NotasEntradaResumoFornecedorRepositoryImpl(this._agentQueriesRepository);

  static const int _defaultSqlTimeoutMs = 170000;
  static const int _minSqlTimeoutMs = 5000;
  static const String _operation = 'loadNotasEntradaResumoFornecedorPage';

  final AgentQueriesRepository _agentQueriesRepository;

  @override
  Future<AppResult<NotasEntradaResumoFornecedorPageResult>> loadPage({
    required String userId,
    required String agentId,
    required NotasEntradaFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final validationError = filter.validationError();
    if (validationError != null) {
      return AgentSqlRepositoryExecution.invalidFilters<
        NotasEntradaResumoFornecedorPageResult
      >(
        message: validationError,
        operation: _operation,
        agentId: agentId.trim(),
      );
    }

    final trimmedAgentId = agentId.trim();
    final effectiveBridgeMs =
        bridgeTimeoutMs ?? AppEnvironment.agentSqlBridgeMediumTimeoutMs;
    final effectiveSqlMs = (effectiveBridgeMs * 0.9).round().clamp(
      _minSqlTimeoutMs,
      _defaultSqlTimeoutMs,
    );
    final maxRows = NotasEntradaSqlPageTotals.transportMaxRows(filter.pageSize);
    final request = AgentSqlExecuteRequest(
      agentId: agentId,
      requestingUserId: userId,
      hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
      hubConnectedFromApprovedCatalogRow: hubConnectedFromApprovedCatalogRow,
      sql: NotasEntradaSql.pagedSupplierSummaryQuery(
        hasDataLancamentoInicio: filter.dataLancamentoInicio != null,
        hasDataLancamentoFim: filter.dataLancamentoFim != null,
        hasCodFornecedor: filter.codFornecedor != null,
      ),
      clientToken: clientToken,
      bridgeTimeoutMs: effectiveBridgeMs,
      namedParams: NotasEntradaSqlParams.namedParamsFor(filter),
      executeOptions: AgentSqlExecuteOptions(
        executionMode: AgentSqlExecutionMode.preserve,
        maxRows: maxRows,
        sqlTimeoutMs: effectiveSqlMs,
        preferDbStreaming: false,
      ),
      useRelay: true,
      // Explicit unary: paged CTE shapes are not reliable on SQL Anywhere
      // streaming agents.
      // ignore: avoid_redundant_argument_values
      relayMode: AgentSqlRelayMode.unary,
      skipTransportCache: true,
      allowScheduledSnapshot: true,
    );

    return AgentSqlRepositoryExecution.execute<
      NotasEntradaResumoFornecedorPageResult
    >(
      agentQueriesRepository: _agentQueriesRepository,
      request: request,
      operation: _operation,
      agentId: trimmedAgentId,
      unexpectedRowsLogMessage: 'Unexpected row shape for $_operation',
      maxRows: maxRows,
      unexpectedRowsUiKey: AgentSqlRpcFailureUiKey.unexpectedAgentResponse,
      mapExecution: (result) {
        final page = NotasEntradaSqlPageTotals.map(
          result: result,
          filter: filter,
          idColumn: 'CodFornecedor',
          item: (row) =>
              NotaEntradaResumoFornecedorRowModel.fromMap(row).toEntity(),
        );
        return NotasEntradaResumoFornecedorPageResult(
          items: page.items,
          totalCount: page.totalCount,
          totalValorCompra: page.totalValorCompra,
        );
      },
      cancelScope: cancelScope,
    );
  }

  @override
  Stream<AppResult<AgentQueryProgress<NotaEntradaResumoFornecedorRow>>>
  loadPagesProgressively({
    required String userId,
    required String agentId,
    required NotasEntradaFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
    bool emitPartialResults = true,
  }) =>
      const PagedReportProgressLoader<
            NotasEntradaResumoFornecedorPageResult,
            NotaEntradaResumoFornecedorRow
          >()
          .load(
            parent: cancelScope,
            emitPartialResults: emitPartialResults,
            pageSize: filter.pageSize,
            maxRows: AppEnvironment.socketStreamSqlCollectorMaxBufferedRows,
            items: (page) => page.items,
            totalCount: (page) => page.totalCount,
            rowKey: (row) => (row.codEmpresa, row.codFilial, row.codFornecedor),
            loadPage: (page, scope) =>
                NotasEntradaResumoFornecedorRepositoryImpl(
                  ScopedAgentQueriesRepository(_agentQueriesRepository, scope),
                ).loadPage(
                  userId: userId,
                  agentId: agentId,
                  filter: NotasEntradaFilter(
                    dataLancamentoInicio: filter.dataLancamentoInicio,
                    dataLancamentoFim: filter.dataLancamentoFim,
                    searchTerm: filter.searchTerm,
                    codFornecedor: filter.codFornecedor,
                    codEmpresa: filter.codEmpresa,
                    codFilial: filter.codFilial,
                    page: page,
                    pageSize: filter.pageSize,
                  ),
                  clientToken: clientToken,
                  bridgeTimeoutMs: bridgeTimeoutMs,
                  hubPresenceOnlineAgentIdsSnapshot:
                      hubPresenceOnlineAgentIdsSnapshot,
                  hubConnectedFromApprovedCatalogRow:
                      hubConnectedFromApprovedCatalogRow,
                ),
          );
}
