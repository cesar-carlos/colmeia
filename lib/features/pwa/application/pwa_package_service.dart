import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/core/pwa/pwa_platform.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/pwa/domain/offline_download_stage.dart';
import 'package:colmeia/features/pwa/domain/offline_package.dart';
import 'package:colmeia/features/pwa/domain/offline_package_exception.dart';
import 'package:colmeia/features/pwa/domain/offline_package_repository.dart';
import 'package:uuid/uuid.dart';

typedef OfflineDatasetLoader = Future<Map<String, dynamic>> Function(
  String userId,
  String agentId,
  DateTime start,
  DateTime end,
  AgentQueriesCancelScope cancelScope,
);

class PwaPackageService {
  PwaPackageService({
    required this.platform,
    required this.store,
    required this._cache,
    required this._authorization,
    required this._loader,
    DateTime Function()? clock,
    this.onRevoked,
    this.selectionLock,
  }) : _clock = clock ?? DateTime.now;
  final void Function()? onRevoked;
  final CacheRefreshLock? selectionLock;
  final PwaPlatform platform;
  final OfflinePackageRepository store;
  final AppCacheStore _cache;
  final OfflineAuthorizationGateway _authorization;
  final OfflineDatasetLoader _loader;
  final DateTime Function() _clock;
  int _generation = 0;
  int _purgeGeneration = 0;
  final _pending = <AgentQueriesCancelScope, String>{};
  final _agentGeneration = <String, int>{};
  final _agentPurges = <String, int>{};
  final _removing = <(String, String), Object>{};
  Future<void> _agentLock(
    String user,
    String agent,
    Future<void> Function() action,
  ) =>
      selectionLock?.run('offline-$user-$agent', action) ??
      platform.withLock('offline-$user-$agent', action);
  String _removalKey(String user, String agent) =>
      'pwa/removal/${Uri.encodeComponent(user)}/${Uri.encodeComponent(agent)}';
  Future<void> _selection(String user, Future<void> Function() action) =>
      selectionLock?.run('offline-selection-$user', action) ??
      platform.withLock('offline-selection-$user', action);
  String _selectionKey(String user) =>
      'pwa/selected/${Uri.encodeComponent(user)}';

  Future<List<String>> selectedAgents(String user) async {
    final raw = await _cache.getString(_selectionKey(user));
    return _decodeSelection(raw) ?? <String>[];
  }

