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
