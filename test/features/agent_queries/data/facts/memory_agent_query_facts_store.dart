import 'dart:collection';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/features/agent_queries/data/facts/hive_agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';

/// In-memory [AppCacheStore] for facts-store unit tests.
final class MemoryAppCacheStore implements CheckedAppCacheStore {
  String? failedWriteKey;
  String? failNextRead;
  final reads = <String>[];
  final writes = <String>[];
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<void> clearAll() async => _entries.clear();

  @override
  Future<String?> getString(String key) async {
    if (key == failNextRead) {
      failNextRead = null;
      return null;
    }
    reads.add(key);
    return _entries[key];
  }

  @override
  Future<String?> getStringOrThrow(String key) async {
    if (key == failNextRead) {
      failNextRead = null;
      throw StateError('storage unavailable');
    }
    return getString(key);
  }

  @override
  Future<void> putStringOrThrow({
    required String key,
    required String value,
  }) async {
    if (key == failedWriteKey) throw StateError('storage unavailable');
    await putString(key: key, value: value);
  }

  @override
  Future<void> putString({required String key, required String value}) async {
    if (key == failedWriteKey) return;
    writes.add(key);
    _entries[key] = value;
  }

  @override
  Future<void> removeString(String key) async {
    _entries.remove(key);
  }

  @override
  Future<void> removeKeysWithPrefix(String prefix) async {
    _entries.removeWhere((key, _) => key.startsWith(prefix));
  }

  @override
  Future<void> removeKeysWhere({
    required String prefix,
    required bool Function(String key) predicate,
  }) async {
    _entries.removeWhere(
      (key, _) => key.startsWith(prefix) && predicate(key),
    );
  }
}

AgentQueryFactsStore memoryAgentQueryFactsStore() =>
    HiveAgentQueryFactsStore(MemoryAppCacheStore());

/// Counts accesses to the original range result, excluding grouped copies.
class CountingRows<T> extends ListBase<T> {
  CountingRows(this._rows);
  final List<T> _rows;
  int reads = 0;

  @override
  int get length => _rows.length;

  @override
  set length(int value) => throw UnsupportedError('read-only');

  @override
  T operator [](int index) {
    reads++;
    return _rows[index];
  }

  @override
  void operator []=(int index, T value) => throw UnsupportedError('read-only');
}
