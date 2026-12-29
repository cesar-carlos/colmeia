import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_resolution.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_selection_scope.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolution_cache.dart';

final class _AgentQueryTargetResolutionCacheEntry {
  const _AgentQueryTargetResolutionCacheEntry({
    required this.userId,
    required this.selectionScopeKey,
    required this.resolution,
    required this.resolvedAt,
  });

  final String userId;
  final String selectionScopeKey;
  final AgentQueryTargetResolution resolution;
  final DateTime resolvedAt;

  bool isValid({
    required String userId,
    required String selectionScopeKey,
    required DateTime now,
    required Duration ttl,
  }) {
    final age = now.difference(resolvedAt);
    return this.userId == userId &&
        this.selectionScopeKey == selectionScopeKey &&
        ttl > Duration.zero &&
        !age.isNegative &&
        age < ttl;
  }
}

final class InMemoryAgentQueryTargetResolutionCache
    implements AgentQueryTargetResolutionCache {
  InMemoryAgentQueryTargetResolutionCache({
    Duration Function()? ttl,
    DateTime Function()? now,
  }) : _ttl = ttl ?? (() => AppEnvironment.agentQueryTargetResolutionCacheTtl),
       _now = now ?? DateTime.now;

  static const int _maxEntriesPerUser = 8;

  final Duration Function() _ttl;
  final DateTime Function() _now;
  final Map<String, _AgentQueryTargetResolutionCacheEntry> _entries =
      <String, _AgentQueryTargetResolutionCacheEntry>{};

  final _catalogs =
      <String, ({List<AgentQueryTarget> agents, DateTime loadedAt})>{};

  @override
  List<AgentQueryTarget>? readCatalog(String userId) {
    final catalog = _catalogs[userId];
    if (catalog == null) return null;
    final age = _now().difference(catalog.loadedAt);
    if (age.isNegative || age >= _ttl()) {
      _catalogs.remove(userId);
      return null;
    }
    return catalog.agents;
  }

  @override
  void publishCatalog(String userId, List<AgentQueryTarget> agents) {
    _catalogs[userId] = (agents: List.unmodifiable(agents), loadedAt: _now());
  }

  final _userGenerations = <String, int>{};
  int _globalGeneration = 0;
  int _nextGeneration = 0;

  @override
  int generationFor(String userId) =>
      _userGenerations[userId] ?? _globalGeneration;

  @override
  void publish({
    required String userId,
    required AgentQueryTargetResolution resolution,
    Set<String>? selectedAgentIds,
  }) {
    final selectionScopeKey = AgentQueryTargetSelectionScope.cacheScopeKey(
      selectedAgentIds,
    );
    _entries[_compositeKey(
      userId: userId,
      selectionScopeKey: selectionScopeKey,
    )] = _AgentQueryTargetResolutionCacheEntry(
      userId: userId,
      selectionScopeKey: selectionScopeKey,
      resolution: resolution,
      resolvedAt: _catalogs[userId]?.loadedAt ?? _now(),
    );
    _evictOverflowForUser(userId);
  }

  @override
  AgentQueryTargetResolution? read({
    required String userId,
    Set<String>? selectedAgentIds,
  }) {
    final selectionScopeKey = AgentQueryTargetSelectionScope.cacheScopeKey(
      selectedAgentIds,
    );
    final cached =
        _entries[_compositeKey(
          userId: userId,
          selectionScopeKey: selectionScopeKey,
        )];
    if (cached == null) {
      return null;
    }
    if (!cached.isValid(
      userId: userId,
      selectionScopeKey: selectionScopeKey,
      now: _now(),
      ttl: _ttl(),
    )) {
      _entries.remove(
        _compositeKey(userId: userId, selectionScopeKey: selectionScopeKey),
      );
      return null;
    }
    return cached.resolution;
  }

  @override
  void invalidate({required String userId}) {
    _catalogs.remove(userId);
    _userGenerations[userId] = ++_nextGeneration;
    _entries.removeWhere((_, entry) => entry.userId == userId);
  }

  @override
  void clearAll() {
    _globalGeneration = ++_nextGeneration;
    _catalogs.clear();
    _userGenerations.clear();
    _entries.clear();
  }

  String _compositeKey({
    required String userId,
    required String selectionScopeKey,
  }) {
    return '$userId::$selectionScopeKey';
  }

  void _evictOverflowForUser(String userId) {
    final userEntries = _entries.entries
        .where((entry) => entry.value.userId == userId)
        .toList(growable: false);
    if (userEntries.length <= _maxEntriesPerUser) {
      return;
    }
    userEntries.sort(
      (left, right) => left.value.resolvedAt.compareTo(right.value.resolvedAt),
    );
    final overflow = userEntries.length - _maxEntriesPerUser;
    for (var index = 0; index < overflow; index++) {
      _entries.remove(userEntries[index].key);
    }
  }
}
