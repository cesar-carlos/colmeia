import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/pwa/domain/offline_package.dart';
import 'package:colmeia/features/pwa/domain/offline_package_exception.dart';
import 'package:colmeia/features/pwa/domain/offline_package_repository.dart';

/// One transactional key write publishes a complete generation; failed writes retain the previous value.
class OfflinePackageStore implements OfflinePackageRepository {
  OfflinePackageStore(this._cache);
  final AppCacheStore _cache;
  final _blocked = <String>{};
  final _reads = <Object, String>{};

  String _prefix(String user) => 'pwa/package/${Uri.encodeComponent(user)}/';
  String _key(String user, String agent) =>
      '${_prefix(user)}${Uri.encodeComponent(agent)}';

  @override
  Future<void> publish(OfflinePackage package) async {
    final user = package.authorization.userId;
    final key = _key(user, package.agentId);
    if (_blocked.contains(_prefix(user))) await clearUser(user);
    final value = jsonEncode(package.toJson());
    await _cache.putString(key: key, value: value);
    // Ordinary caches may treat quota failures as misses. Explicitly selected
    // offline data must never report a successful download without persistence.
    if (await _cache.getString(key) != value) {
      throw const OfflinePackageException(
        OfflinePackageIssue.storageUnavailable,
      );
    }
    _blocked.remove(key);
  }

  @override
  Future<OfflinePackage?> read(String user, String agent, DateTime now) async {
    final key = _key(user, agent);
    if (_blocked.contains(key) || _blocked.contains(_prefix(user))) return null;
    final read = Object();
    _reads[read] = key;
    try {
      final value = await _cache.getString(key);
      if (value == null || !_reads.containsKey(read)) return null;
      final decoded = jsonDecode(value);
      if (decoded is! Map<String, dynamic>) return null;
      final package = OfflinePackage.fromJson(decoded);
      return package.agentId == agent &&
              package.authorization.permits(user, agent, now)
          ? package
          : null;
    } on FormatException {
      // Preserve unsupported generations for recovery; never expose them.
      return null;
    } finally {
      _reads.remove(read);
    }
  }

  @override
  Future<void> remove(String user, String agent) async {
    final key = _key(user, agent);
    _reads.removeWhere((_, pending) => pending == key);
    _blocked.add(key);
    await _confirmRemoval(() => _cache.purgeKey(key));
    _blocked.remove(key);
  }

  @override
  Future<void> clearUser(String user) async {
    final prefix = _prefix(user);
    _reads.removeWhere((_, pending) => pending.startsWith(prefix));
    _blocked.add(prefix);
    await _confirmRemoval(() => _cache.purgeMatching(prefix));
    _blocked.removeWhere((key) => key.startsWith(prefix));
  }

  Future<void> _confirmRemoval(Future<void> Function() remove) async {
    try {
      await remove();
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Offline package removal could not be confirmed',
        error: error,
        stackTrace: stackTrace,
      );
      throw const OfflinePackageException(
        OfflinePackageIssue.storageUnavailable,
      );
    }
  }
}
