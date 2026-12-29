import 'dart:collection';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_result_completeness.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_request_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:result_dart/result_dart.dart';

/// Short-term cache for idempotent SQL queries to reduce redundant hub calls.
///
/// Caches successful results for a brief TTL (default 5 seconds) to handle:
/// - Rapid UI refreshes (pull-to-refresh spam)
/// - Multiple widgets requesting the same data during a single frame
/// - Back-and-forth navigation within a short window
///
/// The cache is keyed by (agentId + sql + params + clientToken) to prevent
/// stale or cross-user data leakage. Cache entries are invalidated when:
/// - TTL expires (default 5 seconds, tunable by AGENT_SQL_CACHE_TTL_MS)
/// - Maximum cache size is exceeded (LRU eviction, default 500 entries)
/// - Session changes (clientToken mismatch)
///
/// Only successful **non-empty** results are cached. Failures and empty
/// success payloads propagate without caching so retries and circuit breaker
/// logic can operate normally (empty streaming successes are often flaky on
/// some agents, not a durable "no data" answer).
///
/// [executeSqlBatch] uses [AgentQueriesRequestKey.buildBatch] for the same TTL
/// and combined LRU budget as single-query cache entries.
class CachingAgentQueriesRepository implements AgentQueriesRepository {
  CachingAgentQueriesRepository({
    required this._delegate,
    this._cacheTtl = defaultCacheTtl,
    this._catalogCacheTtl = defaultCatalogCacheTtl,
    this._maxCacheSize = 500,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const Duration defaultCatalogCacheTtl = Duration(seconds: 30);
  static const Duration defaultCacheTtl = Duration(seconds: 5);

  final AgentQueriesRepository _delegate;
  final Duration _cacheTtl;
  final Duration? _catalogCacheTtl;
  final int _maxCacheSize;

  final DateTime Function() _clock;
  final _entries = <(Type, String), _CacheEntry<Object>>{};
  final _recency = LinkedList<_CacheEntry<Object>>();

  int _generation = 0;
  int _cacheHits = 0;
  int _cacheMisses = 0;
  int _batchCacheHits = 0;
  int _batchCacheMisses = 0;

  /// Visible for testing and observability.
  int get cacheHits => _cacheHits;

  /// Visible for testing and observability.
  int get cacheMisses => _cacheMisses;

  /// Visible for testing and observability.
  int get batchCacheHits => _batchCacheHits;

  /// Visible for testing and observability.
  int get batchCacheMisses => _batchCacheMisses;

  /// Visible for testing and observability.
  int get cacheSize => _entries.length;

  @override
  Future<AppResult<AgentSqlExecutionResult>> executeSql(
    AgentSqlExecuteRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }
    final generation = _generation;
    final key = request.skipTransportCache || _maxCacheSize <= 0
        ? null
        : AgentQueriesRequestKey.build(request);
    if (key != null) {
      final now = _clock();
      final entry = _lookup<AgentSqlExecutionResult>(
        key,
        now,
        _effectiveTtlForSql(request.trimmedSql),
      );
      if (entry != null) {
        _cacheHits++;
        cancelScope?.diagnostics?.cacheHit = true;
        cancelScope?.diagnostics?.mark('first_rows');
        cancelScope?.diagnostics?.complete();
        AppLogger.debug(
          'Cache hit for SQL query',
          context: <String, Object?>{
            'operation': 'executeAgentSql',
            'agentId': request.trimmedAgentId,
            'cacheHits': _cacheHits,
            'cacheMisses': _cacheMisses,
            'age': now.difference(entry.cachedAt).inMilliseconds,
          },
        );
        return entry.result;
      }
    }

    _cacheMisses++;
    final result = await _delegate.executeSql(
      request,
      cancelScope: cancelScope,
    );

    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }

    if (generation == _generation && result.isSuccess() && key != null) {
      final execution = result.getOrThrow();
      // Empty success payloads are often transport/agent flakiness on SQL
      // Anywhere streaming (not a durable "no data" answer). Caching them
      // poisons refreshes and sibling screens that share the same request key.
      if (execution.rows.isNotEmpty) {
        _store(key, result);
      }
    }

    return result;
  }

