import 'package:colmeia/features/agent_queries/data/scheduling/cache_refresh_lock.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_local_datasource.dart';
import 'package:colmeia/features/client_agents/domain/entities/pending_agent_action.dart';

/// Shared across repository instances. On Web the named locks also span tabs.
extension PendingClientAgentActionsQueue on ClientAgentsLocalDataSource {
  static final CacheRefreshLock _locks = createCacheRefreshLock();

  /// Only one synchronizer may recover abandoned attempts for this user.
  /// Network waits never hold the separate queue mutation lock.
  Future<T> runPendingSync<T>(String userId, Future<T> Function() sync) =>
      _locks.run('client-agents-sync-$userId', sync);

  /// Return the input list unchanged to skip a write.
  Future<List<PendingAgentAction>> updatePendingActions({
    required String userId,
    required List<PendingAgentAction> Function(List<PendingAgentAction>) update,
  }) => _locks.run('client-agents-queue-$userId', () async {
    final current = await readPendingActions(userId: userId);
    final next = update(current);
    if (!identical(current, next)) {
      await savePendingActions(userId: userId, actions: next);
    }
    return next;
  });
}
