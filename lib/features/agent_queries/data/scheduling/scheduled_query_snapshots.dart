import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_result_completeness.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_request_key.dart';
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
  final queries = <String, dynamic>{};
  bool incomplete = false;
  static final Object _key = Object();
  static ScheduledQueryCapture? get current =>
      Zone.current[_key] as ScheduledQueryCapture?;
  Future<T> run<T>(Future<T> Function() action) =>
      runZoned(action, zoneValues: {_key: this});
}

typedef _QueryIndex = Map<(String, String), List<CacheRefreshRecord>>;

class ScheduledQuerySnapshots implements AgentQueriesRepository {
  ScheduledQuerySnapshots(
    this._delegate,
    this._store,
    this._presence,
    this._online,
  );
  final AgentQueriesRepository _delegate;
  final CacheRefreshScheduleRepository _store;
  final CacheRefreshPresence _presence;
  final bool Function() _online;

  // Keep one user revision, including misses. Share the first scan across
  // simultaneous reads. Presence and publication are still checked per hit.
  (String, String?)? _indexKey;
  Future<_QueryIndex>? _index;

  Future<_QueryIndex> _queryIndex(String user) async {
    final key = (user, await _store.queryIndexRevision(user));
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
      if (!schedule.enabled || schedule.userId != user) continue;
      final data = record.snapshot?['data'];
      final queries = data is Map ? data['queries'] : null;
      final keys = queries is Map
          ? queries.keys.whereType<String>()
          : record.queryKeys;
      for (final key in keys) {
        (index[(schedule.agentId, key)] ??= []).add(record);
      }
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
    required String agent,
    required String key,
    required String kind,
    required T? Function(Map<String, dynamic>) decode,
  }) async {
    try {
      final entry = await _read(user, agent, key);
      if (entry == null || entry['kind'] != kind) return null;
      final value = decode(entry);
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

  Future<Map<String, dynamic>?> _read(
    String? user,
    String agent,
    String key,
  ) async {
    if (user == null || !_online()) return null;
    final records = (await _queryIndex(user))[(agent, key)];
    if (records == null) return null;
    for (final record in records) {
      if (!_isCurrent(record, user, agent)) continue;
      final loaded = record.snapshot != null
          ? record
          : await _store.read(user, record.schedule.id);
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
      if (entry is! Map) continue;
      if (await _presence.reconcile(user, agent) !=
          RefreshAgentAvailability.online) {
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
      return Map<String, dynamic>.from(entry);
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
        agent: request.trimmedAgentId,
        key: key,
        kind: 'sql',
        decode: (saved) => AgentSqlExecutionResult(
          rows: (saved['rows'] as List)
              .map((r) => Map<String, dynamic>.from(r as Map))
              .toList(),
          rowCount: saved['rowCount'] as int,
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
    if (capture != null &&
        value != null &&
        (value.rowCount != value.rows.length ||
            (request.executeOptions?.maxRows != null &&
                value.rows.length >= request.executeOptions!.maxRows!))) {
      capture.incomplete = true;
    }
    if (capture != null && value != null && value.pagination == null) {
      capture.queries[key] = {
        'kind': 'sql',
        'rows': value.rows,
        'rowCount': value.rowCount,
      };
    }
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
        agent: request.trimmedAgentId,
        key: key,
        kind: 'batch',
        decode: (saved) {
          final items = (saved['items'] as List).map((e) {
            final m = e as Map;
            final index = m['index'];
            return AgentSqlBatchExecutionItem(
              index: index is int ? index : -1,
              ok: true,
              rows: (m['rows'] as List)
                  .map((r) => Map<String, dynamic>.from(r as Map))
                  .toList(),
              rowCount: m['rowCount'] as int,
              columnMetadata: (m['columns'] as List)
                  .map((r) => Map<String, dynamic>.from(r as Map))
                  .toList(),
            );
          }).toList();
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
        capture.incomplete = true;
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
