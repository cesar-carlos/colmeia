import 'dart:collection';
import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_schedule.dart';
import 'package:uuid/uuid.dart';

typedef _DecodedSnapshot = ({
  String revision,
  String snapshotId,
  int bytes,
  Map<String, dynamic> data,
});

class LocalCacheRefreshScheduleRepository
    implements CacheRefreshScheduleRepository {
  LocalCacheRefreshScheduleRepository(
    this._cache,
    this._lock, {
    this.isAuthorized,
  });
  final AppCacheStore _cache;
  final CacheRefreshLock _lock;
  final bool Function(String user)? isAuthorized;
  final _reportedInvalid = <String>{};
  static final _snapshotIdPattern = RegExp(r'^[a-f0-9-]{36}$');

  // The user index lock serializes loads. Only the immutable payload is
  // reusable: metadata must still come from storage, including on Web.
  static const _maxDecodedJobs = 4;
  static const int _maxEncodedBytes = 8 * 1024 * 1024;
  final _decoded = <(String, String), _DecodedSnapshot>{};

  void _forgetUser(String user) =>
      _decoded.removeWhere((job, _) => job.$1 == user);

  void _authorize(String user) {
    if (!(isAuthorized?.call(user) ?? true)) {
      _forgetUser(user);
      throw const SessionFailure(message: 'schedule_session_changed');
    }
  }

  String _prefix(String user) => 'refresh/v1/${Uri.encodeComponent(user)}/';
  String _key(String user, String id) =>
      '${_prefix(user)}job/${Uri.encodeComponent(id)}';
  String _snapshots(String user, String id) =>
      '${_prefix(user)}snapshots/${Uri.encodeComponent(id)}/';
  String _revisionKey(String user) => '${_prefix(user)}query-index-revision';

  // A best-effort cache miss must not turn a failed read into an empty
  // schedule index or a missing generation during a read-modify-write.
  Future<String?> _readValue(String key) async {
    final cache = _cache;
    try {
      return cache is CheckedAppCacheStore
          ? await cache.getStringOrThrow(key)
          : await cache.getString(key);
    } on Object catch (error, stackTrace) {
      throw StorageFailure(
        message: 'schedule_read_failed',
        userMessage: 'Não foi possível ler os agendamentos no dispositivo.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<String?> queryIndexRevision(String user) =>
      _readValue(_revisionKey(user));

  // Rotate under the index lock before changing metadata. A reader seeing
  // the new revision waits for this mutation when rebuilding via list().
  Future<void> _invalidateIndex(String user) =>
      _write(_revisionKey(user), const Uuid().v4());

  Future<Set<String>> _ids(String user, {required bool forUpdate}) async {
    final key = '${_prefix(user)}index';
    final raw = await _readValue(key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const FormatException('Invalid schedule index');
      }
      final ids = <String>{
        for (final id in decoded)
          if (id is String && id.trim().isNotEmpty) id,
      };
      // Read valid jobs once, but never persist a partial reconstruction.
      if (ids.length != decoded.length) {
        if (forUpdate) {
          throw const FormatException('Invalid schedule identifier');
        }
        if (_reportedInvalid.add(key)) {
          AppLogger.warning('cache.refresh.invalid_index_entries');
        }
      } else {
        _reportedInvalid.remove(key);
      }
      return ids;
    } on FormatException catch (error, stackTrace) {
      throw StorageFailure(
        message: 'invalid_schedule_index',
        userMessage: 'O índice de agendamentos do dispositivo está inválido.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _write(String key, Object value) async {
    final encoded = jsonEncode(value);
    final cache = _cache;
    try {
      if (cache is CheckedAppCacheStore) {
        await cache.putStringOrThrow(key: key, value: encoded);
      } else {
        await cache.putString(key: key, value: encoded);
      }
      if (await _readValue(key) != encoded) {
        throw StateError('Schedule write was not confirmed');
      }
    } on Object catch (error, stackTrace) {
      throw StorageFailure(
        message: 'schedule_storage_failed',
        userMessage: 'Não foi possível salvar a atualização no dispositivo.',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  CacheRefreshRecord _invalid(String user, String id) {
    _decoded.remove((user, id));
    if (_reportedInvalid.add(_key(user, id))) {
      AppLogger.warning('cache.refresh.record_quarantined');
    }
    return CacheRefreshRecord(
      schedule: CacheRefreshSchedule(
        id: id,
        userId: user,
        agentId: 'unknown',
        reportId: 'invalid',
        enabled: false,
      ),
      revision: 'quarantined',
      state: const CacheRefreshState(
        status: CacheRefreshStatus.paused,
        reason: 'invalid_storage',
      ),
    );
  }

  Future<CacheRefreshRecord?> _read(
    String user,
    String id, {
    bool includeSnapshot = false,
  }) async {
    final raw = await _readValue(_key(user, id));
    if (raw == null) {
      _decoded.remove((user, id));
      return null;
    }
    late CacheRefreshRecord record;
    late Map<String, dynamic> json;
    try {
      json = jsonDecode(raw) as Map<String, dynamic>;
      record = CacheRefreshRecord.fromJson(json);
      if (record.schedule.userId != user || record.schedule.id != id) {
        return _invalid(user, id);
      }
      final snapshotId = record.snapshotId;
      if (snapshotId != null && !_snapshotIdPattern.hasMatch(snapshotId)) {
        return _invalid(user, id);
      }
    } on FormatException {
      return _invalid(user, id);
      // JSON casts and enum decoding can reject malformed persisted values.
      // ignore: avoid_catching_errors
    } on TypeError {
      return _invalid(user, id);
      // Enum names in persisted records are untrusted and may be unsupported.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      return _invalid(user, id);
    }
    if (json['version'] == 1) {
      _authorize(user);
      // The index lock protects migration against concurrent edits/publication.
      record = await _publish(record, snapshot: record.snapshot);
    }
    final job = (user, id);
    final cached = _decoded[job];
    if (cached != null &&
        (cached.revision != record.revision ||
            cached.snapshotId != record.snapshotId ||
            cached.bytes != record.snapshotBytes)) {
      _decoded.remove(job);
    }
    final snapshotId = record.snapshotId;
    if (!includeSnapshot || snapshotId == null) return record;
    return _withSnapshot(record, snapshotId);
  }

  Future<CacheRefreshRecord> _withSnapshot(
    CacheRefreshRecord record,
    String snapshotId,
  ) async {
    final user = record.schedule.userId;
    final id = record.schedule.id;
    _authorize(user);
    final job = (user, id);
    final cached = _decoded.remove(job);
    final Map<String, dynamic> snapshot;
    if (cached != null) {
      _decoded[job] = cached;
      snapshot = cached.data;
    } else {
      final raw = await _readValue('${_snapshots(user, id)}$snapshotId');
      if (raw == null) {
        AppLogger.warning('cache.refresh.snapshot_missing');
        return record;
      }
      try {
        snapshot =
            jsonDecode(raw, reviver: _freezeJson) as Map<String, dynamic>;
      } on FormatException {
        return _invalid(user, id);
        // JSON root casts reject corrupted snapshots at this storage boundary.
        // ignore: avoid_catching_errors
      } on TypeError {
        return _invalid(user, id);
      }
      // UTF-8 takes at least one byte per code unit. Do not retain a
      // snapshot if its persisted size is missing or implausibly small.
      if (record.snapshotBytes >= raw.length) {
        _remember(job, (
          revision: record.revision,
          snapshotId: snapshotId,
          bytes: record.snapshotBytes,
          data: snapshot,
        ));
      }
    }
    return CacheRefreshRecord(
      schedule: record.schedule,
      revision: record.revision,
      state: record.state,
      snapshotId: record.snapshotId,
      snapshotBytes: record.snapshotBytes,
      currentDayPartial: record.currentDayPartial,
      queryKeys: record.queryKeys,
      snapshot: snapshot,
    );
  }

  // jsonDecode visits children first. Wrap them without copying every row.
  static Object? _freezeJson(Object? _, Object? value) => switch (value) {
    Map<String, dynamic>() => UnmodifiableMapView<String, dynamic>(value),
    List<dynamic>() => UnmodifiableListView<dynamic>(value),
    _ => value,
  };

  void _remember((String, String) job, _DecodedSnapshot snapshot) {
    if (snapshot.bytes > _maxEncodedBytes) return;
    var total = snapshot.bytes;
    for (final entry in _decoded.values) {
      total += entry.bytes;
    }
    while (_decoded.length >= _maxDecodedJobs || total > _maxEncodedBytes) {
      total -= _decoded.remove(_decoded.keys.first)!.bytes;
    }
    _decoded[job] = snapshot;
  }

  @override
  Future<CacheRefreshRecord?> read(
    String user,
    String id, {
    bool includeSnapshot = true,
  }) => _lock.run('index-$user', () async {
    final record = await _read(user, id, includeSnapshot: includeSnapshot);
    if (record != null) _authorize(user);
    return record;
  });

  Future<List<CacheRefreshRecord>> _list(String user, Set<String> ids) async {
    final records = <CacheRefreshRecord>[];
    _decoded.removeWhere((job, _) => job.$1 == user && !ids.contains(job.$2));
    for (final id in ids) {
      final record = await _read(user, id);
      if (record != null) records.add(record);
    }
    return records;
  }

  @override
  Future<List<CacheRefreshRecord>> list(String user) =>
      _lock.run('index-$user', () async {
        final ids = await _ids(user, forUpdate: false);
        return _list(user, ids);
      });

  Future<CacheRefreshRecord> _publish(
    CacheRefreshRecord record, {
    Map<String, dynamic>? snapshot,
  }) async {
    final s = record.schedule;
    var snapshotId = record.snapshotId;
    var bytes = record.snapshotBytes;
    var partial = record.currentDayPartial;
    var queryKeys = record.queryKeys;
    if (snapshot != null) {
      snapshotId = const Uuid().v4();
      bytes = utf8.encode(jsonEncode(snapshot)).length;
      partial = snapshot['currentDayPartial'] == true;
      final data = snapshot['data'];
      queryKeys = data is Map && data['queries'] is Map
          ? (data['queries'] as Map).keys.cast<String>().toList()
          : [];
      await _write('${_snapshots(s.userId, s.id)}$snapshotId', snapshot);
    }
    _authorize(s.userId);
    final published = CacheRefreshRecord(
      schedule: s,
      revision: record.revision,
      state: record.state,
      snapshotId: snapshotId,
      snapshotBytes: bytes,
      currentDayPartial: partial,
      queryKeys: queryKeys,
    );
    await _invalidateIndex(s.userId);
    _authorize(s.userId);
    // This single metadata write is the publication point. Failed writes leave the old pointer valid.
    await _write(
      _key(s.userId, s.id),
      published.toJson(includeSnapshot: false),
    );
    _decoded.remove((s.userId, s.id));
    try {
      await _cache.removeKeysWhere(
        prefix: _snapshots(s.userId, s.id),
        predicate: (key) => key != '${_snapshots(s.userId, s.id)}$snapshotId',
      );
    } on Object {
      // A committed generation remains valid even if orphan cleanup must be retried later.
      AppLogger.warning('cache.refresh.snapshot_cleanup_failed');
    }
    return published;
  }

  @override
  Future<void> save(CacheRefreshSchedule schedule) =>
      _lock.run('index-${schedule.userId}', () async {
        if (schedule.id.trim().isEmpty) {
          throw const ValidationFailure(message: 'invalid_schedule');
        }
        final ids = await _ids(schedule.userId, forUpdate: true);
        final records = await _list(schedule.userId, ids);
        if (records.any(
          (r) =>
              !r.isQuarantined &&
              r.schedule.id != schedule.id &&
              r.schedule.identity == schedule.identity,
        )) {
          throw const ValidationFailure(
            message: 'duplicate_schedule',
            userMessage: 'Esta consulta já possui agendamento.',
          );
        }
        final existing = records
            .where((r) => r.schedule.id == schedule.id)
            .firstOrNull;
        if (existing?.isQuarantined ?? false) {
          throw const StorageFailure(
            message: 'quarantined_schedule',
            userMessage:
                'Remova o registro incompatível e crie um novo agendamento.',
          );
        }
        final previous = existing?.schedule.identity == schedule.identity
            ? existing
            : null;
        _authorize(schedule.userId);
        if (ids.add(schedule.id)) {
          await _write('${_prefix(schedule.userId)}index', ids.toList());
        }
        await _publish(
          CacheRefreshRecord(
            schedule: schedule,
            revision: const Uuid().v4(),
            snapshotId: previous?.snapshotId,
            snapshotBytes: previous?.snapshotBytes ?? 0,
            currentDayPartial: previous?.currentDayPartial ?? false,
            queryKeys: previous?.queryKeys ?? const [],
            state: CacheRefreshState(
              lastSuccess: previous?.state.lastSuccess,
              durationMs: previous?.state.durationMs,
              status: schedule.enabled
                  ? CacheRefreshStatus.waiting
                  : CacheRefreshStatus.paused,
            ),
          ),
        );
      });

  @override
  Future<bool> commit(
    CacheRefreshRecord previous,
    CacheRefreshState state, {
    Map<String, dynamic>? snapshot,
    bool discardSnapshot = false,
  }) => _lock.run('index-${previous.schedule.userId}', () async {
    final current = await _read(previous.schedule.userId, previous.schedule.id);
    _authorize(previous.schedule.userId);
    if (current == null ||
        current.isQuarantined ||
        current.revision != previous.revision) {
      return false;
    }
    await _publish(
      CacheRefreshRecord(
        schedule: current.schedule,
        revision: const Uuid().v4(),
        state: state,
        snapshotId: discardSnapshot ? null : current.snapshotId,
        snapshotBytes: discardSnapshot ? 0 : current.snapshotBytes,
        currentDayPartial: !discardSnapshot && current.currentDayPartial,
        queryKeys: discardSnapshot ? const [] : current.queryKeys,
      ),
      snapshot: discardSnapshot ? null : snapshot,
    );
    return true;
  });

  @override
  Future<void> remove(String user, String id) =>
      _lock.run('index-$user', () async {
        final ids = await _ids(user, forUpdate: true);
        _decoded.remove((user, id));
        await _invalidateIndex(user);
        await _cache.removeString(_key(user, id));
        if (await _readValue(_key(user, id)) != null) {
          throw const StorageFailure(message: 'schedule_delete_failed');
        }
        await _cache.removeKeysWithPrefix(_snapshots(user, id));
        ids.remove(id);
        await _write('${_prefix(user)}index', ids.toList());
        _reportedInvalid.remove(_key(user, id));
      });
  @override
  Future<void> clearUser(String user) => _lock.run('index-$user', () async {
    _forgetUser(user);
    await _cache.removeKeysWithPrefix(_prefix(user));
    if (await _readValue('${_prefix(user)}index') != null) {
      throw const StorageFailure(message: 'schedule_delete_failed');
    }
    _reportedInvalid.removeWhere((key) => key.startsWith(_prefix(user)));
  });
}