  List<String>? _decodeSelection(String? raw) {
    if (raw == null) return <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List || decoded.any((value) => value is! String)) {
        return null;
      }
      return decoded.cast<String>();
    } on FormatException {
      return null;
    }
  }

  Future<({String? raw, List<String> agents})> _selectionForUpdate(
    String key,
  ) async {
    final cache = _cache;
    final raw = cache is CheckedAppCacheStore
        ? await cache.getStringOrThrow(key)
        : await cache.getString(key);
    final selected = _decodeSelection(raw);
    if (selected == null) {
      throw const OfflinePackageException(
        OfflinePackageIssue.storageUnavailable,
      );
    }
    return (raw: raw, agents: selected);
  }

  Future<void> _selectPublished(
    String user,
    String agent,
    void Function() checkCancelled,
  ) => _selection(user, () async {
    checkCancelled();
    final key = _selectionKey(user);
    final (raw: previous, agents: selected) = await _selectionForUpdate(key);
    checkCancelled();
    if (selected.contains(agent)) return;

    final value = jsonEncode({...selected, agent}.toList()..sort());
    var confirmed = false;
    try {
      await _writeConfirmed(key, value);
      confirmed = true;
      checkCancelled();
    } on Object {
      // Undo only our insertion, while the user's selection lock is held.
      if (confirmed || await _cache.getString(key) == value) {
        if (previous == null) {
          await _cache.removeString(key);
        } else {
          await _writeConfirmed(key, previous);
        }
      }
      rethrow;
    }
  });

  Future<void> _writeConfirmed(String key, String value) async {
    final cache = _cache;
    if (cache is CheckedAppCacheStore) {
      return cache.putStringOrThrow(key: key, value: value);
    }
    await cache.putString(key: key, value: value);
    if (await cache.getString(key) != value) {
      throw const OfflinePackageException(
        OfflinePackageIssue.storageUnavailable,
      );
    }
  }

  Future<bool> canRestoreOffline(String user) async {
    if (platform.online) return false;
    final generation = _purgeGeneration;
    for (final agent in await selectedAgents(user)) {
      final package = await read(user, agent);
      if (generation != _purgeGeneration || platform.online) return false;
      if (package != null) return true;
    }
    return false;
  }

  Future<OfflinePackage?> read(String user, String agent) async {
    if (_removing.containsKey((user, agent))) return null;
    final generation = _purgeGeneration;
    final purge = _agentPurges[agent];
    final package = await store.read(user, agent, _clock());
    if (package == null ||
        package.agentId != agent ||
        generation != _purgeGeneration ||
        purge != _agentPurges[agent] ||
        !package.authorization.permits(user, agent, _clock())) {
      return null;
    }
    return package;
  }

  Future<void> synchronize(
    String user,
    String agent, {
    void Function(OfflineDownloadStage)? onProgress,
    AgentQueriesCancelScope? cancelScope,
    bool ifStale = false,
  }) async {
    if (!platform.online) {
      throw const OfflinePackageException(
        OfflinePackageIssue.connectionRequired,
      );
    }
    final generation = _generation;
    final purgeGeneration = _purgeGeneration;
    final removalKey = _removalKey(user, agent);
    final removalVersion = await _cache.getString(removalKey);
    final agentGeneration = _agentGeneration[agent] ?? 0;
    await _agentLock(user, agent, () async {
      platform.beginWork();
      final elapsed = Stopwatch()..start();
      var published = false;
      final scope = cancelScope ?? AgentQueriesCancelScope();
      final agentPurge = _agentPurges[agent] ?? 0;
      void checkCancelled() {
        if (generation != _generation ||
            scope.isCancelled ||
            agentGeneration != (_agentGeneration[agent] ?? 0)) {
          throw const OfflinePackageException(OfflinePackageIssue.cancelled);
        }
      }

      bool purged() =>
          purgeGeneration != _purgeGeneration ||
          agentPurge != (_agentPurges[agent] ?? 0);
      _pending[scope] = agent;
      try {
        if (await _cache.getString(removalKey) != removalVersion) {
          throw const OfflinePackageException(OfflinePackageIssue.cancelled);
        }
        checkCancelled();
        if (ifStale) {
          final current = await read(user, agent);
          checkCancelled();
          final reference = _clock();
          if (current != null &&
              current.covers(reference) &&
              current.authorization.permits(user, agent, reference) &&
              !current.savedAt.isAfter(reference) &&
              reference.difference(current.savedAt) <
                  const Duration(minutes: 15)) {
            return;
          }
        }
        onProgress?.call(OfflineDownloadStage.authorizing);
        var authorization = await _authorization.authorize(agent);
        checkCancelled();
        if (!authorization.permits(user, agent, _clock().toUtc())) {
          throw const OfflinePackageException(
            OfflinePackageIssue.authorizationExpired,
          );
        }
        final now = _clock();
        final end = DateTime(now.year, now.month, now.day);
        final start = OfflinePackage.startFor(end);
        onProgress?.call(OfflineDownloadStage.downloading);
        final datasets = await _loader(user, agent, start, end, scope);
        checkCancelled();
        onProgress?.call(OfflineDownloadStage.revalidating);
        authorization = await _authorization.authorize(agent);
        checkCancelled();
        if (!authorization.permits(user, agent, _clock().toUtc())) {
          throw const OfflinePackageException(
            OfflinePackageIssue.authorizationExpired,
          );
        }
        onProgress?.call(OfflineDownloadStage.saving);
        checkCancelled();
        final package = OfflinePackage(
          authorization: authorization,
          agentId: agent,
          savedAt: _clock().toUtc(),
          periodStart: start,
          periodEnd: end,
          datasets: datasets,
        );
        void checkPublication() {
          checkCancelled();
          if (!authorization.permits(user, agent, _clock())) {
            throw const OfflinePackageException(
              OfflinePackageIssue.authorizationExpired,
            );
          }
        }

        try {
          await store.publish(
            package,
            beforeCommit: checkPublication,
            onPublished: () async {
              try {
                await _selectPublished(user, agent, checkPublication);
              } on OfflinePackageException {
                rethrow;
              } on Object catch (error, stackTrace) {
                AppLogger.warning(
                  'Unable to save offline store selection',
                  error: error,
                  stackTrace: stackTrace,
                );
                throw const OfflinePackageException(
                  OfflinePackageIssue.storageUnavailable,
                );
              }
            },
          );
        } on Object {
          if (purged()) await store.remove(user, agent);
          rethrow;
        }
        published = true;
        if (!purged()) _removing.remove((user, agent));
      } on AuthorizationFailure {
        _agentPurges[agent] = (_agentPurges[agent] ?? 0) + 1;
        cancel(agentId: agent);
        try {
          await _removeLocked(user, agent);
        } on Object catch (error, stackTrace) {
          AppLogger.warning(
            'Unable to finish removing a revoked offline package',
            error: error,
            stackTrace: stackTrace,
          );
        }
        rethrow;
      } on SessionFailure {
        try {
          await clearUser(user);
        } on Object catch (error, stackTrace) {
          AppLogger.warning(
            'Unable to finish removing revoked offline packages',
            error: error,
            stackTrace: stackTrace,
          );
        }
        onRevoked?.call();
        rethrow;
      } finally {
        AppLogger.info(
          'pwa.package.synchronization',
          context: {
            'published': published,
            'durationMs': elapsed.elapsedMilliseconds,
          },
        );
        _pending.remove(scope);
        platform.endWork();
      }
    });
  }

  Future<void> remove(String user, String agent) async {
    final link = (user, agent);
    final removal = Object();
    _removing[link] = removal;
    _agentPurges[agent] = (_agentPurges[agent] ?? 0) + 1;
    cancel(agentId: agent);
    await _agentLock(user, agent, () => _removeLocked(user, agent));
    if (identical(_removing[link], removal)) _removing.remove(link);
  }

  Future<void> _removeLocked(String user, String agent) async {
    await Future.wait<void>([
      store.remove(user, agent),
      _writeConfirmed(_removalKey(user, agent), const Uuid().v4()),
      _selection(user, () async {
        final key = _selectionKey(user);
        final selected = (await _selectionForUpdate(key)).agents;
        if (!selected.contains(agent)) return;
        selected.removeWhere((id) => id == agent);
        await _writeConfirmed(key, jsonEncode(selected));
      }),
    ]);
  }

  void cancel({String? agentId}) {
    if (agentId == null) {
      _generation++;
    } else {
      _agentGeneration[agentId] = (_agentGeneration[agentId] ?? 0) + 1;
    }
    for (final entry in _pending.entries.toList()) {
      if (agentId == null || entry.value == agentId) entry.key.cancelAll();
    }
  }

  void invalidateSession() {
    _purgeGeneration++;
    cancel();
  }

  Future<void> clearUser(String user) async {
    invalidateSession();
    await Future.wait<void>([
      store.clearUser(user),
      _selection(user, () => _cache.purgeKey(_selectionKey(user))),
    ]);
  }
}
