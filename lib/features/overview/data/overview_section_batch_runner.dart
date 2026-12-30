import 'dart:math' as math;

import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_read_only_batch_options.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_prefetch.dart';
import 'package:colmeia/features/agent_queries/data/models/resumo_parcelas_dia_semana_row_model.dart';
import 'package:colmeia/features/agent_queries/data/models/resumo_parcelas_dia_semana_usuario_row_model.dart';
import 'package:colmeia/features/agent_queries/data/models/resumo_parcelas_mensal_row_model.dart';
import 'package:colmeia/features/agent_queries/data/models/resumo_produto_venda_lucratividade_row_model.dart';
import 'package:colmeia/features/agent_queries/data/models/resumo_total_diario_vendas_row_model.dart';
import 'package:colmeia/features/agent_queries/data/orchestration/agent_query_transport_policy.dart';
import 'package:colmeia/features/agent_queries/domain/cache/calendar_bucket_closure.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy_extensions.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/overview/data/overview_batch_command_builder.dart';
import 'package:colmeia/features/overview/data/overview_batch_facts_persister.dart';
import 'package:colmeia/features/overview/data/overview_batch_load_config.dart';
import 'package:colmeia/features/overview/data/overview_batch_load_result.dart';
import 'package:colmeia/features/overview/data/overview_cached_section_loader.dart';
import 'package:colmeia/features/overview/data/overview_sql_batch_item_rows_mapper.dart';
import 'package:colmeia/features/overview/domain/entities/overview_section_request.dart';

/// Executes and maps the overview section SQL batch for a single agent target,
/// including cached-section merge and fact persistence.
final class OverviewSectionBatchRunner {
  OverviewSectionBatchRunner({
    required this._agentQueriesRepository,
    this._cachedSectionLoader,
    this._factsPersister,
    this._maxParallelReadOnlyBatchItems = 4,
    this._sqlTimeoutMs = OverviewBatchLoadConfig.sqlTimeoutMs,
    this._maxRows = OverviewBatchLoadConfig.maxRows,
    AgentQueryTransportPolicy? transportPolicy,
  }) : _transportPolicy =
           transportPolicy ??
           AgentQueryTransportPolicy(
             mode: AppEnvironment.agentQueryTransportPolicyMode,
           );

  final AgentQueriesRepository _agentQueriesRepository;
  final OverviewCachedSectionLoader? _cachedSectionLoader;
  final OverviewBatchFactsPersister? _factsPersister;
  final int _maxParallelReadOnlyBatchItems;
  final int _sqlTimeoutMs;
  final int _maxRows;
  final AgentQueryTransportPolicy _transportPolicy;

  AgentQueryFactsPrefetch? beginFactsLoad() => _factsPersister?.beginLoad();

  Future<OverviewBatchTargetResult> loadForTarget({
    required String userId,
    required AgentQueryTarget target,
    required int planBridgeTimeoutMs,
    required OverviewSectionBatchCommands batch,
    required OverviewSectionRequest sectionRequest,
    required ResumoParcelasMensalFilter mensalFilter,
    required ResumoParcelasDiaSemanaFilter weekdayFilter,
    required ResumoTotalDiarioVendasFilter dailyTotalFilter,
    required Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
    Set<String>? factsPersistedAgentIds,
  }) async {
    final started = DateTime.now();
    final batchOutcome = await executeSqlBatch(
      userId: userId,
      target: target,
      planBridgeTimeoutMs: planBridgeTimeoutMs,
      commands: batch.commands,
      hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
      cancelScope: cancelScope,
      cachePolicy: cachePolicy,
    );
    final cachedSections = await _cachedSectionLoader?.load(
      sectionRequest: sectionRequest,
      cachePolicy: cachePolicy,
      userId: userId,
      target: target,
      mensalFilter: mensalFilter,
      weekdayFilter: weekdayFilter,
      dailyTotalFilter: dailyTotalFilter,
      planBridgeTimeoutMs: planBridgeTimeoutMs,
      hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
      cancelScope: cancelScope,
    );
    final elapsedMs = DateTime.now().difference(started).inMilliseconds;
    if (batchOutcome.failure != null) {
      return targetResultWithSectionFailures(
        indexes: batch.indexes,
        target: target,
        elapsedMs: elapsedMs,
        failure: batchOutcome.failure!,
        cachedSections: cachedSections,
      );
    }

    final mapped = mergeCachedSections(
      indexes: batch.indexes,
      base: mapExecution(
        target: target,
        elapsedMs: elapsedMs,
        execution: batchOutcome.execution!,
        indexes: batch.indexes,
        dailyTotalFilter: dailyTotalFilter,
        mensalFilter: mensalFilter,
      ),
      cached: cachedSections,
    );
    await persistFacts(
      userId: userId,
      target: target,
      mensalFilter: mensalFilter,
      dailyTotalFilter: dailyTotalFilter,
      indexes: batch.indexes,
      result: mapped,
      cancelScope: cancelScope,
      cachePolicy: cachePolicy,
      factsPersistedAgentIds: factsPersistedAgentIds,
    );
    return mapped;
  }

