import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_sql_local_date.dart';
import 'package:colmeia/features/agent_queries/data/models/resumo_parcelas_dia_semana_usuario_row_model.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_dia_semana_usuario_sql.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_sql_repository_execution.dart';
import 'package:colmeia/features/agent_queries/data/repositories/progressive_report_loader.dart';
import 'package:colmeia/features/agent_queries/data/repositories/scoped_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_progress.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_usuario_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/progressive_report_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_parcelas_dia_semana_usuario_repository.dart';
import 'package:flutter/foundation.dart';

class ResumoParcelasDiaSemanaUsuarioRepositoryImpl
    implements
        ResumoParcelasDiaSemanaUsuarioRepository,
        ProgressiveReportRepository<
          ResumoParcelasDiaSemanaFilter,
          ResumoParcelasDiaSemanaUsuarioRow
        > {
  ResumoParcelasDiaSemanaUsuarioRepositoryImpl(this._agentQueriesRepository);

  static const String _operation = 'loadResumoParcelasDiaSemanaUsuario';

  final AgentQueriesRepository _agentQueriesRepository;

  @override
  Future<AppResult<List<ResumoParcelasDiaSemanaUsuarioRow>>> load({
    required String userId,
    required String agentId,
    required ResumoParcelasDiaSemanaFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    AgentQueriesCancelScope? cancelScope,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
  }) async {
    final validationError = filter.validationError();
    if (validationError != null) {
      return AgentSqlRepositoryExecution.invalidFilters<
        List<ResumoParcelasDiaSemanaUsuarioRow>
      >(
        message: validationError,
        operation: _operation,
        agentId: agentId.trim(),
      );
    }

    final periodAndFlagsParams = <String, Object?>{
      'dataVendaInicio': AgentQueriesSqlLocalDate.format(
        filter.dataVendaInicio,
      ),
      'dataVendaFim': AgentQueriesSqlLocalDate.format(filter.dataVendaFim),
      'origem': filter.trimmedOrigem,
      'geraFinanceiro': filter.trimmedGeraFinanceiro,
      'preVenda': filter.trimmedPreVenda,
    };
    final request = AgentSqlExecuteRequest(
      agentId: agentId,
      requestingUserId: userId,
      hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
      hubConnectedFromApprovedCatalogRow: hubConnectedFromApprovedCatalogRow,
      sql: ResumoParcelasDiaSemanaUsuarioSql.query(
        codEmpresa: filter.codEmpresa,
        codFilial: filter.codFilial,
        codVendedor: filter.codVendedor,
      ),
      clientToken: clientToken,
      bridgeTimeoutMs:
          bridgeTimeoutMs ?? AppEnvironment.agentSqlBridgeTimeoutMs,
      namedParams: periodAndFlagsParams,
      executeOptions: const AgentSqlExecuteOptions(
        executionMode: AgentSqlExecutionMode.preserve,
        preferDbStreaming: true,
        maxRows:
            AgentQueriesBoundedResultMaxRows.resumoParcelasDiaSemanaUsuario,
      ),
      useRelay: true,
      relayMode: AgentSqlRelayMode.streaming,
    );

    return AgentSqlRepositoryExecution.execute<
      List<ResumoParcelasDiaSemanaUsuarioRow>
    >(
      agentQueriesRepository: _agentQueriesRepository,
      request: request,
      cancelScope: cancelScope,
      operation: _operation,
      agentId: agentId.trim(),
      unexpectedRowsLogMessage:
          'Unexpected row shape for ResumoParcelasDiaSemanaUsuario',
      maxRows: AgentQueriesBoundedResultMaxRows.resumoParcelasDiaSemanaUsuario,
      mapExecution: (executionResult) => _mapExecutionToRows(
        executionResult,
        agentId: agentId.trim(),
        filter: filter,
      ),
    );
  }

  List<ResumoParcelasDiaSemanaUsuarioRow> _mapExecutionToRows(
    AgentSqlExecutionResult executionResult, {
    required String agentId,
    required ResumoParcelasDiaSemanaFilter filter,
  }) {
    final rows = executionResult.rows
        .map(
          (row) =>
              ResumoParcelasDiaSemanaUsuarioRowModel.fromMap(row).toEntity(),
        )
        .toList(growable: false);
    if (kDebugMode && rows.isNotEmpty) {
      final numeros = rows.map((r) => r.diaSemanaNumero).toList()..sort();
      final branchKeys = <String>{};
      final weekdayNums = <int>{};
      final usuarioNames = <String>{};
      final compoundKeys = <String>{};
      for (final r in rows) {
        branchKeys.add('${r.codEmpresa}:${r.codFilial}');
        weekdayNums.add(r.diaSemanaNumero);
        usuarioNames.add(r.nomeUsuario);
        compoundKeys.add(
          '${r.codEmpresa}|${r.codFilial}|${r.nomeUsuario}|${r.diaSemanaNumero}',
        );
      }
      AppLogger.debug(
        'ResumoParcelasDiaSemanaUsuario load summary',
        context: <String, Object?>{
          'operation': _operation,
          'agentId': agentId,
          'rowCount': rows.length,
          'diaSemanaNumeroMin': numeros.first,
          'diaSemanaNumeroMax': numeros.last,
          'distinctDiaSemanaNumeroCount': weekdayNums.length,
          'distinctBranchKeyCount': branchKeys.length,
          'distinctNomeUsuarioCount': usuarioNames.length,
          'distinctCompoundKeyCount': compoundKeys.length,
          'sqlDimensionFiltersActive':
              filter.codEmpresa != null ||
              filter.codFilial != null ||
              filter.codVendedor != null,
        },
      );
    }
    return rows;
  }

  @override
  Stream<AppResult<AgentQueryProgress<ResumoParcelasDiaSemanaUsuarioRow>>>
  loadProgressively({
    required String userId,
    required String agentId,
    required ResumoParcelasDiaSemanaFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) => const ProgressiveReportLoader<ResumoParcelasDiaSemanaUsuarioRow>().load(
    parent: cancelScope,
    mapRows: (executionResult) => _mapExecutionToRows(
      executionResult,
      agentId: agentId.trim(),
      filter: filter,
    ),
    execute: (scope) =>
        ResumoParcelasDiaSemanaUsuarioRepositoryImpl(
          ScopedAgentQueriesRepository(_agentQueriesRepository, scope),
        ).load(
          userId: userId,
          agentId: agentId,
          filter: filter,
          clientToken: clientToken,
          bridgeTimeoutMs: bridgeTimeoutMs,
          hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
          hubConnectedFromApprovedCatalogRow:
              hubConnectedFromApprovedCatalogRow,
        ),
  );
}
