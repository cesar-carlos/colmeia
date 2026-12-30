import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';

extension AgentQueryFactsPersistence on AgentQueryFactsStore {
  /// SQL results remain usable when the local cache cannot be updated.
  Future<bool> tryWritePayloads(
    List<AgentQueryFactWrite> writes, {
    required Set<String> removeKeys,
    required AgentQueryFactWriteGuard guard,
    required bool refresh,
  }) async {
    try {
      await writePayloads(
        writes,
        removeKeys: removeKeys,
        guard: guard,
        refresh: refresh,
      );
      return true;
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Unable to persist all query facts',
        context: {'writes': writes.length, 'removals': removeKeys.length},
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }
}
