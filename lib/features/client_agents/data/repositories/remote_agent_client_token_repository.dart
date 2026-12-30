import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/core/network/dio_transient_hub_error.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/cache_refresh_lock.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_ports.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_remote_datasource.dart';
import 'package:colmeia/features/client_agents/data/models/client_agent_token_request_dto.dart';
import 'package:colmeia/features/client_agents/data/storage/local_agent_client_token_store.dart';
import 'package:colmeia/features/client_agents/data/validation/client_agents_id_validators.dart';
import 'package:colmeia/features/client_agents/domain/client_agents_failure_ui_key.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agent_token_snapshot.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_repository.dart';
import 'package:dio/dio.dart';
import 'package:result_dart/result_dart.dart';

/// Server-primary implementation of [AgentClientTokenRepository] with a local
/// secure-storage cache as offline fallback for reads.
///
/// Writes always go to the server first; the local cache is only updated
/// after a successful PUT, so on conflicts the device never carries a token
/// the server is unaware of. The bulk [readMany] used by the agent_queries
/// SQL pipeline still serves from the local cache to avoid N round trips per
/// dashboard refresh — `saveToken` keeps the cache hot for that path.
class RemoteAgentClientTokenRepository implements AgentClientTokenRepository {
  RemoteAgentClientTokenRepository({
    required this._remoteDataSource,
    required this._localStore,
  });

  static const int _readManyHydrationConcurrency = 6;
  static const Duration _readManyFreshCacheTtl = Duration(minutes: 1);

  final ClientAgentTokenRemoteDataSource _remoteDataSource;
  final LocalAgentClientTokenStore _localStore;

  // GETs may overlap a PUT. Only serialize mutations for the same storage
  // key, and keep a generation only while somebody is reading that key.
  final CacheRefreshLock _locks = createCacheRefreshLock();
  final _reads = <String, _TokenReads>{};

  String _key(String user, String agent) =>
      'client-token/${Uri.encodeComponent(user.trim())}/${Uri.encodeComponent(agent.trim())}';

  _TokenReadGeneration _beginRead(String user, String agent) {
    final key = _key(user, agent);
    final reads = _reads.putIfAbsent(key, () => _TokenReads(key));
    reads.readers++;
    return _TokenReadGeneration(reads, ++reads.issued);
  }

  void _endRead(_TokenReadGeneration generation) {
    final reads = generation.reads;
    reads.readers--;
    if (reads.readers == 0 && !reads.obsolete) {
      _reads.remove(reads.key);
    }
  }

  // Called under the per-link lock. A secure-storage read can start while
  // the old value is still on disk, so keep this generation closed until
  // the mutation finishes.
  Future<void> _replaceLocalToken(
    String user,
    String agent,
    String? token,
  ) async {
    final key = _key(user, agent);
    _reads.putIfAbsent(key, () => _TokenReads(key)).obsolete = true;
    try {
      await _syncLocalCache(userId: user, agentId: agent, token: token);
    } finally {
      _reads.remove(key);
    }
  }

  Future<String?> _putToken(
    String user,
    String agent,
    ClientAgentTokenRequestDto request,
  ) {
    final key = _key(user, agent);
    return _locks.run(key, () async {
      final response = await _remoteDataSource.putClientAgentToken(
        agentId: agent,
        request: request,
      );
      requireMatchingAgentId(requested: agent, returned: response.agentId);
      final token = request.clientToken == null
          ? null
          : _normalize(response.clientToken);
      await _replaceLocalToken(user, agent, token);
      return token;
    });
  }

  Future<bool> _mirrorRead(
    _TokenReadGeneration generation,
    String user,
    String agent,
    String? token,
  ) => _locks.run(generation.reads.key, () async {
    if (generation.obsolete) return false;
    // Only a confirmed response supersedes earlier GETs. Starting a second
    // request or encountering a transient error must not cancel a valid GET.
    final reads = generation.reads
      ..accepted = generation.order
      ..updating = true;
    try {
      await _syncLocalCache(userId: user, agentId: agent, token: token);
    } finally {
      reads
        ..localChangedThrough = reads.issued
        ..updating = false;
    }
    return true;
  });

