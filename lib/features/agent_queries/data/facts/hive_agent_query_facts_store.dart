import 'dart:convert';
import 'dart:math' as math;

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/cache/app_kv_cache_key_prefixes.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_envelope.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_store_limits.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_key_prefix.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store_metrics.dart';

/// Persists fact payloads via [AppCacheStore] string values.
final class HiveAgentQueryFactsStore implements AgentQueryFactsStore {
  HiveAgentQueryFactsStore(
    this._cacheStore, {
    int? maxEntriesPerUser,
  }) : _maxEntriesPerUser =
           maxEntriesPerUser ?? AgentQueryFactsStoreLimits.maxEntriesPerUser;

  static const String _lruIndexSuffix = '__lru_v1';
  static const _readBatchSize = 32;

  final AppCacheStore _cacheStore;
  final int _maxEntriesPerUser;
  // Fold successful reads into the next index write. A hit must not incur
  // storage I/O for retention or invalidate a payload prefetched by the caller.
  final _recentReads = <String, Set<String>>{};
  // A failed replacement must not expose the previous value if cleanup
  // also fails. A confirmed delete or write makes the key readable again.
  final _unconfirmed = <String>{};
  Future<void> _mutationTail = Future<void>.value();

  _Invalidation _current = _Invalidation();
  int _loadOrder = 0;

  @override
  AgentQueryFactWriteGuard get writeGuard =>
      AgentQueryFactWriteGuard(++_loadOrder, _current.allows);

  void _invalidate(bool Function(String) matches, {int? throughOrder}) {
    final next = _Invalidation();
    _current
      ..matches = matches
      ..throughOrder = throughOrder
      ..next = next;
    _current = next;
  }

  @override
  Future<void> invalidatePendingWrites() {
    // Every earlier guard stops here, including loads from the old session.
    _current.matches = (_) => true;
    _current = _Invalidation();
    _recentReads.clear();
    _revision++;
    return _mutationTail;
  }

  int _revision = 0;
  int _pendingMutations = 0;

  @override
  int? get readRevision => _pendingMutations == 0 ? _revision : null;

