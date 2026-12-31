import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/overview/data/models/overview_model.dart';
import 'package:colmeia/features/pwa/domain/offline_package.dart';
import 'package:colmeia/features/pwa/domain/offline_package_exception.dart';
import 'package:colmeia/features/pwa/domain/offline_package_repository.dart';
import 'package:colmeia/features/user_context/data/models/current_user_context_model.dart';
import 'package:uuid/uuid.dart';

/// The per-agent key holds a generation id, or an inline legacy v1 package.
/// Writers hold the service's per-agent lock. Readers only follow active ids.
class OfflinePackageStore implements OfflinePackageRepository {
  OfflinePackageStore(this._cache);
  final AppCacheStore _cache;
  final _blocked = <String>{};
  final _pending = <Object, String>{};

  String _prefix(String user) => 'pwa/package/${Uri.encodeComponent(user)}/';
  String _key(String user, String agent) =>
      '${_prefix(user)}${Uri.encodeComponent(agent)}';

  static const _unavailable = OfflinePackageException(
    OfflinePackageIssue.storageUnavailable,
  );

  static final RegExp _generation = RegExp(r'^gen:[a-f0-9-]{36}$');

  void _validateModels(OfflinePackage package) {
    try {
      final context = CurrentUserContextModel.fromJson(
        package.datasets['context'] as Map<String, dynamic>,
      ).toEntity();
      final overview = OverviewModel.fromJson(
        package.datasets['overview'] as Map<String, dynamic>,
      );
      // The overview ends at the last instant of the requested day.
      final end = overview.periodEnd;
      if (!context.isValidFor(package.authorization.userId) ||
          overview.periodStart != package.periodStart ||
          DateTime(end.year, end.month, end.day) != package.periodEnd) {
        throw const FormatException('Offline dataset scope mismatch');
      }
      // Nested model decoders use casts for required fields.
      // ignore: avoid_catching_errors
    } on TypeError {
      throw const FormatException('Invalid offline dataset');
    }
  }

  Future<String?> _readForUpdate(String key) async {
    final cache = _cache;
    try {
      return await (cache is CheckedAppCacheStore
          ? cache.getStringOrThrow(key)
          : cache.getString(key));
    } on Object {
      throw _unavailable;
    }
  }

  Future<void> _writeConfirmed(String key, String value) async {
    final cache = _cache;
    if (cache is CheckedAppCacheStore) {
      try {
        await cache.putStringOrThrow(key: key, value: value);
      } on Object {
        throw _unavailable;
      }
    } else {
      await cache.putString(key: key, value: value);
    }
    if (await _readForUpdate(key) != value) throw _unavailable;
  }

  @override
  Future<void> publish(
    OfflinePackage package, {
    void Function()? beforeCommit,
    Future<void> Function()? onPublished,
  }) async {
    try {
      package.validate();
      _validateModels(package);
    } on FormatException {
      throw const OfflinePackageException(OfflinePackageIssue.incomplete);
    }
    final user = package.authorization.userId;
    final key = _key(user, package.agentId);
    if (_blocked.contains(_prefix(user))) await clearUser(user);
    final id = 'gen:${const Uuid().v4()}';
    final staged = '$key/$id';
    final ticket = Object();
    _pending[ticket] = key;
    void checkActive() {
      if (!_pending.containsKey(ticket)) {
        throw const OfflinePackageException(OfflinePackageIssue.cancelled);
      }
    }

    String? previous;
    var switching = false;
    var committed = false;
    try {
      await _writeConfirmed(staged, jsonEncode(package.toJson()));
      checkActive();
      previous = await _readForUpdate(key);
      checkActive();
      beforeCommit?.call();
      switching = true;
      await _writeConfirmed(key, id);
      checkActive();
      await onPublished?.call();
      checkActive();
      _blocked.remove(key);
      committed = true;
    } on Object {
      if (switching) {
        try {
          if (previous == null || !_pending.containsKey(ticket)) {
            await _cache.purgeKey(key);
          } else {
            await _writeConfirmed(key, previous);
          }
        } on Object {
          // A store can reject both writes (e.g. quota). Keep the old
          // generation available only when it is still the active one.
          if (previous == null ||
              !_pending.containsKey(ticket) ||
              await _cache.getString(key) != previous) {
            _blocked.add(key);
            throw _unavailable;
          }
        }
      }
      rethrow;
    } finally {
      _pending.remove(ticket);
      if (!committed) {
        await _discard(staged);
      } else if (previous != null && _generation.hasMatch(previous)) {
        await _discard('$key/$previous');
      }
    }
  }

  // Cleanup after a confirmed commit must not turn success into a failed
  // publication. User and agent purges also cover orphaned generations.
  Future<void> _discard(String key) async {
    try {
      await _cache.purgeKey(key);
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Unable to discard inactive offline generation',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<OfflinePackage?> read(String user, String agent, DateTime now) async {
    final key = _key(user, agent);
    if (_blocked.contains(key) || _blocked.contains(_prefix(user))) return null;
    final read = Object();
    _pending[read] = key;
    try {
      final value = await _readActive(key, read);
      if (value == null || !_pending.containsKey(read)) return null;
      final decoded = jsonDecode(value);
      if (decoded is! Map<String, dynamic>) return null;
      final package = OfflinePackage.fromJson(decoded);
      _validateModels(package);
      return package.agentId == agent &&
              !package.savedAt.isAfter(now) &&
              package.authorization.permits(user, agent, now)
          ? package
          : null;
    } on FormatException {
      // Preserve unsupported generations for recovery; never expose them.
      return null;
    } finally {
      _pending.remove(read);
    }
  }

  Future<String?> _readActive(String key, Object ticket) async {
    final active = await _cache.getString(key);
    if (active == null || !_pending.containsKey(ticket)) return null;
    if (!_generation.hasMatch(active)) return active;
    final value = await _cache.getString('$key/$active');
    if (value != null || !_pending.containsKey(ticket)) return value;

    // A refresh may have retired this generation between the two reads.
    // Retry once, only for a different pointer, never after revocation.
    final latest = await _cache.getString(key);
    if (latest == null || latest == active || !_pending.containsKey(ticket)) {
      return null;
    }
    return _generation.hasMatch(latest)
        ? _cache.getString('$key/$latest')
        : latest;
  }

  @override
  Future<void> remove(String user, String agent) async {
    final key = _key(user, agent);
    _pending.removeWhere((_, pending) => pending == key);
    _blocked.add(key);
    await _confirmRemoval(() async {
      await Future.wait([
        _cache.purgeKey(key),
        _cache.purgeMatching('$key/'),
      ]);
    });
    _blocked.remove(key);
  }

  @override
  Future<void> clearUser(String user) async {
    final prefix = _prefix(user);
    _pending.removeWhere((_, pending) => pending.startsWith(prefix));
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
