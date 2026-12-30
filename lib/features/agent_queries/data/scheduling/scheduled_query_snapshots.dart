import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_result_completeness.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_request_key.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_schedule.dart';
import 'package:result_dart/result_dart.dart';

class ScheduledQueryCapture {
  ScheduledQueryCapture({this.cancelScope});
  final AgentQueriesCancelScope? cancelScope;
  final queries = <String, Map<String, dynamic>>{};
  bool _invalid = false;
  final _capped = Set<AgentSqlExecuteRequest>.identity();
  bool get incomplete => _invalid || _capped.isNotEmpty;
  static final Object _key = Object();
  static ScheduledQueryCapture? get current =>
      Zone.current[_key] as ScheduledQueryCapture?;
  Future<T> run<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: {_key: this});

  void _record(AgentSqlExecuteRequest request, AgentSqlExecutionResult value) {
    final limit = request.executeOptions?.maxRows;
    if (value.rowCount != value.rows.length ||
        (limit != null && value.rowCount > limit)) {
      _invalid = true;
    } else if (value.rowCount == limit) {
      _capped.add(request);
    } else if (value.pagination == null) {
      queries[AgentQueriesRequestKey.build(request)] = {
        'kind': 'sql',
        'rows': value.rows,
        'rowCount': value.rowCount,
      };
    }
  }

  /// Child queries belong only to this retry. Publish them together under
  /// the original fingerprint, without clearing any other incomplete query.
  Future<AppResult<List<T>>> recoverRange<T>(
    AgentSqlExecuteRequest request,
    Future<AppResult<List<T>>> Function() retry,
  ) async {
    final parts = ScheduledQueryCapture(cancelScope: cancelScope);
    final result = await parts.run(retry);
    if (result.isError() ||
        parts.incomplete ||
        parts.queries.length != 2 ||
        !_capped.contains(request) ||
        (cancelScope?.isCancelled ?? false)) {
      return result;
    }
    final rows = <Map<String, dynamic>>[];
    final counts = <int>[];
    for (final part in parts.queries.values) {
      if (part['kind'] != 'sql') return result;
      rows.addAll(part['rows'] as List<Map<String, dynamic>>);
      counts.addAll(
        part['partCounts'] as List<int>? ?? [part['rowCount'] as int],
      );
    }
    final limit = request.executeOptions?.maxRows;
    if (limit == null ||
        rows.length != result.getOrThrow().length ||
        rows.length < limit) {
      return result;
    }
    queries[AgentQueriesRequestKey.build(request)] = {
      'kind': 'sql',
      'rows': rows,
      'rowCount': rows.length,
      'partCounts': counts,
    };
    _capped.remove(request);
    return result;
  }
}

/// Reject the whole entry on a malformed row. Filtering it out would make
/// the saved totals unreliable.
List<Map<String, dynamic>>? _copySnapshotMaps(Object? source) {
  if (source is! List) return null;
  final result = <Map<String, dynamic>>[];
  for (final value in source) {
    if (value is! Map<String, dynamic>) return null;
    result.add(Map<String, dynamic>.of(value));
  }
  return result;
}

/// Only complete, individually bounded SQL responses can form a larger range.
final class ScheduledRangeResult extends AgentSqlExecutionResult {
  ScheduledRangeResult._({required super.rows, required super.rowCount});

  static AgentSqlExecutionResult? _decode(
    Map<String, dynamic> saved,
    int? limit,
  ) {
    final rows = saved['rows'];
    final count = saved['rowCount'];
    if (rows is! List || count is! int || count != rows.length) return null;
    final counts = saved['partCounts'];
    if (counts != null) {
      if (limit == null ||
          count < limit ||
          counts is! List ||
          counts.length < 2) {
        return null;
      }
      var total = 0;
      for (final size in counts) {
        if (size is! int || size < 0 || size >= limit) return null;
        total += size;
      }
      if (total != count) return null;
    } else if (limit != null && count >= limit) {
      return null;
    }
    final decoded = _copySnapshotMaps(rows);
    if (decoded == null) return null;
    return counts == null
        ? AgentSqlExecutionResult(rows: decoded, rowCount: count)
        : ScheduledRangeResult._(rows: decoded, rowCount: count);
  }
}