  Future<void> _mutate(Future<void> Function() operation) {
    _pendingMutations++;
    final result = _mutationTail.then((_) => operation()).whenComplete(() {
      _pendingMutations--;
      _revision++;
    });
    // A failed operation reaches its caller without blocking later mutations.
    _mutationTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<void> _removeIfUnchanged(String key, String raw) => _mutate(() async {
    if (await _cacheStore.getString(key) == raw) {
      await _removeKey(key);
    }
  });

  @override
  Future<List<int>?> readPayload({
    required String storageKey,
    int? expectedSchemaVersion,
  }) async {
    final guard = _current;
    final raw = _unconfirmed.contains(storageKey)
        ? null
        : await _cacheStore.getString(storageKey);
    final payload = await _decodePayload(
      storageKey,
      raw,
      expectedSchemaVersion,
    );
    if (payload != null) _recordRead(storageKey, guard);
    return payload;
  }

  void _recordRead(String key, _Invalidation guard) {
    final userId = _userIdFromStorageKey(key);
    if (userId == null || _maxEntriesPerUser <= 0 || !guard.allows(key, null)) {
      return;
    }
    final reads = (_recentReads[userId] ??= <String>{})
      ..remove(key)
      ..add(key);
    if (reads.length > _maxEntriesPerUser) reads.remove(reads.first);
  }

  Future<List<int>?> _decodePayload(
    String storageKey,
    String? raw,
    int? expectedSchemaVersion,
  ) async {
    if (raw == null || raw.isEmpty) {
      AgentQueryFactsStoreMetrics.instance.misses++;
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        AgentQueryFactsStoreMetrics.instance.misses++;
        await _removeIfUnchanged(storageKey, raw);
        return null;
      }
      final envelope = AgentQueryFactsEnvelope.fromJson(decoded);
      if (expectedSchemaVersion != null &&
          envelope.schemaVersion != expectedSchemaVersion) {
        AgentQueryFactsStoreMetrics.instance.staleSchemaEvictions++;
        AgentQueryFactsStoreMetrics.instance.misses++;
        await _removeIfUnchanged(storageKey, raw);
        return null;
      }
      if (envelope.payloadBase64.isEmpty) {
        AgentQueryFactsStoreMetrics.instance.misses++;
        await _removeIfUnchanged(storageKey, raw);
        return null;
      }
      final payload = AgentQueryFactsEnvelope.decodePayloadBase64(
        envelope.payloadBase64,
      );
      AgentQueryFactsStoreMetrics.instance.hits++;
      return payload;
    } on Object catch (error, stackTrace) {
      AgentQueryFactsStoreMetrics.instance.misses++;
      await _removeIfUnchanged(storageKey, raw);
      AppLogger.warning(
        'Agent query facts decode failed; treating as miss',
        context: <String, Object?>{
          'operation': 'readPayload',
          'storageKeyHash': storageKey.hashCode,
        },
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<Map<String, List<int>>> readPayloadsForKeys({
    required List<String> storageKeys,
    int? expectedSchemaVersion,
  }) async {
    if (storageKeys.isEmpty) {
      return const <String, List<int>>{};
    }
    final guard = _current;
    final result = <String, List<int>>{};
    for (var start = 0; start < storageKeys.length; start += _readBatchSize) {
      final end = math.min(start + _readBatchSize, storageKeys.length);
      final keys = storageKeys.sublist(start, end);
      final raw = await _readBatch(keys);
      // Request order, including repeated keys, determines LRU and metrics.
      for (final key in keys) {
        final payload = await _decodePayload(
          key,
          raw[key],
          expectedSchemaVersion,
        );
        if (payload != null) {
          _recordRead(key, guard);
          result[key] = payload;
        }
      }
    }
    return result;
  }

  Future<Map<String, String?>> _readBatch(List<String> keys) async {
    final readable = {
      for (final key in keys)
        if (!_unconfirmed.contains(key)) key,
    }.toList(growable: false);
    if (readable.isEmpty) return const {};
    final cache = _cacheStore;
    if (cache is BatchAppCacheStore) return cache.getStrings(readable);
    final values = await Future.wait(readable.map(cache.getString));
    return Map.fromIterables(readable, values);
  }

  @override
  Future<void> writePayload({
    required String storageKey,
    required List<int> payload,
    required int schemaVersion,
  }) => writePayloads([
    (storageKey: storageKey, payload: payload, schemaVersion: schemaVersion),
  ]);

  @override
  Future<void> writePayloads(
    List<AgentQueryFactWrite> writes, {
    Set<String> removeKeys = const {},
    AgentQueryFactWriteGuard? guard,
    bool refresh = false,
  }) {
    final removals = <String>{
      for (final key in removeKeys)
        if (guard == null || guard(key, refresh: refresh)) key,
    };
    final pending = <AgentQueryFactWrite>[
      for (final write in writes)
        if (guard == null || guard(write.storageKey, refresh: refresh)) write,
    ];
    if (pending.isEmpty && removals.isEmpty) return Future<void>.value();
    if (refresh || removals.isNotEmpty) {
      final replaced = {
        ...removals,
        if (refresh)
          for (final write in pending) write.storageKey,
      };
      _invalidate(replaced.contains, throughOrder: guard?.order);
    }
    return _mutate(() async {
      final writtenByUser = <String, Set<String>>{};
      final removedByUser = <String, Set<String>>{};
      (Object, StackTrace)? firstFailure;

      Future<void> discard(String key) async {
        final userId = _userIdFromStorageKey(key);
        if (userId != null) {
          writtenByUser[userId]?.remove(key);
          (removedByUser[userId] ??= <String>{}).add(key);
        }
        _unconfirmed.add(key);
        try {
          await _cacheStore.removeString(key);
          final cache = _cacheStore;
          final remaining = cache is CheckedAppCacheStore
              ? await cache.getStringOrThrow(key)
              : await cache.getString(key);
          if (remaining != null) {
            throw StateError('Fact removal was not confirmed');
          }
          _unconfirmed.remove(key);
        } on Object catch (error, stack) {
          firstFailure ??= (error, stack);
          AppLogger.warning(
            'Unable to clear obsolete query fact',
            context: {'storageKeyHash': key.hashCode},
            error: error,
            stackTrace: stack,
          );
        }
      }

      for (final key in removals) {
        await discard(key);
      }
      for (final write in pending) {
        final key = write.storageKey;
        try {
          await _writeFact(write);
        } on Object catch (error, stack) {
          firstFailure ??= (error, stack);
          await discard(key);
          continue;
        }
        _unconfirmed.remove(key);
        AgentQueryFactsStoreMetrics.instance.writes++;
        final userId = _userIdFromStorageKey(key);
        if (userId != null) {
          (writtenByUser[userId] ??= <String>{})
            ..remove(key)
            ..add(key);
        }
      }
      // Keep successful siblings in the index even when the batch failed.
      for (final userId in {...writtenByUser.keys, ...removedByUser.keys}) {
        await _recordWritesAndEvict(
          userId,
          writtenByUser[userId] ?? const {},
          removedByUser[userId] ?? const {},
        );
      }
      if (firstFailure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    });
  }

  Future<void> _writeFact(AgentQueryFactWrite write) async {
    final key = write.storageKey;
    final envelope = AgentQueryFactsEnvelope(
      schemaVersion: write.schemaVersion,
      payloadBase64: AgentQueryFactsEnvelope.encodePayloadBase64(write.payload),
    );
    final value = jsonEncode(envelope.toJson());
    final cache = _cacheStore;
    if (cache is CheckedAppCacheStore) {
      await cache.putStringOrThrow(key: key, value: value);
    } else {
      await cache.putString(key: key, value: value);
      if (await cache.getString(key) != value) {
        throw StateError('Fact write was not confirmed');
      }
    }
  }

  @override
  Future<void> removeKey(String storageKey) {
    _invalidate((key) => key == storageKey);
    return _mutate(() => _removeKey(storageKey));
  }

  Future<void> _removeKey(String storageKey) async {
    await _cacheStore.removeString(storageKey);
    final userId = _userIdFromStorageKey(storageKey);
    if (userId == null) {
      return;
    }
    await _removeFromLruIndex(
      userId: userId,
      matches: (key) => key == storageKey,
    );
  }

  @override
  Future<void> removeMatching(String keyPrefix) {
    _invalidate((key) => key.startsWith(keyPrefix));
    return _mutate(() async {
      await _cacheStore.removeKeysWithPrefix(keyPrefix);
      final userId = _userIdFromStorageKey(keyPrefix);
      if (userId != null) {
        await _removeFromLruIndex(
          userId: userId,
          matches: (key) => key.startsWith(keyPrefix),
        );
      }
    });
  }

  @override
  Future<void> removeMatchingFactKind({
    required String userId,
    required AgentQueryFactKind factKind,
  }) {
    final prefix = AgentQueryFactsKeyPrefix.forUser(userId);
    bool matches(String key) => AgentQueryFactsKeyPrefix.matchesFactKind(
      storageKey: key,
      factKind: factKind,
    );
    _invalidate((key) => key.startsWith(prefix) && matches(key));
    return _mutate(() async {
      await _cacheStore.removeKeysWhere(
        prefix: prefix,
        predicate: matches,
      );
      await _removeFromLruIndex(userId: userId, matches: matches);
    });
  }

  Future<void> _recordWritesAndEvict(
    String userId,
    Set<String> writes,
    Set<String> removals,
  ) async {
    final orderedKeys = <String>{...await _readLruIndex(userId)};
    final previousLength = orderedKeys.length;
    orderedKeys.removeAll(removals);
    if (writes.isEmpty && previousLength == orderedKeys.length) return;
    // Promote only keys still present in the persisted index. Another tab
    // or this very batch may have removed them since the read.
    for (final key in _recentReads.remove(userId) ?? const <String>{}) {
      if (orderedKeys.remove(key)) orderedKeys.add(key);
    }
    for (final key in writes) {
      orderedKeys
        ..remove(key)
        ..add(key);
    }

    final excess = math.max(0, orderedKeys.length - _maxEntriesPerUser);
    for (final key in orderedKeys.take(excess)) {
      await _cacheStore.removeString(key);
      AgentQueryFactsStoreMetrics.instance.evictions++;
    }
    await _cacheStore.putString(
      key: _lruIndexKey(userId),
      value: jsonEncode(orderedKeys.skip(excess).toList(growable: false)),
    );
  }

  Future<List<String>> _readLruIndex(String userId) async {
    final raw = await _cacheStore.getString(_lruIndexKey(userId));
    if (raw == null || raw.isEmpty) {
      return <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List<dynamic>) {
        return <String>[];
      }
      return decoded.whereType<String>().toList(growable: true);
    } on Object {
      return <String>[];
    }
  }

  Future<void> _removeFromLruIndex({
    required String userId,
    required bool Function(String) matches,
  }) async {
    final reads = _recentReads[userId];
    reads?.removeWhere(matches);
    if (reads != null && reads.isEmpty) _recentReads.remove(userId);
    final orderedKeys = await _readLruIndex(userId);
    final previousLength = orderedKeys.length;
    orderedKeys.removeWhere(matches);
    if (previousLength == orderedKeys.length) return;
    await _cacheStore.putString(
      key: _lruIndexKey(userId),
      value: jsonEncode(orderedKeys),
    );
  }

  String _lruIndexKey(String userId) {
    return '${AgentQueryFactsKeyPrefix.forUser(userId)}$_lruIndexSuffix';
  }

  String? _userIdFromStorageKey(String storageKey) {
    const prefix = AppKvCacheKeyPrefixes.agentQueryFacts;
    if (!storageKey.startsWith(prefix)) {
      return null;
    }
    final rest = storageKey.substring(prefix.length);
    final colonIndex = rest.indexOf(':');
    if (colonIndex <= 0) {
      return null;
    }
    return rest.substring(0, colonIndex);
  }
}

/// The store holds only the latest node. Outstanding loads retain the
/// intervening invalidations, with no permanent history per storage key.
final class _Invalidation {
  bool Function(String)? matches;
  int? throughOrder;
  _Invalidation? next;

  bool allows(String key, int? refreshOrder) {
    for (_Invalidation? node = this; node != null; node = node.next) {
      // Direct invalidations have no cutoff and block all outstanding loads.
      final cutoff = node.throughOrder;
      if (refreshOrder != null && cutoff != null && refreshOrder > cutoff) {
        continue;
      }
      if (node.matches?.call(key) ?? false) return false;
    }
    return true;
  }
}
