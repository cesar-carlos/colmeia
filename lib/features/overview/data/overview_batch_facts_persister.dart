import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_parcelas_mensal_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_diario_vendas_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_persistence.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_prefetch.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/cache/consolidation_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_row.dart';

/// Writes closed Hive fact buckets from overview section-batch rows so sales
/// screens can reuse [CachingResumo*] repositories without a second hub round.
final class OverviewBatchFactsPersister {
  OverviewBatchFactsPersister({
    required this._factsStore,
    this._dailyStrategy = const ResumoTotalDiarioVendasCacheStrategy(),
    this._monthlyStrategy = const ResumoParcelasMensalCacheStrategy(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AgentQueryFactsStore _factsStore;
  final ResumoTotalDiarioVendasCacheStrategy _dailyStrategy;
  final ResumoParcelasMensalCacheStrategy _monthlyStrategy;
  final DateTime Function() _clock;

  AgentQueryFactsPrefetch beginLoad() => AgentQueryFactsPrefetch(_factsStore);

  Future<bool> persistRows({
    required String userId,
    required String agentId,
    ({
      ResumoTotalDiarioVendasFilter filter,
      List<ResumoTotalDiarioVendasRow> rows,
    })?
    daily,
    ({ResumoParcelasMensalFilter filter, List<ResumoParcelasMensalRow> rows})?
    monthly,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    if (cachePolicy == AgentQueryLoadPolicy.networkOnly) return false;
    final refresh = cachePolicy == AgentQueryLoadPolicy.forceRefresh;
    final removals = <String>{};
    final clock = _clock();
    final writes = <AgentQueryFactWrite>[];

    bool collect<Filter, Row>(
      AgentQueryCacheStrategy<Filter, Row> strategy,
      Filter filter,
      List<Row> rows,
    ) {
      if ((!refresh && rows.isEmpty) ||
          !ConsolidationCatalog.mayPersist(
            factKind: strategy.factKind,
            writer: strategy.queryKey,
          )) {
        return true;
      }

      final plan = strategy.planBuckets(
        filter: filter,
        clock: clock,
        policy: cachePolicy,
      );
      // Open days and partial months are valid query results, even though
      // only closed buckets may be written. Reject dropped rows before any
      // empty bucket can be interpreted as an eviction.
      final grouped = strategy.groupRowsByBucket(
        rows: rows,
        bucketIds: plan.allBucketIdsInRange,
      );
      final groupedCount = grouped.values.fold<int>(
        0,
        (n, bucket) => n + bucket.length,
      );
      if (groupedCount != rows.length) return false;
      for (final bucketId in plan.closedBucketIds) {
        final bucketRows = grouped[bucketId]!;
        if (bucketRows.isEmpty && !refresh) continue;
        final key = strategy.storageKey(
          userId: userId,
          agentId: agentId,
          bucketId: bucketId,
          rangeFilter: filter,
        );
        if (bucketRows.isEmpty) {
          removals.add(key);
          continue;
        }
        writes.add((
          storageKey: key,
          payload: strategy.encodePayload(bucketRows),
          schemaVersion: strategy.schemaVersion,
        ));
      }
      return true;
    }

    if (daily != null && !collect(_dailyStrategy, daily.filter, daily.rows)) {
      return false;
    }
    if (monthly != null &&
        !collect(_monthlyStrategy, monthly.filter, monthly.rows)) {
      return false;
    }
    if (writes.isEmpty && removals.isEmpty) return true;
    return _factsStore.tryWritePayloads(
      writes,
      removeKeys: removals,
      guard: AgentQueryFactsPrefetch.guardFor(_factsStore),
      refresh: refresh,
    );
  }
}