typedef _QueryIndex = Map<(String, String), List<CacheRefreshRecord>>;

final class _PresenceCheck {
  _PresenceCheck(this.result);

  final Future<RefreshAgentAvailability> result;
  int readers = 0;
}

class ScheduledQuerySnapshots implements AgentQueriesRepository {
  ScheduledQuerySnapshots(
    this._delegate,
    this._store,
    this._presence,
    this._online, {
    this._onRevoked,
  });
  final AgentQueriesRepository _delegate;
  final CacheRefreshScheduleRepository _store;
  final CacheRefreshPresence _presence;
  final bool Function() _online;
  final Future<void> Function(String user, String agent)? _onRevoked;

  // Keep one user revision, including misses. Share the first scan across
  // simultaneous reads. Publication is still checked per hit.
  (String, String?)? _indexKey;
  Future<_QueryIndex>? _index;
  final _checks = <(String, String), _PresenceCheck>{};

  // Share only an outstanding probe. A timeout or cancellation of the last
  // reader must leave the next request free to start a fresh one.
  Future<RefreshAgentAvailability> _checkPresence(
    String user,
    String agent,
    AgentQueriesCancelScope? scope,
  ) async {
    final link = (user, agent);
    final check = _checks.putIfAbsent(
      link,
      () => _PresenceCheck(_probe(user, agent)),
    );
    check.readers++;
    void detach() {
      if (identical(_checks[link], check)) _checks.remove(link);
    }

    final unregister = scope?.registerLocalCancellation(() {
      if (--check.readers == 0) detach();
    });
    try {
      return await check.result;
    } finally {
      unregister?.call();
      detach();
    }
  }

  Future<RefreshAgentAvailability> _probe(String user, String agent) async {
    try {
      final availability = await _presence.reconcile(user, agent);
      if (availability != RefreshAgentAvailability.denied) return availability;
      throw const AuthorizationFailure(
        message: 'agent_access_revoked',
        context: {
          AgentSqlRpcFailureUiKey.field:
              AgentSqlRpcFailureUiKey.permissionDenied,
        },
      );
    } on AuthorizationFailure {
      try {
        await _onRevoked?.call(user, agent);
      } on Object catch (error, stack) {
        // Cleanup failures must never turn a denial into a cache miss.
        AppLogger.warning(
          'cache.refresh.revocation_cleanup_failed',
          context: {'errorType': error.runtimeType.toString()},
          stackTrace: stack,
        );
      }
      rethrow;
    }
  }

  Future<_QueryIndex> _queryIndex(
    String user,
    AgentQueriesCancelScope? scope,
  ) async {
    final key = (user, await _store.queryIndexRevision(user));
    if (scope?.isCancelled ?? false) return const {};
    if (_indexKey == key) return _index!;
    _indexKey = key;
    final loading = _index = _buildIndex(user);
    try {
      return await loading;
    } on Object {
      if (identical(_index, loading)) {
        _indexKey = null;
        _index = null;
      }
      rethrow;
    }
  }

