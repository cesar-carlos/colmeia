import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';

typedef AgentQueryFactWrite = ({
  String storageKey,
  List<int> payload,
  int schemaVersion,
});

/// Opaque persistence for consolidated agent-query fact payloads.
abstract interface class AgentQueryFactsStore {
  /// Changes after each mutation. A null revision disables read reuse while
  /// writes or invalidations are pending.
  int? get readRevision;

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

  /// Applies writes in order, updating retention once per affected user.
  Future<void> writePayloads(List<AgentQueryFactWrite> writes);

  Future<void> removeKey(String storageKey);

  /// Removes every key that starts with [keyPrefix].
  Future<void> removeMatching(String keyPrefix);

  /// Removes keys for [userId] whose path includes [factKind].
  Future<void> removeMatchingFactKind({
    required String userId,
    required AgentQueryFactKind factKind,
  });
}
