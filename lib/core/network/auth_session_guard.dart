import 'dart:async';

import 'package:colmeia/features/auth/data/models/auth_session_model.dart';

/// Shared by startup, login, logout and automatic token renewal.
final class AuthSessionGuard {
  int _generation = 0;
  bool _active = true;
  Future<void> _pending = Future<void>.value();

  int get generation => _generation;

  bool isCurrent(int generation) => _active && _generation == generation;

  void invalidate() {
    _active = false;
    _generation++;
  }

  /// Order credential writes so a logout also clears any write already in
  /// progress. Network refreshes run outside this queue.
  Future<T> serialize<T>(Future<T> Function() action) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    await previous;
    try {
      return await action();
    } finally {
      done.complete();
    }
  }

  Future<bool> saveLogin(int generation, Future<void> Function() save) {
    return serialize(() async {
      if (_generation != generation) return false;
      await save();
      if (_generation != generation) return false;
      _generation++;
      _active = true;
      return true;
    });
  }

  /// Another tab or a second refresh path may have rotated the stored
  /// credentials without changing the generation in this isolate.
  Future<bool> applyRefresh({
    required int generation,
    required AuthSessionModel original,
    required Future<AuthSessionModel?> Function() read,
    required Future<void> Function() write,
  }) {
    return serialize(() async {
      if (!isCurrent(generation)) return false;
      final stored = await read();
      if (!isCurrent(generation) ||
          stored == null ||
          stored.userId != original.userId ||
          stored.refreshToken != original.refreshToken ||
          stored.accessToken != original.accessToken) {
        return false;
      }
      await write();
      return isCurrent(generation);
    });
  }
}