  Future<_QueryIndex> _buildIndex(String user) async {
    final index = <(String, String), List<CacheRefreshRecord>>{};
    for (final record in await _store.list(user)) {
      final schedule = record.schedule;
      if (!schedule.enabled ||
          schedule.userId != user ||
          record.state.lastSuccess == null) {
        continue;
      }
      final data = record.snapshot?['data'];
      final queries = data is Map ? data['queries'] : null;
      final keys = queries is Map
          ? queries.keys.whereType<String>()
          : record.queryKeys;
      for (final key in keys) {
        (index[(schedule.agentId, key)] ??= []).add(record);
      }
    }
    // Sort only collisions, once per index revision. A job's registration
    // order and most recent attempt do not indicate when its data was saved.
    for (final candidates in index.values) {
      if (candidates.length < 2) continue;
      candidates.sort((a, b) {
        final newest = b.state.lastSuccess!.compareTo(a.state.lastSuccess!);
        return newest != 0 ? newest : a.schedule.id.compareTo(b.schedule.id);
      });
    }
    return index;
  }

  bool _isCurrent(CacheRefreshRecord record, String user, String agent) {
    final success = record.state.lastSuccess;
    return record.schedule.enabled &&
        record.schedule.userId == user &&
        record.schedule.agentId == agent &&
        record.schedule.reportVersion == 1 &&
        record.state.status != CacheRefreshStatus.accessUnavailable &&
        success != null &&
        DateTime.now().toUtc().difference(success) < record.schedule.interval;
  }

