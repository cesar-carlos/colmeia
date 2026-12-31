import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:hive_ce/hive_ce.dart';

class HiveAppCacheStore
    implements CheckedAppCacheStore, CheckedCachePurge, CacheKeyReader {
  HiveAppCacheStore(this._box);

  final Box<String> _box;

  Future<void> close() => _box.close();

  @override
  Future<String?> getStringOrThrow(String key) async => _box.get(key);

  @override
  Future<void> putStringOrThrow({required String key, required String value}) =>
      _box.put(key, value);

  @override
  Future<void> removeStringOrThrow(String key) async {
    await _box.delete(key);
    if (_box.containsKey(key)) {
      throw StateError('Hive deletion was not confirmed');
    }
  }

  @override
  Future<List<String>> keysWithPrefix(String prefix) async => _box.keys
      .whereType<String>()
      .where((key) => key.startsWith(prefix))
      .toList(growable: false);

  @override
  Future<void> removeKeysWhereOrThrow({
    required String prefix,
    required bool Function(String key) predicate,
  }) async {
    if (prefix.isEmpty) throw ArgumentError.value(prefix, 'prefix');
    final keys = _box.keys
        .whereType<String>()
        .where((key) => key.startsWith(prefix) && predicate(key))
        .toList(growable: false);
    await _box.deleteAll(keys);
    if (keys.any(_box.containsKey)) {
      throw StateError('Hive purge was not confirmed');
    }
  }

  @override
  Future<void> clearAllOrThrow() async {
    await _box.clear();
    if (_box.isNotEmpty) throw StateError('Hive clear was not confirmed');
  }

  @override
  Future<String?> getString(String key) async {
    try {
      return _box.get(key);
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Hive cache read failed',
        context: <String, Object?>{'operation': 'getString', 'key': key},
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<void> removeString(String key) async {
    try {
      await removeStringOrThrow(key);
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Hive cache delete failed',
        context: <String, Object?>{
          'operation': 'removeString',
          'cacheKeyLength': key.length,
          'cacheKeyHash': key.hashCode,
        },
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> removeKeysWithPrefix(String prefix) async {
    if (prefix.isEmpty) {
      return;
    }
    try {
      await removeKeysWhereOrThrow(prefix: prefix, predicate: (_) => true);
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Hive cache prefix delete failed',
        context: <String, Object?>{
          'operation': 'removeKeysWithPrefix',
          'prefixLength': prefix.length,
        },
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> removeKeysWhere({
    required String prefix,
    required bool Function(String key) predicate,
  }) async {
    if (prefix.isEmpty) {
      return;
    }
    try {
      await removeKeysWhereOrThrow(prefix: prefix, predicate: predicate);
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Hive cache predicate delete failed',
        context: <String, Object?>{
          'operation': 'removeKeysWhere',
          'prefixLength': prefix.length,
        },
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> putString({
    required String key,
    required String value,
  }) async {
    try {
      await _box.put(key, value);
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Hive cache write failed',
        context: <String, Object?>{
          'operation': 'putString',
          'severity': 'writeFailed',
          'cacheKeyLength': key.length,
          'cacheKeyHash': key.hashCode,
        },
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> clearAll() async {
    try {
      await clearAllOrThrow();
      AppLogger.debug(
        'Hive app cache cleared',
        context: const <String, Object?>{'operation': 'clearAll'},
      );
    } on Object catch (error, stackTrace) {
      AppLogger.error(
        'Hive cache clear failed',
        context: const <String, Object?>{'operation': 'clearAll'},
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
