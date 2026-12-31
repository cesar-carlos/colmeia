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
  static const _batchSize = 32;

  final AppCacheStore _cacheStore;
  final int _maxEntriesPerUser;
  // Fold successful reads into the next index write. A hit must not incur
  // storage I/O for retention or invalidate a payload prefetched by the caller.
  final _recentReads = <String, Set<String>>{};
  final _reconciledUsers = <String>{};
  // A failed replacement must not expose the previous value if cleanup
  // also fails. A confirmed delete or write makes the key readable again.
  final _unconfirmed = <String>{};
  final _failedPurges = <(String, AgentQueryFactKind?)>{};

  bool _blocked(String key) =>
      _unconfirmed.contains(key) ||
      (_failedPurges.isNotEmpty &&
          _failedPurges.any((scope) => _matchesScope(key, scope)));

  bool _matchesScope(String key, (String, AgentQueryFactKind?) scope) {
    final (prefix, kind) = scope;
    return key.startsWith(prefix) &&
        (kind == null ||
            AgentQueryFactsKeyPrefix.matchesFactKind(
              storageKey: key,
              factKind: kind,
            ));
  }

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
    _reconciledUsers.clear();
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
    if (_pendingMutations != 0) await _mutationTail;
    final raw = _blocked(storageKey)
        ? null
        : await _cacheStore.getString(storageKey);
    final payload = await _decodePayload(
      storageKey,
      raw,
      expectedSchemaVersion,
    );
    if (payload == null ||
        !guard.allows(storageKey, null) ||
        _blocked(storageKey)) {
      return null;
    }
    _recordRead(storageKey, guard);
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
    if (_pendingMutations != 0) await _mutationTail;
    final result = <String, List<int>>{};
    for (var start = 0; start < storageKeys.length; start += _batchSize) {
      final end = math.min(start + _batchSize, storageKeys.length);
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
    // Earlier batches can be revoked while a later one is still loading.
    result.removeWhere((key, _) => !guard.allows(key, null) || _blocked(key));
    return result;
  }

  Future<Map<String, String?>> _readBatch(List<String> keys) async {
    final readable = {
      for (final key in keys)
        if (!_blocked(key)) key,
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

      // A fresh load can recover a previously blocked scope, but must never
      // make stale siblings visible by simply forgetting a failed purge.
      for (final scope in _failedPurges.toList()) {
        if (!pending.any((write) => _matchesScope(write.storageKey, scope))) {
          continue;
        }
        try {
          await _purgeScope(scope);
        } on Object catch (error, stack) {
          firstFailure ??= (error, stack);
          pending.removeWhere(
            (write) => _matchesScope(write.storageKey, scope),
          );
        }
      }

      Future<void> discard(String key) async {
        final userId = _userIdFromStorageKey(key);
        if (userId != null) {
          writtenByUser[userId]?.remove(key);
          (removedByUser[userId] ??= <String>{}).add(key);
        }
        try {
          await _purgeKey(key);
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
      void confirmed(String key) {
        _unconfirmed.remove(key);
        AgentQueryFactsStoreMetrics.instance.writes++;
        final userId = _userIdFromStorageKey(key);
        if (userId != null) {
          (writtenByUser[userId] ??= <String>{})
            ..remove(key)
            ..add(key);
        }
      }

      final cache = _cacheStore;
      for (var start = 0; start < pending.length; start += _batchSize) {
        final end = math.min(start + _batchSize, pending.length);
        final batch = pending.getRange(start, end);
        if (cache is CheckedBatchCacheWriter && end - start > 1) {
          try {
            final values = <String, String>{};
            for (final write in batch) {
              // The last occurrence determines both the value and recency.
              values.remove(write.storageKey);
              values[write.storageKey] = _encodeFact(write);
            }
            await cache.putStringsOrThrow(values);
            values.keys.forEach(confirmed);
            continue;
          } on Object catch (error, stack) {
            // Isolate a bad record without losing the rest of the batch.
            AppLogger.warning(
              'Query fact batch failed; retrying individual writes',
              error: error,
              stackTrace: stack,
            );
          }
        }
        for (final write in batch) {
          final key = write.storageKey;
          try {
            await _putChecked(key, _encodeFact(write));
            confirmed(key);
          } on Object catch (error, stack) {
            firstFailure ??= (error, stack);
            await discard(key);
          }
        }
      }
      // Keep successful siblings in the index even when the batch failed.
      for (final userId in {...writtenByUser.keys, ...removedByUser.keys}) {
        try {
          await _recordWritesAndEvict(
            userId,
            writtenByUser[userId] ?? const {},
            removedByUser[userId] ?? const {},
          );
        } on Object catch (error, stack) {
          _reconciledUsers.remove(userId);
          firstFailure ??= (error, stack);
        }
      }
      if (firstFailure case (final error, final stack)) {
        Error.throwWithStackTrace(error, stack);
      }
    });
  }

  String _encodeFact(AgentQueryFactWrite write) {
    final envelope = AgentQueryFactsEnvelope(
      schemaVersion: write.schemaVersion,
      payloadBase64: AgentQueryFactsEnvelope.encodePayloadBase64(write.payload),
    );
    return jsonEncode(envelope.toJson());
  }

  Future<void> _putChecked(String key, String value) async {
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
    await _purgeKey(storageKey);
    final userId = _userIdFromStorageKey(storageKey);
    if (userId == null) {
      return;
    }
    await _removeFromLruIndex(
      userId: userId,
      matches: (key) => key == storageKey,
    );
  }

  Future<void> _purgeKey(String key) async {
    _unconfirmed.add(key);
    await _cacheStore.purgeKey(key);
    _unconfirmed.remove(key);
  }

  @override
  Future<void> removeMatching(String keyPrefix) =>
      _removeScope((keyPrefix, null));

  @override
  Future<void> removeMatchingFactKind({
    required String userId,
    required AgentQueryFactKind factKind,
  }) => _removeScope((AgentQueryFactsKeyPrefix.forUser(userId), factKind));

  Future<void> _removeScope((String, AgentQueryFactKind?) scope) {
    _invalidate((key) => _matchesScope(key, scope));
    return _mutate(() => _purgeScope(scope));
  }

  Future<void> _purgeScope((String, AgentQueryFactKind?) scope) async {
    final (prefix, kind) = scope;
    bool matches(String key) => _matchesScope(key, scope);
    // Even unindexed keys must stay unreadable if the purge fails.
    _failedPurges.add(scope);
    await _cacheStore.purgeMatching(
      prefix,
      predicate: kind == null ? null : matches,
    );
    _failedPurges.removeWhere(
      (failed) =>
          failed.$1.startsWith(prefix) && (kind == null || failed.$2 == kind),
    );
    _unconfirmed.removeWhere(matches);
    final userId = _userIdFromStorageKey(prefix);
    if (userId != null) {
      await _removeFromLruIndex(userId: userId, matches: matches);
    }
  }

  Future<void> _recordWritesAndEvict(
    String userId,
    Set<String> writes,
    Set<String> removals,
  ) async {
    final orderedKeys = await _readLruIndex(
      userId,
      reconcile: writes.isNotEmpty,
    );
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
      final cache = _cacheStore;
      if (cache is CheckedCachePurge) {
        await cache.removeStringOrThrow(key);
      } else {
        await cache.removeString(key);
      }
      AgentQueryFactsStoreMetrics.instance.evictions++;
    }
    await _putChecked(
      _lruIndexKey(userId),
      jsonEncode(orderedKeys.skip(excess).toList(growable: false)),
    );
    if (writes.isNotEmpty) _reconciledUsers.add(userId);
  }

  Future<String?> _readIndexValue(String key) async {
    final cache = _cacheStore;
    if (cache is! CheckedAppCacheStore) return cache.getString(key);
    try {
      return await cache.getStringOrThrow(key);
    } on Object catch (error, stack) {
      AppLogger.warning(
        'Query fact index read failed; retrying before updating retention',
        error: error,
        stackTrace: stack,
      );
      return cache.getStringOrThrow(key);
    }
  }

  Future<Set<String>> _readLruIndex(
    String userId, {
    bool reconcile = false,
  }) async {
    final prefix = AgentQueryFactsKeyPrefix.forUser(userId);
    final index = _lruIndexKey(userId);
    final raw = await _readIndexValue(index);
    final ordered = <String>{};
    var valid = false;
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          ordered.addAll(
            decoded.whereType<String>().where(
              (key) => key.startsWith(prefix) && key != index,
            ),
          );
          valid = ordered.length == decoded.length;
        }
      } on FormatException {
        // Rebuild from keys below without reading fact payloads.
      }
    }
    if (!valid) _reconciledUsers.remove(userId);
    if (!reconcile || _reconciledUsers.contains(userId)) return ordered;

    // Repair interrupted writes once per user on reopening, or after index
    // damage. Unknown ages go first, retaining the order of known facts.
    final actual = (await _cacheStore.listCacheKeys(prefix)).toSet()
      ..remove(index);
    ordered.retainAll(actual);
    return actual
      ..removeAll(ordered)
      ..addAll(ordered);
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
    final key = _lruIndexKey(userId);
    final value = jsonEncode(orderedKeys.toList(growable: false));
    final cache = _cacheStore;
    if (cache is CheckedAppCacheStore) {
      await cache.putStringOrThrow(key: key, value: value);
    } else {
      await cache.putString(key: key, value: value);
    }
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