  /// Only a cache miss may fall through to SQL. A failed availability
  /// check must reach the caller without serving the snapshot or retrying.
  Future<AppResult<T>?> _readSnapshot<T extends Object>({
    required String? user,
    required AgentQueriesCancelScope? cancelScope,
    required String agent,
    required String key,
    required String kind,
    required T? Function(Map<String, dynamic>) decode,
  }) async {
    try {
      final value = await _read(user, agent, key, kind, decode, cancelScope);
      return value == null ? null : Success(value);
    } on Object catch (error, stackTrace) {
      return Failure(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to read scheduled query snapshot',
        ),
      );
    }
  }

  Future<T?> _read<T extends Object>(
    String? user,
    String agent,
    String key,
    String kind,
    T? Function(Map<String, dynamic>) decode,
    AgentQueriesCancelScope? cancelScope,
  ) async {
    if (user == null || !_online()) return null;
    final records = (await _queryIndex(user, cancelScope))[(agent, key)];
    if (records == null) return null;
    for (final record in records) {
      if (cancelScope?.isCancelled ?? false) return null;
      if (!_isCurrent(record, user, agent)) continue;
      final loaded = record.snapshot != null
          ? record
          : await _store.read(user, record.schedule.id);
      if (cancelScope?.isCancelled ?? false) return null;
      if (loaded?.revision != record.revision) continue;
      final snapshot = loaded?.snapshot;
      if (snapshot == null || snapshot['complete'] != true) continue;
      final period = record.schedule.resolvePeriod(DateTime.now());
      if (snapshot['periodStart'] != period.start.toIso8601String() ||
          snapshot['periodEnd'] != period.end.toIso8601String()) {
        continue;
      }
      final data = snapshot['data'];
      if (data is! Map || data['queries'] is! Map) continue;
      final entry = (data['queries'] as Map)[key];
      if (entry is! Map<String, dynamic> || entry['kind'] != kind) continue;
      final availability = await _checkPresence(user, agent, cancelScope);
      if (availability != RefreshAgentAvailability.online ||
          (cancelScope?.isCancelled ?? false)) {
        return null;
      }
      // Recheck after authorization: logout/edit may have removed this generation.
      final current = await _store.read(
        user,
        record.schedule.id,
        includeSnapshot: false,
      );
      if (current == null ||
          current.revision != record.revision ||
          current.snapshotId != record.snapshotId ||
          !_isCurrent(current, user, agent) ||
          !_online()) {
        return null;
      }
      final value = decode(entry);
      if (value != null) return value;
    }
    return null;
  }

  @override
  Future<AppResult<AgentSqlExecutionResult>> executeSql(
    AgentSqlExecuteRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final capture = ScheduledQueryCapture.current;
    late final key = AgentQueriesRequestKey.build(request);
    if (capture == null &&
        (request.allowScheduledSnapshot ?? !request.skipTransportCache) &&
        !(cancelScope?.skipScheduledSnapshots ?? false) &&
        !(cancelScope?.isCancelled ?? false)) {
      final snapshot = await _readSnapshot<AgentSqlExecutionResult>(
        user: request.trimmedRequestingUserId,
        cancelScope: cancelScope,
        agent: request.trimmedAgentId,
        key: key,
        kind: 'sql',
        decode: (saved) => ScheduledRangeResult._decode(
          saved,
          request.executeOptions?.maxRows,
        ),
      );
      if (cancelScope?.isCancelled ?? false) {
        return const Failure(OperationCancelledFailure());
      }
      if (snapshot != null) return snapshot;
    }
    final result = await _delegate.executeSql(
      capture == null
          ? request
          : request.copyWith(
              skipTransportCache: true,
              allowScheduledSnapshot: false,
            ),
      cancelScope: cancelScope ?? capture?.cancelScope,
    );
    final value = result.getOrNull();
    if (value != null) capture?._record(request, value);
    return result;
  }

  @override
  Future<AppResult<AgentSqlBatchExecutionResult>> executeSqlBatch(
    AgentSqlExecuteBatchRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    final capture = ScheduledQueryCapture.current;
    late final key = AgentQueriesRequestKey.buildBatch(request);
    if (capture == null &&
        (request.allowScheduledSnapshot ?? !request.skipTransportCache) &&
        !(cancelScope?.skipScheduledSnapshots ?? false) &&
        !(cancelScope?.isCancelled ?? false)) {
      final snapshot = await _readSnapshot<AgentSqlBatchExecutionResult>(
        user: request.trimmedRequestingUserId,
        cancelScope: cancelScope,
        agent: request.trimmedAgentId,
        key: key,
        kind: 'batch',
        decode: (saved) {
          final savedItems = saved['items'];
          if (savedItems is! List ||
              savedItems.length != request.commands.length) {
            return null;
          }
          final items = <AgentSqlBatchExecutionItem>[];
          for (final item in savedItems) {
            if (item is! Map) return null;
            final index = item['index'];
            final count = item['rowCount'];
            if (index is! int || count is! int) return null;
            final rows = _copySnapshotMaps(item['rows']);
            final columns = _copySnapshotMaps(item['columns']);
            if (rows == null || columns == null) return null;
            items.add(
              AgentSqlBatchExecutionItem(
                index: index,
                ok: true,
                rows: rows,
                rowCount: count,
                columnMetadata: columns,
              ),
            );
          }
          final batch = AgentSqlBatchExecutionResult(
            items: items,
            totalCommands: items.length,
            successfulCommands: items.length,
            failedCommands: 0,
          );
          if (AgentSqlResultCompleteness.canCacheBatch(
            batch,
            commandCount: request.commands.length,
            maxRows: request.options?.maxRows,
          )) {
            return batch;
          }
          return null;
        },
      );
      if (cancelScope?.isCancelled ?? false) {
        return const Failure(OperationCancelledFailure());
      }
      if (snapshot != null) return snapshot;
    }
    final result = await _delegate.executeSqlBatch(
      capture == null
          ? request
          : request.copyWith(
              skipTransportCache: true,
              allowScheduledSnapshot: false,
            ),
      cancelScope: cancelScope ?? capture?.cancelScope,
    );
    final value = result.getOrNull();
    if (capture != null && value != null) {
      if (!AgentSqlResultCompleteness.canCacheBatch(
        value,
        commandCount: request.commands.length,
        maxRows: request.options?.maxRows,
      )) {
        capture._invalid = true;
        return result;
      }
      capture.queries[key] = {
        'kind': 'batch',
        'items': value.items
            .map(
              (i) => {
                'index': i.index,
                'rows': i.rows,
                'rowCount': i.rowCount,
                'columns': i.columnMetadata,
              },
            )
            .toList(),
      };
    }
    return result;
  }
}
