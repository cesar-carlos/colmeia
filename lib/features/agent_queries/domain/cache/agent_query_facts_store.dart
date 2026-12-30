import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';

typedef AgentQueryFactWrite = ({
  String storageKey,
  List<int> payload,
  int schemaVersion,
});

/// Captures the order in which loads started on the same store.
final class const AgentQueryFactWriteGuard(
  final int order,
  final bool Function(String key, int? refreshOrder) _allows,
) {
  /// Only a newer refresh can supersede an overlapping refresh.
  bool call(String storageKey, {bool refresh = false}) =>
      _allows(storageKey, refresh ? order : null);
}

/// Opaque persistence for consolidated agent-query fact payloads.
abstract interface class AgentQueryFactsStore {
  /// Changes after each mutation. A null revision disables read reuse while
  /// writes or invalidations are pending.
  int? get readRevision;

  /// Capture before starting any asynchronous work, including target resolution.
  AgentQueryFactWriteGuard get writeGuard;

  /// Reject late results and drain mutations already queued before sign-out.
  Future<void> invalidatePendingWrites();

  Future<List<int>?> readPayload({
    required String storageKey,
    int? expectedSchemaVersion,
  });

  /// Reads multiple keys; missing or stale entries are omitted.
  Future<Map<String, List<int>>> readPayloadsForKeys({
    required List<String> storageKeys,
    int? expectedSchemaVersion,
  });

  Future<void> writePayload({
    required String storageKey,
    required List<int> payload,
    required int schemaVersion,
  });

  /// Removes stale keys before writing fresh facts in the same mutation.
  /// Updates retention once per affected user. A [refresh] also prevents
  /// earlier requests from overwriting the replaced keys.
  Future<void> writePayloads(
    List<AgentQueryFactWrite> writes, {
    Set<String> removeKeys = const {},
    AgentQueryFactWriteGuard? guard,
    bool refresh = false,
  });

  Future<void> removeKey(String storageKey);

  /// Removes every key that starts with [keyPrefix].
  Future<void> removeMatching(String keyPrefix);

  /// Removes keys for [userId] whose path includes [factKind].
  Future<void> removeMatchingFactKind({
    required String userId,
    required AgentQueryFactKind factKind,
  });
}
