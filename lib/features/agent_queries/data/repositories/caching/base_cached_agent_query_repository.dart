import 'dart:math' as math;

import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_batch_item_rows_mapper.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_read_only_batch_options.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_result_completeness.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_persistence.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_prefetch.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_sql_repository_execution.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/agent_query_facts_bucket_batch_support.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_bucket_plan.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_cache_control.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_key_prefix.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/cache/consolidation_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cache/consolidation_storage_mode.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_cache_invalidate_scope.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_bridge_limits.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:result_dart/result_dart.dart';

typedef AgentQuerySingleLoad<Filter, Row> =
    Future<AppResult<List<Row>>> Function({
      required String userId,
      required String agentId,
      required Filter filter,
      String? clientToken,
      int? bridgeTimeoutMs,
      Set<String>? hubPresenceOnlineAgentIdsSnapshot,
      bool? hubConnectedFromApprovedCatalogRow,
      AgentQueriesCancelScope? cancelScope,
      AgentQueryLoadPolicy cachePolicy,
    });

/// Shared read-through / write-behind logic for per-bucket fact caching.
abstract base class BaseCachedAgentQueryRepository<Filter, Row extends Object>
    implements AgentQueryCacheControl {
  BaseCachedAgentQueryRepository({
    required this._delegateLoad,
    required this._factsStore,
    required this._strategy,
    required this._bucketBatchSupport,
    this._agentQueriesRepository,
    DateTime Function()? clock,
    int? bucketLoadConcurrency,
    bool? useExecuteBatchForBuckets,
  }) : _clock = clock ?? DateTime.now,
       _bucketLoadConcurrency =
           bucketLoadConcurrency ??
           AppEnvironment.agentQueryFactsBucketLoadConcurrency,
       _useExecuteBatchForBuckets =
           useExecuteBatchForBuckets ??
           AppEnvironment.agentQueryFactsBucketUseExecuteBatch;

  final AgentQuerySingleLoad<Filter, Row> _delegateLoad;
  final AgentQueryFactsStore _factsStore;
  final AgentQueryCacheStrategy<Filter, Row> _strategy;
  final AgentQueriesRepository? _agentQueriesRepository;
  final AgentQueryFactsBucketBatchSupport<Filter, Row> _bucketBatchSupport;
  final DateTime Function() _clock;
  final int _bucketLoadConcurrency;
  final bool _useExecuteBatchForBuckets;

  AgentQueryCacheStrategy<Filter, Row> get strategy => _strategy;

  AgentQueryFactsStore get factsStore => _factsStore;

  @override
  AgentQueryFactKind get factKind => _strategy.factKind;

  Future<AppResult<List<Row>>> loadWithCache({
    required String userId,
    required String agentId,
    required Filter filter,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
  }) async {
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }
    // Empty plans and cache hits can both skip the SQL repository entirely.
    final validationError = _bucketBatchSupport.validationError(filter);
    if (validationError != null) {
      return AgentSqlRepositoryExecution.invalidFilters<List<Row>>(
        message: validationError,
        operation: _bucketBatchSupport.operation,
        agentId: agentId.trim(),
      );
    }
    if (cachePolicy == AgentQueryLoadPolicy.networkOnly ||
        _strategy.storageMode == ConsolidationStorageMode.derivedOnly) {
      final result = await _delegateLoad(
        userId: userId,
        agentId: agentId,
        filter: filter,
        clientToken: clientToken,
        bridgeTimeoutMs: bridgeTimeoutMs,
        hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
        hubConnectedFromApprovedCatalogRow: hubConnectedFromApprovedCatalogRow,
        cancelScope: cancelScope,
        cachePolicy: cachePolicy,
      );
      return cancelScope?.isCancelled ?? false
          ? const Failure(OperationCancelledFailure())
          : result;
    }

    final guard = AgentQueryFactsPrefetch.guardFor(_factsStore);
    final plan = _strategy.planBuckets(
      filter: filter,
      clock: _clock(),
      policy: cachePolicy,
    );

    final closedBucketIds = plan.closedBucketIds.toSet();
    final prefetchedPayloads = await _readClosedBucketPayloads(
      userId: userId,
      agentId: agentId,
      rangeFilter: filter,
      plan: plan,
      cachePolicy: cachePolicy,
    );

    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }

    final needNetworkBucketIds = _resolveNeedNetworkBucketIds(
      userId: userId,
      agentId: agentId,
      rangeFilter: filter,
      plan: plan,
      prefetchedPayloads: prefetchedPayloads,
    );

    final Map<String, AppResult<List<Row>>> prefetchedNetworkResults;
    if (needNetworkBucketIds.isEmpty) {
      prefetchedNetworkResults = <String, AppResult<List<Row>>>{};
    } else if (_strategy.rangeBucketId != null) {
      prefetchedNetworkResults =
          await _loadNetworkBucketsPreferringContiguousCoalesce(
            userId: userId,
            agentId: agentId,
            rangeFilter: filter,
            allBucketIds: plan.allBucketIdsInRange,
            needNetworkBucketIds: needNetworkBucketIds,
            cachePolicy: cachePolicy,
            clientToken: clientToken,
            bridgeTimeoutMs: bridgeTimeoutMs,
            hubPresenceOnlineAgentIdsSnapshot:
                hubPresenceOnlineAgentIdsSnapshot,
            hubConnectedFromApprovedCatalogRow:
                hubConnectedFromApprovedCatalogRow,
            cancelScope: cancelScope,
          );
    } else {
      prefetchedNetworkResults = await _loadNetworkBucketsViaExecuteBatch(
        userId: userId,
        agentId: agentId,
        rangeFilter: filter,
        networkBucketIds: needNetworkBucketIds,
        cachePolicy: cachePolicy,
        clientToken: clientToken,
        bridgeTimeoutMs: bridgeTimeoutMs,
        hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
        hubConnectedFromApprovedCatalogRow: hubConnectedFromApprovedCatalogRow,
        cancelScope: cancelScope,
      );
    }

    final denied = _accessFailure(prefetchedNetworkResults.values);
    if (denied != null) return Failure(denied);
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }

    final writes = <AgentQueryFactWrite>[];
    final removals = <String>{};
    // A network miss for a different day may outlive a cached day's grant.
    bool lostCacheHit() => prefetchedPayloads.keys.any(
      (key) => !removals.contains(key) && !guard(key),
    );
    if (lostCacheHit()) return const Failure(OperationCancelledFailure());
    final result = await _loadBucketsInWaves(
      bucketIds: plan.allBucketIdsInRange,
      parent: cancelScope,
      loadBucket: (bucketId, scope) => _loadBucket(
        userId: userId,
        agentId: agentId,
        rangeFilter: filter,
        bucketId: bucketId,
        cachePolicy: cachePolicy,
        writes: writes,
        removals: removals,
        isClosed: closedBucketIds.contains(bucketId),
        prefetchedPayload:
            prefetchedPayloads[_strategy.storageKey(
              userId: userId,
              agentId: agentId,
              bucketId: bucketId,
              rangeFilter: filter,
            )],
        prefetchedNetworkResult: prefetchedNetworkResults[bucketId],
        clientToken: clientToken,
        bridgeTimeoutMs: bridgeTimeoutMs,
        hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
        hubConnectedFromApprovedCatalogRow: hubConnectedFromApprovedCatalogRow,
        cancelScope: scope,
      ),
    );

    // Access denial invalidates every pending change, including successful
    // earlier days and evictions queued for malformed cached payloads.
    if (_deniesAccess(result.exceptionOrNull())) return result;
    if ((cancelScope?.isCancelled ?? false) || lostCacheHit()) {
      return const Failure(OperationCancelledFailure());
    }

    if (writes.isNotEmpty || removals.isNotEmpty) {
      await _factsStore.tryWritePayloads(
        writes,
        removeKeys: removals,
        guard: guard,
        refresh: cachePolicy == AgentQueryLoadPolicy.forceRefresh,
      );
      if ((cancelScope?.isCancelled ?? false) || lostCacheHit()) {
        return const Failure(OperationCancelledFailure());
      }
    }

    return result;
  }

  bool _deniesAccess(AppFailure? failure) =>
      failure is SessionFailure || failure is AuthorizationFailure;

  AppFailure? _accessFailure(Iterable<AppResult<List<Row>>> results) {
    for (final result in results) {
      final failure = result.exceptionOrNull();
      if (_deniesAccess(failure)) return failure;
    }
    return null;
  }

  List<String> _resolveNeedNetworkBucketIds({
    required String userId,
    required String agentId,
    required Filter rangeFilter,
    required AgentQueryBucketPlan plan,
    required Map<String, List<int>> prefetchedPayloads,
  }) {
    final needNetwork = <String>[];
    final requiredIds = plan.networkBucketIds.toSet();
    for (final bucketId in plan.allBucketIdsInRange) {
      if (requiredIds.contains(bucketId)) {
        needNetwork.add(bucketId);
        continue;
      }
      final storageKey = _strategy.storageKey(
        userId: userId,
        agentId: agentId,
        bucketId: bucketId,
        rangeFilter: rangeFilter,
      );
      if (!prefetchedPayloads.containsKey(storageKey)) {
        needNetwork.add(bucketId);
      }
    }
    return needNetwork;
  }

  /// Coalesce consecutive missing days or months. Batch isolated misses.
  Future<Map<String, AppResult<List<Row>>>>
  _loadNetworkBucketsPreferringContiguousCoalesce({
    required List<String> allBucketIds,
    required String userId,
    required String agentId,
    required Filter rangeFilter,
    required List<String> needNetworkBucketIds,
    required AgentQueryLoadPolicy cachePolicy,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final results = <String, AppResult<List<Row>>>{};
    final singles = <String>[];
    for (final run in _contiguousRuns(
      allBucketIds,
      needNetworkBucketIds.toSet(),
    )) {
      if (run.length >= 2) {
        final grouped = await _loadNetworkBucketsViaRangeCoalesce(
          userId: userId,
          agentId: agentId,
          rangeFilter: rangeFilter,
          needNetworkBucketIds: run,
          cachePolicy: cachePolicy,
          clientToken: clientToken,
          bridgeTimeoutMs: bridgeTimeoutMs,
          hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
          hubConnectedFromApprovedCatalogRow:
              hubConnectedFromApprovedCatalogRow,
          cancelScope: cancelScope,
        );
        if (_deniesAccess(grouped[run.first]?.exceptionOrNull())) {
          return grouped;
        }
        if (_strategy.factKind == AgentQueryFactKind.monthlyParcels &&
            AgentSqlResultCompleteness.reachedRowLimit(
              grouped[run.first]?.exceptionOrNull(),
            ) &&
            !(cancelScope?.isCancelled ?? false)) {
          // Retry with the original per-month bounds. Never split truncated rows.
          singles.addAll(run);
        } else {
          results.addAll(grouped);
        }
      } else {
        singles.addAll(run);
      }
    }
    if (singles.isNotEmpty) {
      results.addAll(
        await _loadNetworkBucketsViaExecuteBatch(
          userId: userId,
          agentId: agentId,
          rangeFilter: rangeFilter,
          networkBucketIds: singles,
          cachePolicy: cachePolicy,
          clientToken: clientToken,
          bridgeTimeoutMs: bridgeTimeoutMs,
          hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
          hubConnectedFromApprovedCatalogRow:
              hubConnectedFromApprovedCatalogRow,
          cancelScope: cancelScope,
        ),
      );
    }
    return results;
  }

  // The plan already contains every calendar bucket in order, including
  // partial boundaries. A cache hit ends the run regardless of granularity.
  Iterable<List<String>> _contiguousRuns(
    List<String> all,
    Set<String> missing,
  ) sync* {
    var run = <String>[];
    for (final id in all) {
      if (missing.contains(id)) {
        run.add(id);
      } else if (run.isNotEmpty) {
        yield run;
        run = <String>[];
      }
    }
    if (run.isNotEmpty) yield run;
  }

  bool _matchesBucket(List<Row> rows, String bucketId) {
    final keyOf = _strategy.rangeBucketId;
    return keyOf == null || rows.every((row) => keyOf(row) == bucketId);
  }

  AppResult<List<Row>> _unexpectedPeriod() => Failure(
    UnknownFailure(
      message: 'Agent returned rows outside the requested period',
      context: <String, Object?>{
        'operation': _bucketBatchSupport.operation,
        AgentSqlRpcFailureUiKey.field:
            AgentSqlRpcFailureUiKey.unexpectedAgentResponse,
      },
    ),
  );

  List<Row>? _tryDecodePayload(
    List<int> bytes, {
    required String storageKey,
    required String bucketId,
  }) {
    try {
      final rows = _strategy.decodePayload(bytes);
      if (!_matchesBucket(rows, bucketId)) {
        throw const FormatException('Fact rows belong to a different period');
      }
      return rows;
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Agent query facts row decode failed; treating as miss',
        context: <String, Object?>{
          'operation': 'decodePayload',
          'queryKey': _strategy.queryKey.name,
          'storageKeyHash': storageKey.hashCode,
        },
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<Map<String, AppResult<List<Row>>>>
  _loadNetworkBucketsViaRangeCoalesce({
    required String userId,
    required String agentId,
    required Filter rangeFilter,
    required List<String> needNetworkBucketIds,
    required AgentQueryLoadPolicy cachePolicy,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final networkPolicy = cachePolicy == AgentQueryLoadPolicy.defaultLoad
        ? AgentQueryLoadPolicy.forceRefresh
        : cachePolicy;
    final coalesceFilter = _strategy.networkCoalesceFilter(
      rangeFilter: rangeFilter,
      needNetworkBucketIds: needNetworkBucketIds,
    );
    final result = cancelScope?.isCancelled ?? false
        ? Failure<List<Row>, AppFailure>(const OperationCancelledFailure())
        : await _delegateLoad(
            userId: userId,
            agentId: agentId,
            filter: coalesceFilter,
            clientToken: clientToken,
            bridgeTimeoutMs: bridgeTimeoutMs,
            hubPresenceOnlineAgentIdsSnapshot:
                hubPresenceOnlineAgentIdsSnapshot,
            hubConnectedFromApprovedCatalogRow:
                hubConnectedFromApprovedCatalogRow,
            cancelScope: cancelScope,
            cachePolicy: networkPolicy,
          );

    final rows = result.getOrNull();
    if (rows == null) {
      final failure = result.exceptionOrNull()!;
      return {
        for (final bucketId in needNetworkBucketIds)
          bucketId: Failure<List<Row>, AppFailure>(failure),
      };
    }

    final grouped = _strategy.groupRowsByBucket(
      rows: rows,
      bucketIds: needNetworkBucketIds,
    );
    // Grouping skips unrequested dates. A dropped row must not turn into an
    // empty refresh that deletes a valid fact for the requested period.
    final groupedCount = grouped.values.fold<int>(
      0,
      (n, bucket) => n + bucket.length,
    );
    if (groupedCount != rows.length) {
      final failure = _unexpectedPeriod();
      return {for (final id in needNetworkBucketIds) id: failure};
    }
    return {
      for (final entry in grouped.entries)
        entry.key: Success<List<Row>, AppFailure>(entry.value),
    };
  }

  @override
  Future<void> invalidateCache(AgentQueryCacheInvalidateScope scope) async {
    switch (scope) {
      case AgentQueryCacheInvalidateBucket(
        :final userId,
        :final agentId,
        :final factKind,
        :final cacheScopeId,
        :final bucketId,
      ):
        if (factKind != _strategy.factKind) {
          return;
        }
        await _factsStore.removeKey(
          _storageKeyForScope(
            userId: userId,
            agentId: agentId,
            cacheScopeId: cacheScopeId,
            bucketId: bucketId,
          ),
        );
      case AgentQueryCacheInvalidateUser(:final userId):
        await _factsStore.removeMatching(
          AgentQueryFactsKeyPrefix.forUser(userId),
        );
      case AgentQueryCacheInvalidateAgent(:final userId, :final agentId):
        await _factsStore.removeMatching(
          AgentQueryFactsKeyPrefix.forAgent(userId: userId, agentId: agentId),
        );
      case AgentQueryCacheInvalidateFactKind(:final userId, :final factKind):
        if (factKind != _strategy.factKind) {
          return;
        }
        await _factsStore.removeMatchingFactKind(
          userId: userId,
          factKind: factKind,
        );
    }
  }

  String _storageKeyForScope({
    required String userId,
    required String agentId,
    required String cacheScopeId,
    required String bucketId,
  }) {
    return '${AgentQueryFactsKeyPrefix.forAgent(userId: userId, agentId: agentId)}${_strategy.factKind.name}:$cacheScopeId:$bucketId';
  }

  Future<AppResult<List<Row>>> _loadBucketsInWaves({
    required List<String> bucketIds,
    required AgentQueriesCancelScope? parent,
    required Future<AppResult<List<Row>>> Function(
      String bucketId,
      AgentQueriesCancelScope? scope,
    )
    loadBucket,
  }) async {
    final waveSize = math.max(1, _bucketLoadConcurrency);
    final rows = <Row>[];
    // A caller may share its scope with other agents. Cancel only siblings
    // in this load, forwarding navigation and deadline cancellation down.
    final child = waveSize > 1 && bucketIds.length > 1
        ? AgentQueriesCancelScope.forDeadline(
            parent: parent,
            deadline: parent?.deadline,
            diagnostics: parent?.diagnostics,
          )
        : null;
    final unregister = child == null
        ? null
        : parent?.registerLocalCancellation(
            () => child.cancelAll(
              reason:
                  parent.cancellationFailure ??
                  const OperationCancelledFailure(),
            ),
          );
    AppFailure? denied;
    AppFailure? firstFailure;
    Future<AppResult<List<Row>>> load(String id) async {
      final result = await loadBucket(id, child ?? parent);
      final failure = result.exceptionOrNull();
      if (failure != null && _deniesAccess(failure)) {
        denied ??= failure;
        child?.cancelAll(reason: failure);
      }
      return result;
    }

    try {
      for (var start = 0; start < bucketIds.length; start += waveSize) {
        final end = math.min(start + waveSize, bucketIds.length);
        final chunk = await Future.wait(
          bucketIds.getRange(start, end).map(load),
        );
        if (denied != null) return Failure(denied!);
        if (parent?.isCancelled ?? false) {
          return const Failure(OperationCancelledFailure());
        }
        for (final result in chunk) {
          firstFailure ??= result.exceptionOrNull();
          if (firstFailure == null) rows.addAll(result.getOrThrow());
        }
      }
      return firstFailure == null ? Success(rows) : Failure(firstFailure);
    } finally {
      unregister?.call();
    }
  }

  Future<Map<String, List<int>>> _readClosedBucketPayloads({
    required String userId,
    required String agentId,
    required Filter rangeFilter,
    required AgentQueryBucketPlan plan,
    required AgentQueryLoadPolicy cachePolicy,
  }) async {
    if (cachePolicy == AgentQueryLoadPolicy.forceRefresh) {
      return const <String, List<int>>{};
    }
    final storageKeys = <String>[];
    for (final bucketId in plan.allBucketIdsInRange) {
      if (plan.networkBucketIds.contains(bucketId)) {
        continue;
      }
      storageKeys.add(
        _strategy.storageKey(
          userId: userId,
          agentId: agentId,
          bucketId: bucketId,
          rangeFilter: rangeFilter,
        ),
      );
    }
    if (storageKeys.isEmpty) {
      return const <String, List<int>>{};
    }
    return AgentQueryFactsPrefetch.readPayloads(
      store: _factsStore,
      storageKeys: storageKeys,
      schemaVersion: _strategy.schemaVersion,
    );
  }

  Future<Map<String, AppResult<List<Row>>>> _loadNetworkBucketsViaExecuteBatch({
    required String userId,
    required String agentId,
    required Filter rangeFilter,
    required List<String> networkBucketIds,
    required AgentQueryLoadPolicy cachePolicy,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final agentQueriesRepository = _agentQueriesRepository;
    if (networkBucketIds.isEmpty ||
        !_useExecuteBatchForBuckets ||
        agentQueriesRepository == null) {
      return <String, AppResult<List<Row>>>{};
    }

    final batchSupport = _bucketBatchSupport;
    final networkPolicy = cachePolicy == AgentQueryLoadPolicy.defaultLoad
        ? AgentQueryLoadPolicy.forceRefresh
        : cachePolicy;
    final effectiveBridgeTimeoutMs = batchSupport.resolveBridgeTimeoutMs(
      bridgeTimeoutMs,
    );
    final results = <String, AppResult<List<Row>>>{};

    for (
      var chunkStart = 0;
      chunkStart < networkBucketIds.length;
      chunkStart += kAgentSqlExecuteBatchMaxCommands
    ) {
      final chunkEnd = math.min(
        chunkStart + kAgentSqlExecuteBatchMaxCommands,
        networkBucketIds.length,
      );
      final chunkBucketIds = networkBucketIds.sublist(chunkStart, chunkEnd);
      final bucketIdsByExecutionIndex = <int, String>{};
      final commands = <AgentSqlExecuteBatchCommand>[];

      for (var i = 0; i < chunkBucketIds.length; i++) {
        final bucketId = chunkBucketIds[i];
        bucketIdsByExecutionIndex[i] = bucketId;
        final bucketFilter = _strategy.filterForBucket(
          rangeFilter: rangeFilter,
          bucketId: bucketId,
        );
        commands.add(
          batchSupport.commandForBucket(
            bucketFilter: bucketFilter,
            agentId: agentId,
            executionOrder: i,
          ),
        );
      }

      final batchRequest = AgentSqlExecuteBatchRequest(
        agentId: agentId,
        requestingUserId: userId,
        hubPresenceOnlineAgentIdsSnapshot: hubPresenceOnlineAgentIdsSnapshot,
        hubConnectedFromApprovedCatalogRow: hubConnectedFromApprovedCatalogRow,
        commands: commands,
        clientToken: clientToken,
        bridgeTimeoutMs: effectiveBridgeTimeoutMs,
        options: AgentSqlReadOnlyBatchOptions.dashboard(
          sqlTimeoutMs: math.min(
            effectiveBridgeTimeoutMs,
            AgentSqlBridgeLimits.sqlTimeoutMsMax,
          ),
          maxRows: batchSupport.batchMaxRows,
        ),
        skipTransportCache: batchSupport.bypassTransportCache(networkPolicy),
      );

      final batchResult = cancelScope?.isCancelled ?? false
          ? const Failure<AgentSqlBatchExecutionResult, AppFailure>(
              OperationCancelledFailure(),
            )
          : await agentQueriesRepository.executeSqlBatch(
              batchRequest,
              cancelScope: cancelScope,
            );
      final execution = batchResult.getOrNull();
      if (execution == null) {
        final failure = batchResult.exceptionOrNull()!;
        if (_deniesAccess(failure)) {
          return {chunkBucketIds.first: Failure(failure)};
        }
        for (final bucketId in chunkBucketIds) {
          results[bucketId] = Failure<List<Row>, AppFailure>(failure);
        }
        continue;
      }

      final byIndex = execution.indexByCommand(expectedCount: commands.length);

      for (var i = 0; i < chunkBucketIds.length; i++) {
        final bucketId = bucketIdsByExecutionIndex[i]!;
        final mapped = AgentSqlBatchItemRowsMapper.mapRowsForIndex<Row>(
          byIndex,
          i,
          batchSupport.mapRow,
          operation: batchSupport.operation,
          maxRows: batchSupport.batchMaxRows,
        );
        if (mapped.failure != null) {
          results[bucketId] = Failure<List<Row>, AppFailure>(mapped.failure!);
          continue;
        }

        results[bucketId] = _matchesBucket(mapped.rows, bucketId)
            ? Success<List<Row>, AppFailure>(mapped.rows)
            : _unexpectedPeriod();
      }
    }

    return results;
  }

  Future<AppResult<List<Row>>> _loadBucket({
    required String userId,
    required String agentId,
    required Filter rangeFilter,
    required String bucketId,
    required AgentQueryLoadPolicy cachePolicy,
    required List<AgentQueryFactWrite> writes,
    required Set<String> removals,
    required bool isClosed,
    List<int>? prefetchedPayload,
    AppResult<List<Row>>? prefetchedNetworkResult,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
  }) async {
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }
    final storageKey = _strategy.storageKey(
      userId: userId,
      agentId: agentId,
      bucketId: bucketId,
      rangeFilter: rangeFilter,
    );

    // Only closed, reusable buckets were included in the initial read.
    if (prefetchedPayload != null) {
      final decoded = _tryDecodePayload(
        prefetchedPayload,
        storageKey: storageKey,
        bucketId: bucketId,
      );
      if (decoded != null) {
        return Success<List<Row>, AppFailure>(decoded);
      }
      removals.add(storageKey);
    }

    var result = prefetchedNetworkResult;
    if (result == null) {
      final bucketFilter = _strategy.filterForBucket(
        rangeFilter: rangeFilter,
        bucketId: bucketId,
      );
      final networkPolicy = cachePolicy == AgentQueryLoadPolicy.defaultLoad
          ? AgentQueryLoadPolicy.forceRefresh
          : cachePolicy;
      result = cancelScope?.isCancelled ?? false
          ? Failure<List<Row>, AppFailure>(const OperationCancelledFailure())
          : await _delegateLoad(
              userId: userId,
              agentId: agentId,
              filter: bucketFilter,
              clientToken: clientToken,
              bridgeTimeoutMs: bridgeTimeoutMs,
              hubPresenceOnlineAgentIdsSnapshot:
                  hubPresenceOnlineAgentIdsSnapshot,
              hubConnectedFromApprovedCatalogRow:
                  hubConnectedFromApprovedCatalogRow,
              cancelScope: cancelScope,
              cachePolicy: networkPolicy,
            );
    }
    final rows = result.getOrNull();
    if (prefetchedNetworkResult == null &&
        rows != null &&
        !_matchesBucket(rows, bucketId)) {
      return _unexpectedPeriod();
    }
    if (isClosed &&
        rows != null &&
        ConsolidationCatalog.mayPersist(
          factKind: _strategy.factKind,
          writer: _strategy.queryKey,
        )) {
      if (rows.isNotEmpty) {
        writes.add((
          storageKey: storageKey,
          payload: _strategy.encodePayload(rows),
          schemaVersion: _strategy.schemaVersion,
        ));
      } else if (cachePolicy == AgentQueryLoadPolicy.forceRefresh) {
        // An empty success can be transient. Revalidate on the next load
        // instead of serving an obsolete fact or persisting an empty one.
        removals.add(storageKey);
      }
    }
    return result;
  }
}
