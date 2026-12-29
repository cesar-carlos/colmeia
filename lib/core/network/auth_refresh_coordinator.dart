import 'dart:async';

import 'package:colmeia/core/network/api_routes.dart';
import 'package:colmeia/core/network/auth_request_options.dart';
import 'package:colmeia/core/network/auth_session_accessor.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/auth/data/models/client_refresh_response_dto.dart';

import 'package:dio/dio.dart';

class AuthRefreshCoordinator {
  AuthRefreshCoordinator({
    required this._refreshDio,
    required this._sessionAccessor,
    required this._sessionEvents,
  });

  final Dio _refreshDio;
  final AuthSessionAccessor _sessionAccessor;
  final AuthSessionEvents _sessionEvents;
  static const Set<int> _sessionInvalidationStatusCodes = <int>{400, 401, 403};

  ({int generation, Future<String?> operation})? _inFlightRefresh;

  int get sessionGeneration => _sessionEvents.guard.generation;

  Future<String?> refreshAccessToken() {
    final generation = sessionGeneration;
    if (!_sessionEvents.guard.isCurrent(generation)) {
      return Future.value();
    }
    final inFlight = _inFlightRefresh;
    if (inFlight != null && inFlight.generation == generation) {
      return inFlight.operation;
    }

    final operation = _refresh(generation).whenComplete(() {
      if (_inFlightRefresh?.generation == generation) {
        _inFlightRefresh = null;
      }
    });
    _inFlightRefresh = (generation: generation, operation: operation);
    return operation;
  }

  Future<String?> _refresh(int generation) async {
    final guard = _sessionEvents.guard;
    final currentSession = await _sessionAccessor.read();
    if (currentSession == null || !guard.isCurrent(generation)) {
      return null;
    }

    Future<bool> apply(Future<void> Function() write) => guard.applyRefresh(
      generation: generation,
      original: currentSession,
      read: _sessionAccessor.read,
      write: write,
    );

    try {
      final response = await _refreshDio.post<Map<String, dynamic>>(
        ClientAuthApiRoutes.refresh,
        data: <String, Object?>{
          'refreshToken': currentSession.refreshToken,
        },
        options: Options(
          extra: <String, Object?>{
            AuthRequestOptions.skipAuth: true,
          },
        ),
      );
      if (!guard.isCurrent(generation)) return null;
      final responseBody = response.data;
      if (responseBody == null) {
        throw const FormatException('Refresh response is null');
      }
      final refreshedSession =
          ClientRefreshResponseDto.fromJson(
            responseBody,
          ).tokens.toSessionModel(
            userId: currentSession.userId,
            email: currentSession.email,
            role: currentSession.role,
            accountStatus: currentSession.accountStatus,
          );
      final saved = await apply(() => _sessionAccessor.save(refreshedSession));
      if (!saved || !guard.isCurrent(generation)) return null;
      _sessionEvents.notifySessionRenewed();
      return refreshedSession.accessToken;
    } on DioException catch (error) {
      if (!guard.isCurrent(generation)) return null;
      if (_shouldInvalidateSession(error.response?.statusCode)) {
        final cleared = await apply(_sessionAccessor.clear);
        if (!cleared || !guard.isCurrent(generation)) return null;
        _sessionEvents.notifyInvalidated();
      }
      rethrow;
    }
  }

  bool _shouldInvalidateSession(int? statusCode) {
    return statusCode != null &&
        _sessionInvalidationStatusCodes.contains(statusCode);
  }
}