  Future<void> persistFacts({
    required String userId,
    required AgentQueryTarget target,
    required ResumoParcelasMensalFilter mensalFilter,
    required ResumoTotalDiarioVendasFilter dailyTotalFilter,
    required OverviewSectionBatchCommandIndexes indexes,
    required OverviewBatchTargetResult result,
    required AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
    Set<String>? factsPersistedAgentIds,
  }) async {
    final persister = _factsPersister;
    if (persister == null || (cancelScope?.isCancelled ?? false)) {
      return;
    }
    // Cached repositories already persist their own misses. Only the SQL
    // sections need to be written here, including on a mixed load.
    final persisted = await persister.persistRows(
      userId: userId,
      agentId: target.agentId,
      daily: indexes.daily == null || result.dailyFailure != null
          ? null
          : (filter: dailyTotalFilter, rows: result.dailyRows),
      monthly: indexes.monthly == null || result.monthlyFailure != null
          ? null
          : (filter: mensalFilter, rows: result.monthlyRows),
      cachePolicy: cachePolicy,
    );
    if (persisted &&
        (result.dailyRows.isNotEmpty || result.monthlyRows.isNotEmpty)) {
      factsPersistedAgentIds?.add(target.agentId);
    }
  }

  OverviewBatchTargetResult mergeCachedSections({
    required OverviewSectionBatchCommandIndexes indexes,
    required OverviewBatchTargetResult base,
    required OverviewCachedSections? cached,
  }) {
    if (cached == null) {
      return base;
    }
    return OverviewBatchTargetResult(
      target: base.target,
      elapsedMs: base.elapsedMs,
      mainRows: base.mainRows,
      userRankingRows: base.userRankingRows,
      monthlyRows: indexes.monthly == null
          ? cached.monthlyRows
          : base.monthlyRows,
      weekdayRows: indexes.weekday == null
          ? cached.weekdayRows
          : base.weekdayRows,
      dailyRows: indexes.daily == null ? cached.dailyRows : base.dailyRows,
      weekdayUserRows: base.weekdayUserRows,
      lucratividadeRows: indexes.lucratividade == null
          ? cached.lucratividadeRows
          : base.lucratividadeRows,
      mainFailure: base.mainFailure,
      userRankingFailure: base.userRankingFailure,
      monthlyFailure: cached.monthlyFailure ?? base.monthlyFailure,
      weekdayFailure: cached.weekdayFailure ?? base.weekdayFailure,
      dailyFailure: cached.dailyFailure ?? base.dailyFailure,
      weekdayUserFailure: base.weekdayUserFailure,
      lucratividadeFailure:
          cached.lucratividadeFailure ?? base.lucratividadeFailure,
    );
  }

  OverviewBatchTargetResult targetResultWithSectionFailures({
    required OverviewSectionBatchCommandIndexes indexes,
    required AgentQueryTarget target,
    required int elapsedMs,
    required AppFailure failure,
    OverviewCachedSections? cachedSections,
    AppFailure? mainFailure,
  }) {
    final cached = cachedSections;
    return OverviewBatchTargetResult(
      target: target,
      elapsedMs: elapsedMs,
      monthlyRows: cached?.monthlyRows ?? const <ResumoParcelasMensalRow>[],
      weekdayRows: cached?.weekdayRows ?? const <ResumoParcelasDiaSemanaRow>[],
      dailyRows: cached?.dailyRows ?? const <ResumoTotalDiarioVendasRow>[],
      lucratividadeRows:
          cached?.lucratividadeRows ??
          const <ResumoProdutoVendaLucratividadeRow>[],
      mainFailure: mainFailure,
      monthlyFailure: indexes.monthly == null
          ? cached?.monthlyFailure
          : failure,
      weekdayFailure: indexes.weekday == null
          ? cached?.weekdayFailure
          : failure,
      dailyFailure: indexes.daily == null ? cached?.dailyFailure : failure,
      weekdayUserFailure: indexes.weekdayUser == null ? null : failure,
      lucratividadeFailure: indexes.lucratividade == null
          ? cached?.lucratividadeFailure
          : failure,
    );
  }