  @override
  Future<AppResult<ClientAgentTokenSnapshot>> getToken({
    required String userId,
    required String agentId,
  }) async {
    final trimmedAgentId = agentId.trim();
    if (trimmedAgentId.isEmpty) {
      return const Failure<ClientAgentTokenSnapshot, AppFailure>(
        ValidationFailure(
          message: 'Agent id is empty',
          userMessage: 'Invalid agent identifier.',
        ),
      );
    }

    final generation = _beginRead(userId, trimmedAgentId);
    try {
      final response = await _remoteDataSource.fetchClientAgentToken(
        agentId: trimmedAgentId,
      );
      requireMatchingAgentId(
        requested: trimmedAgentId,
        returned: response.agentId,
      );
      final normalized = _normalize(response.clientToken);
      final accepted = await _mirrorRead(
        generation,
        userId,
        trimmedAgentId,
        normalized,
      );
      if (!accepted || generation.obsolete) {
        return const Failure(OperationCancelledFailure());
      }
      return Success<ClientAgentTokenSnapshot, AppFailure>(
        ClientAgentTokenSnapshot(token: normalized),
      );
    } on Object catch (error, stackTrace) {
      final context = <String, Object?>{
        'operation': 'getClientAgentToken',
        'userId': userId,
        'agentId': trimmedAgentId,
        ClientAgentsFailureUiKey.field:
            ClientAgentsFailureUiKey.getClientAgentToken,
      };
      if (await _canUseCachedToken(
        error,
        generation: generation,
        userId: userId,
        agentId: trimmedAgentId,
      )) {
        final cached = await _localStore.read(
          userId: userId,
          agentId: trimmedAgentId,
        );
        if (cached != null && generation.canReturnToken) {
          AppLogger.warning(
            'Client agent token GET failed; serving from local cache',
            context: context,
            error: error,
            stackTrace: stackTrace,
          );
          return Success(ClientAgentTokenSnapshot(token: cached));
        }
      }
      // The hub returns a successful null token for a linked agent with
      // no token configured. A missing link is not a temporary outage.
      if (error is DioException && error.response?.statusCode == 404) {
        return Failure(
          AuthorizationFailure(
            message: 'Client agent link not found',
            userMessage: 'Vínculo com o agente não encontrado.',
            cause: error,
            stackTrace: stackTrace,
            context: {...context, 'httpStatusCode': 404},
          ),
        );
      }
      return Failure(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to read client agent token',
          fallbackUserMessage:
              'Nao foi possivel ler o token do agente no servidor.',
          context: context,
        ),
      );
    } finally {
      _endRead(generation);
    }
  }

  @override
  Future<AppResult<ClientAgentTokenSnapshot>> saveToken({
    required String userId,
    required String agentId,
    required String clientToken,
  }) async {
    final trimmedAgentId = agentId.trim();
    if (trimmedAgentId.isEmpty) {
      return const Failure<ClientAgentTokenSnapshot, AppFailure>(
        ValidationFailure(
          message: 'Agent id is empty',
          userMessage: 'Invalid agent identifier.',
        ),
      );
    }

    final request = ClientAgentTokenRequestDto(clientToken: clientToken);
    final validationError = request.validationError();
    if (validationError != null) {
      return Failure<ClientAgentTokenSnapshot, AppFailure>(
        ValidationFailure(
          message: validationError,
          userMessage: 'O token excede o limite permitido pelo servidor (512 caracteres).',
          context: <String, Object?>{
            'operation': 'saveClientAgentToken',
            'agentId': trimmedAgentId,
            ClientAgentsFailureUiKey.field:
                ClientAgentsFailureUiKey.saveClientAgentToken,
          },
        ),
      );
    }

    try {
      final normalized = await _putToken(userId, trimmedAgentId, request);
      return Success<ClientAgentTokenSnapshot, AppFailure>(
        ClientAgentTokenSnapshot(token: normalized),
      );
    } on DioException catch (error, stackTrace) {
      return Failure<ClientAgentTokenSnapshot, AppFailure>(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to save client agent token',
          fallbackUserMessage:
              'Nao foi possivel salvar o token do agente no servidor.',
          context: <String, Object?>{
            'operation': 'saveClientAgentToken',
            'userId': userId,
            'agentId': trimmedAgentId,
            ClientAgentsFailureUiKey.field:
                ClientAgentsFailureUiKey.saveClientAgentToken,
          },
        ),
      );
    } on Object catch (error, stackTrace) {
      return Failure<ClientAgentTokenSnapshot, AppFailure>(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to save client agent token',
          fallbackUserMessage:
              'Nao foi possivel salvar o token do agente no servidor.',
          context: <String, Object?>{
            'operation': 'saveClientAgentToken',
            'userId': userId,
            'agentId': trimmedAgentId,
            ClientAgentsFailureUiKey.field:
                ClientAgentsFailureUiKey.saveClientAgentToken,
          },
        ),
      );
    }
  }

  @override
  Future<AppResult<Unit>> removeToken({
    required String userId,
    required String agentId,
  }) async {
    final trimmedAgentId = agentId.trim();
    if (trimmedAgentId.isEmpty) {
      return const Failure<Unit, AppFailure>(
        ValidationFailure(
          message: 'Agent id is empty',
          userMessage: 'Invalid agent identifier.',
        ),
      );
    }

    try {
      await _putToken(
        userId,
        trimmedAgentId,
        const ClientAgentTokenRequestDto(clientToken: null),
      );
      return const Success<Unit, AppFailure>(unit);
    } on DioException catch (error, stackTrace) {
      return Failure<Unit, AppFailure>(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to remove client agent token',
          fallbackUserMessage:
              'Nao foi possivel remover o token do agente no servidor.',
          context: <String, Object?>{
            'operation': 'removeClientAgentToken',
            'userId': userId,
            'agentId': trimmedAgentId,
            ClientAgentsFailureUiKey.field:
                ClientAgentsFailureUiKey.removeClientAgentToken,
          },
        ),
      );
    } on Object catch (error, stackTrace) {
      return Failure<Unit, AppFailure>(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to remove client agent token',
          fallbackUserMessage:
              'Nao foi possivel remover o token do agente no servidor.',
          context: <String, Object?>{
            'operation': 'removeClientAgentToken',
            'userId': userId,
            'agentId': trimmedAgentId,
            ClientAgentsFailureUiKey.field:
                ClientAgentsFailureUiKey.removeClientAgentToken,
          },
        ),
      );
    }
  }

  @override
  Future<Map<String, String>> readMany({
    required String userId,
    required Iterable<String> agentIds,
  }) async {
    final normalizedAgentIds = <String>{
      for (final raw in agentIds)
        if (raw.trim().isNotEmpty) raw.trim(),
    };
    if (normalizedAgentIds.isEmpty) {
      return <String, String>{};
    }

    final generations = {
      for (final agent in normalizedAgentIds) agent: _beginRead(userId, agent),
    };
    try {
      final tokens = await _readTokens(userId, generations);
      // Another GET or PUT may finish while another agent is being hydrated.
      tokens.removeWhere((agent, _) => !generations[agent]!.canReturnToken);
      return tokens;
    } finally {
      generations.values.forEach(_endRead);
    }
  }

  Future<Map<String, String>> _readTokens(
    String userId,
    Map<String, _TokenReadGeneration> generations,
  ) async {
    final localRecords = await _localStore.readManyRecords(
      userId: userId,
      agentIds: generations.keys,
    );
    final now = DateTime.now().toUtc();
    final freshTokens = <String, String>{};
    final staleTokens = <String, String>{};
    for (final entry in localRecords.entries) {
      if (entry.value.isFresh(maxAge: _readManyFreshCacheTtl, now: now)) {
        freshTokens[entry.key] = entry.value.token;
      } else {
        staleTokens[entry.key] = entry.value.token;
      }
    }
    final idsToHydrate = generations.keys
        .where((agentId) => !freshTokens.containsKey(agentId))
        .toList(growable: false);
    if (idsToHydrate.isEmpty) {
      return freshTokens;
    }

    final merged = <String, String>{...freshTokens};
    for (
      var i = 0;
      i < idsToHydrate.length;
      i += _readManyHydrationConcurrency
    ) {
      final end = i + _readManyHydrationConcurrency > idsToHydrate.length
          ? idsToHydrate.length
          : i + _readManyHydrationConcurrency;
      final chunk = idsToHydrate.sublist(i, end);
      final hydratedEntries = await Future.wait(
        chunk.map(
          (agentId) => _fetchTokenForReadManyHydration(
            userId: userId,
            agentId: agentId,
            staleToken: staleTokens[agentId],
            generation: generations[agentId]!,
          ),
        ),
      );
      for (final entry in hydratedEntries) {
        switch (entry.kind) {
          case _ReadManyHydrationKind.token:
          case _ReadManyHydrationKind.preserveStale:
            if (entry.token != null) {
              merged[entry.agentId] = entry.token!;
            }
          case _ReadManyHydrationKind.missing:
            merged.remove(entry.agentId);
        }
      }
    }

    return merged;
  }

  Future<_ReadManyHydrationResult> _fetchTokenForReadManyHydration({
    required String userId,
    required String agentId,
    required String? staleToken,
    required _TokenReadGeneration generation,
  }) async {
    if (generation.obsolete) return _ReadManyHydrationResult.missing(agentId);
    try {
      final response = await _remoteDataSource.fetchClientAgentToken(
        agentId: agentId,
      );
      requireMatchingAgentId(requested: agentId, returned: response.agentId);
      final normalized = _normalize(response.clientToken);
      try {
        await _mirrorRead(generation, userId, agentId, normalized);
      } on Object catch (error, stackTrace) {
        AppLogger.warning(
          'Client token readMany hydration cache sync failed',
          context: <String, Object?>{
            'operation': 'readManyClientAgentTokens',
            'userId': userId,
            'agentId': agentId,
          },
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (normalized == null) {
        return _ReadManyHydrationResult.missing(agentId);
      }
      return _ReadManyHydrationResult.token(agentId, normalized);
    } on Object catch (error, stackTrace) {
      final allowCached = await _canUseCachedToken(
        error,
        generation: generation,
        userId: userId,
        agentId: agentId,
      );
      AppLogger.warning(
        'Client token readMany hydration failed',
        context: <String, Object?>{
          'operation': 'readManyClientAgentTokens',
          'userId': userId,
          'agentId': agentId,
        },
        error: error,
        stackTrace: stackTrace,
      );
      if (allowCached && staleToken != null) {
        return _ReadManyHydrationResult.preserveStale(agentId, staleToken);
      }
      return _ReadManyHydrationResult.missing(agentId);
    }
  }

  Future<bool> _canUseCachedToken(
    Object error, {
    required _TokenReadGeneration generation,
    required String userId,
    required String agentId,
  }) async {
    if (generation.obsolete || error is! DioException) return false;
    final status = error.response?.statusCode;
    if (isDioUnauthorizedOrForbidden(error) || status == 404) {
      try {
        await _mirrorRead(generation, userId, agentId, null);
      } on Object catch (cacheError, stackTrace) {
        // Keep the original authorization failure even if storage is unavailable.
        AppLogger.warning(
          'Could not remove rejected client agent token',
          context: {
            'userId': userId,
            'agentId': agentId,
            'httpStatusCode': status,
          },
          error: cacheError,
          stackTrace: stackTrace,
        );
      }
      return false;
    }
    return isTransientHubDioException(error);
  }

  Future<void> _syncLocalCache({
    required String userId,
    required String agentId,
    required String? token,
  }) async {
    if (token == null) {
      await _localStore.delete(userId: userId, agentId: agentId);
      return;
    }
    await _localStore.write(
      userId: userId,
      agentId: agentId,
      clientToken: token,
    );
  }

  String? _normalize(String? raw) {
    if (raw == null) {
      return null;
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

final class _TokenReads {
  _TokenReads(this.key);
  final String key;
  int readers = 0;
  int issued = 0;
  int accepted = 0;
  int localChangedThrough = 0;
  bool updating = false;
  bool obsolete = false;
}

final class _TokenReadGeneration {
  _TokenReadGeneration(this.reads, this.order);
  final _TokenReads reads;
  final int order;

  bool get obsolete => reads.obsolete || order < reads.accepted;

  // A local-only read overlapping a mutation may have seen the previous
  // value even when it started after the remote request.
  bool get canReturnToken =>
      !obsolete &&
      (order == reads.accepted ||
          (!reads.updating && order > reads.localChangedThrough));
}

enum _ReadManyHydrationKind { token, missing, preserveStale }

class _ReadManyHydrationResult {
  const _ReadManyHydrationResult._({
    required this.agentId,
    required this.kind,
    required this.token,
  });

  const _ReadManyHydrationResult.token(String agentId, String token)
    : this._(
        agentId: agentId,
        kind: _ReadManyHydrationKind.token,
        token: token,
      );

  const _ReadManyHydrationResult.missing(String agentId)
    : this._(
        agentId: agentId,
        kind: _ReadManyHydrationKind.missing,
        token: null,
      );

  const _ReadManyHydrationResult.preserveStale(String agentId, String token)
    : this._(
        agentId: agentId,
        kind: _ReadManyHydrationKind.preserveStale,
        token: token,
      );

  final String agentId;
  final _ReadManyHydrationKind kind;
  final String? token;
}
