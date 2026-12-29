import 'package:colmeia/features/agent_queries/domain/cache/agent_query_bucket_plan.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';
import 'package:colmeia/features/agent_queries/domain/cache/consolidation_storage_mode.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';

/// Per-report consolidation and serialization for the facts store.
abstract interface class AgentQueryCacheStrategy<Filter, Row> {
  AgentQueryKey get queryKey;

  AgentQueryFactKind get factKind;

  int get schemaVersion;

  ConsolidationStorageMode get storageMode;

  AgentQueryBucketPlan planBuckets({
    required Filter filter,
    required DateTime clock,
    required AgentQueryLoadPolicy policy,
  });

  Filter filterForBucket({
    required Filter rangeFilter,
    required String bucketId,
  });

  /// Identifies the calendar bucket of a range row. Null for aggregates
  /// that must be queried separately for each period.
  String Function(Row row)? get rangeBucketId;

  /// Filter used for a coalesced network load of [needNetworkBucketIds].
  ///
  /// Default implementations may return [rangeFilter]. Coalesce-capable
  /// strategies should narrow to the span of missing buckets when possible.
  Filter networkCoalesceFilter({
    required Filter rangeFilter,
    required List<String> needNetworkBucketIds,
  });

  List<Row> decodePayload(List<int> bytes);

  List<int> encodePayload(List<Row> rows);

  /// Stable scope segment for [storageKey] (filter dimensions, not dates).
  String cacheScopeId(Filter filter);

  String storageKey({
    required String userId,
    required String agentId,
    required String bucketId,
    required Filter rangeFilter,
  });

  bool isBucketClosed({required String bucketId, required DateTime clock});
}

extension AgentQueryRangeGrouping<Filter, Row>
    on AgentQueryCacheStrategy<Filter, Row> {
  /// Split one response in input order. Empty buckets are significant for
  /// refreshes, and unsolicited buckets must never become cached facts.
  Map<String, List<Row>> groupRowsByBucket({
    required List<Row> rows,
    required List<String> bucketIds,
  }) {
    final keyOf = rangeBucketId;
    if (keyOf == null) {
      throw UnsupportedError('Range coalescing is not supported for $queryKey');
    }
    final grouped = {for (final id in bucketIds) id: <Row>[]};
    if (grouped.isEmpty) return grouped;
    for (final row in rows) {
      grouped[keyOf(row)]?.add(row);
    }
    return grouped;
  }
}