  OverviewBatchTargetResult mapExecution({
    required AgentQueryTarget target,
    required int elapsedMs,
    required AgentSqlBatchExecutionResult execution,
    required OverviewSectionBatchCommandIndexes indexes,
    required ResumoTotalDiarioVendasFilter dailyTotalFilter,
    required ResumoParcelasMensalFilter mensalFilter,
  }) {
    final byIndex = execution.indexByCommand();

    // Monthly SQL may use a wider history than the daily chart. Validate
    // during mapping so a bad row fails just its section, even without Hive.
    final start = mensalFilter.dataVendaInicio;
    final end = mensalFilter.dataVendaFim;
    final firstMonth = DateTime(start.year, start.month);
    final lastMonth = DateTime(end.year, end.month);
    final monthly = OverviewSqlBatchItemRowsMapper.mapRowsForOptionalIndex(
      byIndex,
      indexes.monthly,
      (row) {
        final item = ResumoParcelasMensalRowModel.fromMap(row).toEntity();
        final month = DateTime(item.ano, item.mes);
        if (item.mes < 1 ||
            item.mes > 12 ||
            month.isBefore(firstMonth) ||
            month.isAfter(lastMonth)) {
          throw const FormatException(
            'Monthly overview row outside requested period',
          );
        }
        return item;
      },
      maxRows: math.min(
        _maxRows,
        AgentQueriesBoundedResultMaxRows.resumoParcelasMensal,
      ),
    );
    final weekday = OverviewSqlBatchItemRowsMapper.mapRowsForOptionalIndex(
      byIndex,
      indexes.weekday,
      (row) => ResumoParcelasDiaSemanaRowModel.fromMap(row).toEntity(),
      maxRows: _maxRows,
    );
    final firstDay = CalendarBucketClosure.startOfDay(
      dailyTotalFilter.dataVendaInicio,
    );
    final lastDay = CalendarBucketClosure.startOfDay(
      dailyTotalFilter.dataVendaFim,
    );
    final daily = OverviewSqlBatchItemRowsMapper.mapRowsForOptionalIndex(
      byIndex,
      indexes.daily,
      (row) {
        final item = ResumoTotalDiarioVendasRowModel.fromMap(row).toEntity();
        if (item.dataVenda.isBefore(firstDay) ||
            item.dataVenda.isAfter(lastDay)) {
          throw const FormatException(
            'Daily overview row outside requested period',
          );
        }
        return item;
      },
      maxRows: math.min(
        _maxRows,
        AgentQueriesBoundedResultMaxRows.resumoTotalDiarioVendas,
      ),
    );
    final weekdayUser = OverviewSqlBatchItemRowsMapper.mapRowsForOptionalIndex(
      byIndex,
      indexes.weekdayUser,
      (row) => ResumoParcelasDiaSemanaUsuarioRowModel.fromMap(row).toEntity(),
      maxRows: math.min(
        _maxRows,
        AgentQueriesBoundedResultMaxRows.resumoParcelasDiaSemanaUsuario,
      ),
    );
    final lucratividade =
        OverviewSqlBatchItemRowsMapper.mapRowsForOptionalIndex(
          byIndex,
          indexes.lucratividade,
          (row) =>
              ResumoProdutoVendaLucratividadeRowModel.fromMap(row).toEntity(),
          maxRows: _maxRows,
        );

    return OverviewBatchTargetResult(
      target: target,
      elapsedMs: elapsedMs,
      monthlyRows: monthly.rows,
      weekdayRows: weekday.rows,
      dailyRows: daily.rows,
      weekdayUserRows: weekdayUser.rows,
      lucratividadeRows: lucratividade.rows,
      monthlyFailure: monthly.failure,
      weekdayFailure: weekday.failure,
      dailyFailure: daily.failure,
      weekdayUserFailure: weekdayUser.failure,
      lucratividadeFailure: lucratividade.failure,
    );
  }

  Future<({AgentSqlBatchExecutionResult? execution, AppFailure? failure})>
  executeSqlBatch({
    required String userId,
    required AgentQueryTarget target,
    required int planBridgeTimeoutMs,
    required List<AgentSqlExecuteBatchCommand> commands,
    required Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    // All requested sections may be served by the facts cache.
    if (commands.isEmpty) {
      return (
        execution: const AgentSqlBatchExecutionResult(
          totalCommands: 0,
          successfulCommands: 0,
          failedCommands: 0,
          items: [],
        ),
        failure: null,
      );
    }
    final batchRequest = _transportPolicy.applyBatch(
      AgentSqlExecuteBatchRequest(
        agentId: target.agentId,
        requestingUserId: userId,
        hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
        hubConnectedFromApprovedCatalogRow:
            target.hubConnectedFromApprovedCatalogRow,
        commands: commands,
        clientToken: target.clientToken,
        bridgeTimeoutMs: planBridgeTimeoutMs,
        options: AgentSqlReadOnlyBatchOptions.dashboard(
          sqlTimeoutMs: _sqlTimeoutMs,
          maxRows: _maxRows,
          maxParallelReadOnlyBatchItems: _maxParallelReadOnlyBatchItems,
        ),
        skipTransportCache: cachePolicy.bypassTransportCache,
      ),
      dashboardBatch: true,
    );
    final result = await _agentQueriesRepository.executeSqlBatch(
      batchRequest,
      cancelScope: cancelScope,
    );
    final execution = result.getOrNull();
    if (execution == null) {
      return (execution: null, failure: result.exceptionOrNull());
    }
    return (execution: execution, failure: null);
  }
}
