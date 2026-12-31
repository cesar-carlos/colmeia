import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/cache_refresh_lock.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_local_datasource.dart';

/// Keep HTTP requests concurrent. Serialize only local access and discard
/// responses started before a confirmed change to the same access list.
final class ClientAccessCache {
  ClientAccessCache.approved(String userId)
    : _key = 'approved-agents/${Uri.encodeComponent(userId)}';

  ClientAccessCache.detail(String userId, String agentId)
    : _key =
          'approved-agent/${Uri.encodeComponent(userId)}/${Uri.encodeComponent(agentId)}';

  ClientAccessCache.owner(String userId, String agentId)
    : _key =
          'approved-clients/${Uri.encodeComponent(userId)}/${Uri.encodeComponent(agentId)}';

  final String _key;
  static final CacheRefreshLock _locks = createCacheRefreshLock();
  static final _pending = <String, Set<Object>>{};

  Future<T> local<T>(Future<T> Function() action) => _locks.run(_key, action);

  Future<T> refresh<T>({
    required Future<T> Function() fetch,
    required Future<void> Function(T) save,
  }) async {
    final pending = _pending.putIfAbsent(_key, () => <Object>{});
    final ticket = Object();
    pending.add(ticket);
    try {
      final value = await fetch();
      await local(() async {
        if (!pending.contains(ticket)) throw const OperationCancelledFailure();
        await save(value);
      });
      if (!pending.contains(ticket)) throw const OperationCancelledFailure();
      return value;
    } finally {
      if (pending.remove(ticket) && pending.isEmpty) _pending.remove(_key);
    }
  }

  Future<void> invalidate(Future<void> Function() purge) {
    _pending.remove(_key)?.clear();
    return local(purge);
  }
}

extension ApprovedAgentInvalidation on ClientAgentsLocalDataSource {
  Future<void> invalidateApprovedAgents(
    String userId,
    Iterable<String> agentIds,
  ) async {
    await Future.wait([
      ClientAccessCache.approved(userId).invalidate(
        () => clearApprovedAgentPages(userId: userId),
      ),
      for (final id in agentIds)
        ClientAccessCache.detail(userId, id).invalidate(
          () => clearApprovedAgentDetail(userId: userId, agentId: id),
        ),
    ]);
  }
}