  @override
  Future<AppResult<AgentSqlBatchExecutionResult>> executeSqlBatch(
    AgentSqlExecuteBatchRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }
    final generation = _generation;
    final key = request.skipTransportCache || _maxCacheSize <= 0
        ? null
        : AgentQueriesRequestKey.buildBatch(request);
    if (key != null) {
      final now = _clock();
      final entry = _lookup<AgentSqlBatchExecutionResult>(key, now, _cacheTtl);
      if (entry != null) {
        _batchCacheHits++;
        cancelScope?.diagnostics?.cacheHit = true;
        cancelScope?.diagnostics?.mark('first_rows');
        cancelScope?.diagnostics?.complete();
        AppLogger.debug(
          'Cache hit for SQL batch',
          context: <String, Object?>{
            'operation': 'executeAgentSqlBatch',
            'agentId': request.trimmedAgentId,
            'batchCacheHits': _batchCacheHits,
            'batchCacheMisses': _batchCacheMisses,
            'age': now.difference(entry.cachedAt).inMilliseconds,
          },
        );
        return entry.result;
      }
    }

    _batchCacheMisses++;
    final result = await _delegate.executeSqlBatch(
      request,
      cancelScope: cancelScope,
    );

    if (cancelScope?.isCancelled ?? false) {
      return const Failure(OperationCancelledFailure());
    }

    final batch = result.getOrNull();
    if (generation == _generation &&
        key != null &&
        batch != null &&
        AgentSqlResultCompleteness.canCacheBatch(
          batch,
          commandCount: request.commands.length,
          maxRows: request.options?.maxRows,
        )) {
      _store(key, result);
    }

    return result;
  }

  // Both request types share one access order. Relinking on a hit does not
  // change cachedAt, so frequent reads cannot extend a result's lifetime.
  _CacheEntry<T>? _lookup<T extends Object>(
    String key,
    DateTime now,
    Duration ttl,
  ) {
    final id = (T, key);
    final entry = _entries[id];
    if (entry is! _CacheEntry<T>) return null;
    entry.unlink();
    if (now.difference(entry.cachedAt) > ttl) {
      _entries.remove(id);
      return null;
    }
    _recency.add(entry);
    return entry;
  }

  void _store<T extends Object>(String key, AppResult<T> result) {
    final id = (T, key);
    // Concurrent misses for the same request can finish out of order.
    _entries[id]?.unlink();
    final entry = _CacheEntry<T>(id, result, _clock());
    _entries[id] = entry;
    _recency.add(entry);
    if (_entries.length > _maxCacheSize) {
      final oldest = _recency.first..unlink();
      _entries.remove(oldest.id);
      AppLogger.debug(
        'Evicted oldest cache entry (LRU)',
        context: <String, Object?>{
          'operation': 'CachingAgentQueriesRepository',
          'cacheSize': cacheSize,
          'maxCacheSize': _maxCacheSize,
        },
      );
    }
  }

  Duration _effectiveTtlForSql(String sql) {
    final catalogTtl = _catalogCacheTtl;
    if (catalogTtl != null && _isCatalogReadOnlySql(sql)) {
      return catalogTtl;
    }
    return _cacheTtl;
  }

  static bool _isCatalogReadOnlySql(String sql) {
    final normalized = sql.toLowerCase();
    return normalized.contains(' from filial') ||
        normalized.contains('\nfrom filial');
  }

  /// Clears all cached entries. Useful for testing or explicit cache busting.
  void clear() {
    _generation += 1;
    _entries.clear();
    _recency.clear();
    _cacheHits = 0;
    _cacheMisses = 0;
    _batchCacheHits = 0;
    _batchCacheMisses = 0;
  }
}

final class _CacheEntry<T extends Object>
    extends LinkedListEntry<_CacheEntry<Object>> {
  _CacheEntry(this.id, this.result, this.cachedAt);

  final (Type, String) id;
  final AppResult<T> result;
  final DateTime cachedAt;
}
