import 'dart:async';

import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';

/// Single-use payloads shared by a cache probe and the repositories it selects.
/// A zone keeps concurrent loads separate across the use-case boundary.
final class AgentQueryFactsPrefetch {
  AgentQueryFactsPrefetch(this._store) : _guard = _store.writeGuard;

  final AgentQueryFactWriteGuard _guard;

  /// Preserve the original load boundary across SQL batches, cached use
  /// cases and delayed backfill, even when no payloads were prefetched.
  static AgentQueryFactWriteGuard guardFor(AgentQueryFactsStore store) {
    final scope = Zone.current[_zoneKey] as AgentQueryFactsPrefetch?;
    return scope != null && identical(scope._store, store)
        ? scope._guard
        : store.writeGuard;
  }

  static final _zoneKey = Object();
  final AgentQueryFactsStore _store;
  late final int? _revision = _store.readRevision;
  final _payloads = <(String, int), List<int>>{};

  Future<bool> probe(String key, int schemaVersion) async {
    final revision = _revision;
    final payload = await _store.readPayload(
      storageKey: key,
      expectedSchemaVersion: schemaVersion,
    );
    if (payload == null || payload.isEmpty || !_guard(key)) return false;
    if (revision != null && revision == _store.readRevision) {
      _payloads[(key, schemaVersion)] = payload;
    }
    return true;
  }

  static Future<T> run<T>(
    AgentQueryFactsPrefetch? prefetch,
    Future<T> Function() load,
  ) {
    if (prefetch == null) return load();
    return runZoned(load, zoneValues: {_zoneKey: prefetch});
  }

  static Future<Map<String, List<int>>> readPayloads({
    required AgentQueryFactsStore store,
    required List<String> storageKeys,
    required int schemaVersion,
  }) async {
    final scope = Zone.current[_zoneKey] as AgentQueryFactsPrefetch?;
    if (scope == null ||
        !identical(scope._store, store) ||
        scope._revision != store.readRevision) {
      return store.readPayloadsForKeys(
        storageKeys: storageKeys,
        expectedSchemaVersion: schemaVersion,
      );
    }

    final result = <String, List<int>>{};
    final missing = <String>[];
    for (final key in storageKeys) {
      final bytes = scope._payloads.remove((key, schemaVersion));
      if (bytes == null) {
        missing.add(key);
      } else {
        result[key] = bytes;
      }
    }
    if (missing.isNotEmpty) {
      final guard = store.writeGuard;
      final fetched = await store.readPayloadsForKeys(
        storageKeys: missing,
        expectedSchemaVersion: schemaVersion,
      );
      result
        ..addAll(fetched)
        ..removeWhere((key, _) => !guard(key));
    }
    return result;
  }
}
