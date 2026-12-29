import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_parcelas_mensal_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_diario_vendas_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_prefetch.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/overview/domain/entities/overview_progressive_snapshot.dart';
import 'package:colmeia/features/overview/domain/entities/overview_section_request.dart';

/// Detects whether closed daily/monthly fact buckets are already on disk so
/// overview can omit those sections from SQL and load them via cached use
/// cases instead of a cold-start merged batch.
final class OverviewCachedFactsWarmthChecker {
  OverviewCachedFactsWarmthChecker({
    required this._factsStore,
    this._dailyStrategy = const ResumoTotalDiarioVendasCacheStrategy(),
    this._monthlyStrategy = const ResumoParcelasMensalCacheStrategy(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final AgentQueryFactsStore _factsStore;
  final ResumoTotalDiarioVendasCacheStrategy _dailyStrategy;
  final ResumoParcelasMensalCacheStrategy _monthlyStrategy;
  final DateTime Function() _clock;

  Future<AgentQueryFactsPrefetch?> prefetchDailyMonthlyFacts({
    required String userId,
    required List<AgentQueryTarget> targets,
    required ResumoTotalDiarioVendasFilter dailyFilter,
    required ResumoParcelasMensalFilter monthlyFilter,
    AgentQueryFactsPrefetch? load,
    OverviewSectionRequest sectionRequest = OverviewSectionRequest.full,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    if (cachePolicy != AgentQueryLoadPolicy.defaultLoad || targets.isEmpty) {
      return null;
    }

    final sections = sectionRequest.sectionBatchSections;
    final clock = _clock();
    final dailyBuckets =
        sections.contains(OverviewProgressiveSection.dailySales)
        ? _dailyStrategy
              .planBuckets(
                filter: dailyFilter,
                clock: clock,
                policy: cachePolicy,
              )
              .closedBucketIds
        : const <String>[];
    final monthlyBuckets =
        sections.contains(OverviewProgressiveSection.monthlyParcels)
        ? _monthlyStrategy
              .planBuckets(
                filter: monthlyFilter,
                clock: clock,
                policy: cachePolicy,
              )
              .closedBucketIds
        : const <String>[];
    final prefetch = load ?? AgentQueryFactsPrefetch(_factsStore);

    for (final target in targets) {
      for (final bucketId in dailyBuckets) {
        final key = _dailyStrategy.storageKey(
          userId: userId,
          agentId: target.agentId,
          bucketId: bucketId,
          rangeFilter: dailyFilter,
        );
        if (!await prefetch.probe(key, _dailyStrategy.schemaVersion)) {
          return null;
        }
      }
      for (final bucketId in monthlyBuckets) {
        final key = _monthlyStrategy.storageKey(
          userId: userId,
          agentId: target.agentId,
          bucketId: bucketId,
          rangeFilter: monthlyFilter,
        );
        if (!await prefetch.probe(key, _monthlyStrategy.schemaVersion)) {
          return null;
        }
      }
    }
    return prefetch;
  }
}
