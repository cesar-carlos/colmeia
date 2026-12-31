/// Key-value cache used by feature local datasources (dashboards, reports).
///
/// TTL and per-resource invalidation stay in repositories or use cases that
/// own the cache keys; this type only persists opaque string payloads.
abstract class AppCacheStore {
  Future<String?> getString(String key);

  Future<void> putString({
    required String key,
    required String value,
  });

  /// Removes a single entry when present (e.g. invalidate stale agent detail).
  Future<void> removeString(String key);

  /// Removes every entry whose key starts with [prefix].
  Future<void> removeKeysWithPrefix(String prefix);

  /// Removes entries under [prefix] that satisfy [predicate].
  Future<void> removeKeysWhere({
    required String prefix,
    required bool Function(String key) predicate,
  });

  /// Clears all cached entries (e.g. after sign-out so another user never reads
  /// stale dashboard or report snapshots).
  Future<void> clearAll();
}

/// Operations for records that cannot safely treat storage errors as misses.
abstract interface class CheckedAppCacheStore implements AppCacheStore {
  Future<String?> getStringOrThrow(String key);

  Future<void> putStringOrThrow({required String key, required String value});
}

/// Reads a caller-sized batch in one transaction. Missing or unreadable
/// values are omitted, just as [AppCacheStore.getString] returns null.
abstract interface class BatchAppCacheStore implements AppCacheStore {
  Future<Map<String, String>> getStrings(List<String> keys);
}

/// Confirms the caller-sized batch only after the transaction commits.
abstract interface class CheckedBatchCacheWriter
    implements CheckedAppCacheStore {
  Future<void> putStringsOrThrow(Map<String, String> values);
}

/// Lists matching keys without loading their payloads or hiding read errors.
abstract interface class CacheKeyReader implements AppCacheStore {
  Future<List<String>> keysWithPrefix(String prefix);
}

extension CacheKeyListing on AppCacheStore {
  Future<List<String>> listCacheKeys(String prefix) async {
    final cache = this;
    if (cache is CacheKeyReader) return cache.keysWithPrefix(prefix);
    // Older adapters expose keys only through the removal predicate.
    final keys = <String>[];
    await cache.removeKeysWhere(
      prefix: prefix,
      predicate: (key) {
        keys.add(key);
        return false;
      },
    );
    return keys;
  }
}

/// Private data must be purged durably. Ordinary cache cleanup is best effort.
abstract interface class CheckedCachePurge implements AppCacheStore {
  Future<void> removeStringOrThrow(String key);

  Future<void> removeKeysWhereOrThrow({
    required String prefix,
    required bool Function(String key) predicate,
  });

  Future<void> clearAllOrThrow();
}

extension PrivateCacheRemoval on AppCacheStore {
  Future<void> purgeKey(String key) async {
    final cache = this;
    if (cache is CheckedCachePurge) return cache.removeStringOrThrow(key);
    await removeString(key);
    final remaining = cache is CheckedAppCacheStore
        ? await cache.getStringOrThrow(key)
        : await getString(key);
    if (remaining != null) throw StateError('Cache removal was not confirmed');
  }

  Future<void> purgeMatching(
    String prefix, {
    bool Function(String key)? predicate,
  }) async {
    if (prefix.isEmpty) throw ArgumentError.value(prefix, 'prefix');
    final cache = this;
    if (cache is CheckedCachePurge) {
      return cache.removeKeysWhereOrThrow(
        prefix: prefix,
        predicate: predicate ?? (_) => true,
      );
    }
    if (predicate == null) {
      await removeKeysWithPrefix(prefix);
    } else {
      await removeKeysWhere(prefix: prefix, predicate: predicate);
    }
    // Legacy stores expose key enumeration only through this predicate.
    var remaining = false;
    await removeKeysWhere(
      prefix: prefix,
      predicate: (key) {
        if (predicate?.call(key) ?? true) remaining = true;
        return false;
      },
    );
    if (remaining) throw StateError('Cache purge was not confirmed');
  }
}
