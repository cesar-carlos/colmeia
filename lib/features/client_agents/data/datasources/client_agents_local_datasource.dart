import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/cache/app_kv_cache_key_prefixes.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/client_agents/data/models/agent_catalog_record_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_access_requests_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_approved_agent_detail_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_approved_agents_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/online_agents_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/owner_access_requests_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/owner_approved_clients_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/paginated_agent_catalog_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/pending_agent_action_dto.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';
import 'package:colmeia/features/client_agents/domain/entities/pending_agent_action.dart';
import 'package:crypto/crypto.dart';

class ClientAgentsLocalDataSource {
  ClientAgentsLocalDataSource(this._cacheStore);

  final AppCacheStore _cacheStore;
  // Keep failed removals blocked until the store confirms the purge.
  final _pendingPurges = <String>{};

  Future<PaginatedAgentCatalogResponseDto?> readCatalog({
    required String userId,
    required PaginatedQuery query,
    String? search,
  }) async {
    final json = await _readMap(
      _catalogKey(
        userId: userId,
        query: query,
        search: search,
      ),
    );
    if (json == null) {
      return null;
    }
    return PaginatedAgentCatalogResponseDto.fromJson(json);
  }

  Future<void> saveCatalog({
    required String userId,
    required PaginatedQuery query,
    required PaginatedAgentCatalogResponseDto payload,
    String? search,
  }) {
    return _writeMap(
      _catalogKey(
        userId: userId,
        query: query,
        search: search,
      ),
      payload.toJson(),
    );
  }

  Future<AgentCatalogRecordDto?> readCatalogAgentById({
    required String userId,
    required String agentId,
  }) async {
    final json = await _readMap(_catalogAgentKey(userId, agentId));
    if (json == null) {
      return null;
    }
    return AgentCatalogRecordDto.fromJson(json);
  }

  Future<void> saveCatalogAgentById({
    required String userId,
    required String agentId,
    required AgentCatalogRecordDto payload,
  }) {
    return _writeMap(_catalogAgentKey(userId, agentId), payload.toJson());
  }

  Future<ClientApprovedAgentsResponseDto?> readApprovedAgents({
    required String userId,
    required PaginatedQuery query,
    String? search,
    String? status,
  }) async {
    final json = await _readMap(
      _approvedKey(
        userId: userId,
        query: query,
        search: search,
        status: status,
      ),
      pagePrefix: _approvedPrefix(userId),
    );
    if (json == null) {
      return null;
    }
    return ClientApprovedAgentsResponseDto.fromJson(json);
  }

  Future<void> saveApprovedAgents({
    required String userId,
    required PaginatedQuery query,
    required ClientApprovedAgentsResponseDto payload,
    String? search,
    String? status,
  }) {
    return _writeMap(
      _approvedKey(
        userId: userId,
        query: query,
        search: search,
        status: status,
      ),
      payload.toJson(),
      pagePrefix: _approvedPrefix(userId),
    );
  }

  Future<ClientApprovedAgentDetailResponseDto?> readApprovedAgentDetail({
    required String userId,
    required String agentId,
  }) async {
    final json = await _readMap(_detailKey(userId, agentId));
    if (json == null) {
      return null;
    }
    return ClientApprovedAgentDetailResponseDto.fromJson(json);
  }

  Future<void> saveApprovedAgentDetail({
    required String userId,
    required String agentId,
    required ClientApprovedAgentDetailResponseDto payload,
  }) {
    return _writeMap(_detailKey(userId, agentId), payload.toJson());
  }

  Future<void> clearApprovedAgentDetail({
    required String userId,
    required String agentId,
  }) {
    return _purgeAccess(_detailKey(userId, agentId));
  }

  static final RegExp _pageWindow = RegExp(r'\d+_s\d+_q');

  Future<void> clearApprovedAgentPages({required String userId}) {
    return _purgeAccess(_approvedPrefix(userId), pages: true);
  }

  Future<void> clearOwnerApprovedClients({
    required String userId,
    required String agentId,
  }) {
    return _purgeAccess(_ownerApprovedClientsKey(userId, agentId));
  }

  Future<void> _purgeAccess(String key, {bool pages = false}) async {
    _pendingPurges.add(key);
    if (pages) {
      // A different user id can itself start with "<userId>_p".
      await _cacheStore.purgeMatching(
        key,
        predicate: (candidate) =>
            _pageWindow.matchAsPrefix(candidate, key.length) != null,
      );
    } else {
      await _cacheStore.purgeKey(key);
    }
    _pendingPurges.remove(key);
  }

  Future<ClientAccessRequestsResponseDto?> readAccessRequests({
    required String userId,
    required PaginatedQuery query,
    String? search,
    String? status,
  }) async {
    final json = await _readMap(
      _requestsKey(
        userId: userId,
        query: query,
        search: search,
        status: status,
      ),
    );
    if (json == null) {
      return null;
    }
    return ClientAccessRequestsResponseDto.fromJson(json);
  }

  Future<void> saveAccessRequests({
    required String userId,
    required PaginatedQuery query,
    required ClientAccessRequestsResponseDto payload,
    String? search,
    String? status,
  }) {
    return _writeMap(
      _requestsKey(
        userId: userId,
        query: query,
        search: search,
        status: status,
      ),
      payload.toJson(),
    );
  }

  Future<ClientApprovedAgentsResponseDto?> readManagedAgents({
    required String userId,
  }) async {
    final json = await _readMap(_managedAgentsKey(userId));
    if (json == null) {
      return null;
    }
    return ClientApprovedAgentsResponseDto.fromJson(json);
  }

  Future<void> saveManagedAgents({
    required String userId,
    required ClientApprovedAgentsResponseDto payload,
  }) {
    return _writeMap(_managedAgentsKey(userId), payload.toJson());
  }

  Future<OwnerAccessRequestsResponseDto?> readOwnerAccessRequests({
    required String userId,
  }) async {
    final json = await _readMap(_ownerAccessRequestsKey(userId));
    if (json == null) {
      return null;
    }
    return OwnerAccessRequestsResponseDto.fromJson(json);
  }

  Future<void> saveOwnerAccessRequests({
    required String userId,
    required OwnerAccessRequestsResponseDto payload,
  }) {
    return _writeMap(_ownerAccessRequestsKey(userId), payload.toJson());
  }

  Future<OwnerApprovedClientsResponseDto?> readOwnerApprovedClients({
    required String userId,
    required String agentId,
  }) async {
    final json = await _readMap(_ownerApprovedClientsKey(userId, agentId));
    if (json == null) {
      return null;
    }
    return OwnerApprovedClientsResponseDto.fromJson(json);
  }

  Future<void> saveOwnerApprovedClients({
    required String userId,
    required String agentId,
    required OwnerApprovedClientsResponseDto payload,
  }) {
    return _writeMap(
      _ownerApprovedClientsKey(userId, agentId),
      payload.toJson(),
    );
  }

  Future<OnlineAgentsResponseDto?> readOnlineAgents({
    required String userId,
    Duration? maxAge,
  }) async {
    final json = await _readMap(_onlineKey(userId));
    if (json == null) {
      return null;
    }
    final payload = json['payload'];
    if (payload is! Map<String, dynamic>) {
      return null;
    }
    if (maxAge == null) return OnlineAgentsResponseDto.fromJson(payload);

    final now = DateTime.now();
    bool isFresh(DateTime? stamp) {
      if (stamp == null) return false;
      final age = now.difference(stamp);
      return !age.isNegative && age < maxAge;
    }

    // The envelope dates the latest page, including an explicit empty list.
    // Only an agent's own observation can establish its current presence.
    final savedAt = json['savedAt'];
    if (savedAt is! String || !isFresh(DateTime.tryParse(savedAt))) return null;
    final snapshot = OnlineAgentsResponseDto.fromJson(payload);
    if (snapshot.malformedAgentRowCount != 0 ||
        snapshot.count != snapshot.agents.length) {
      return null;
    }
    final fresh = snapshot.agents
        .where((agent) => isFresh(agent.lastSeenAt))
        .toList(growable: false);
    if (fresh.length == snapshot.agents.length) return snapshot;
    // Filtering must not make a malformed or duplicated list look complete.
    if (fresh.isEmpty ||
        snapshot.agents.map((agent) => agent.agentId).toSet().length !=
            snapshot.count) {
      return null;
    }
    return OnlineAgentsResponseDto(agents: fresh, count: fresh.length);
  }

  Future<void> saveOnlineAgents({
    required String userId,
    required OnlineAgentsResponseDto payload,
  }) {
    return _writeMap(_onlineKey(userId), <String, Object?>{
      'savedAt': DateTime.now().toIso8601String(),
      'payload': payload.toJson(),
    });
  }

  Future<List<PendingAgentAction>> readPendingActions({
    required String userId,
  }) async {
    try {
      final raw = await _readPendingValue(_pendingActionsKey(userId));
      if (raw == null) return const [];
      final json = jsonDecode(raw);
      if (json is! Map<String, dynamic> || json['items'] is! List) {
        throw const FormatException('Invalid pending actions payload');
      }
      final items = json['items'] as List<dynamic>;
      final ids = <String>{};
      final agentIds = <String>{};
      return items
          .map((item) {
            final action = PendingAgentActionDto.fromJson(
              item as Map<String, dynamic>,
            ).toEntity();
            if (action.id.trim().isEmpty ||
                action.agentId.trim().isEmpty ||
                !ids.add(action.id) ||
                !agentIds.add(action.agentId)) {
              throw const FormatException('Invalid pending action identity');
            }
            return action;
          })
          .toList(growable: false);
    } on Object catch (error, stackTrace) {
      throw StorageFailure(
        message: 'Unable to read the pending agent action queue',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<String?> _readPendingValue(String key) {
    final store = _cacheStore;
    return store is CheckedAppCacheStore
        ? store.getStringOrThrow(key)
        : store.getString(key);
  }

  Future<void> savePendingActions({
    required String userId,
    required List<PendingAgentAction> actions,
  }) async {
    final key = _pendingActionsKey(userId);
    try {
      final encoded = jsonEncode({
        'items': [
          for (final action in actions)
            PendingAgentActionDto.fromEntity(action).toJson(),
        ],
      });
      final store = _cacheStore;
      if (store is CheckedAppCacheStore) {
        await store.putStringOrThrow(key: key, value: encoded);
      } else {
        await store.putString(key: key, value: encoded);
      }
      if (await _readPendingValue(key) != encoded) {
        throw StateError('Pending action write could not be verified');
      }
    } on Object catch (error, stackTrace) {
      throw StorageFailure(
        message: 'Unable to persist the pending agent action queue',
        cause: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<Map<String, dynamic>?> _readMap(
    String key, {
    String? pagePrefix,
  }) async {
    if (_pendingPurges.contains(pagePrefix ?? key)) {
      await _purgeAccess(pagePrefix ?? key, pages: pagePrefix != null);
    }
    final raw = await _cacheStore.getString(key);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        AppLogger.warning(
          'Client agents cache value is not a JSON object',
          context: _readMapLogContext(key),
        );
        return null;
      }
      return decoded;
    } on FormatException catch (error, stackTrace) {
      AppLogger.warning(
        'Client agents cache JSON decode failed; treating as miss',
        context: _readMapLogContext(key),
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    } on Object catch (error, stackTrace) {
      AppLogger.warning(
        'Client agents cache read failed',
        context: _readMapLogContext(key),
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> _writeMap(
    String key,
    Map<String, Object?> data, {
    String? pagePrefix,
  }) async {
    if (_pendingPurges.contains(pagePrefix ?? key)) {
      await _purgeAccess(pagePrefix ?? key, pages: pagePrefix != null);
    }
    return _cacheStore.putString(
      key: key,
      value: jsonEncode(data),
    );
  }

  String _catalogKey({
    required String userId,
    required PaginatedQuery query,
    String? search,
  }) {
    final normalizedSearch = _normalizeOptionalSegment(search);
    return '${AppKvCacheKeyPrefixes.clientAgentsCatalog}'
        '${userId}_p${query.page}_s${query.pageSize}_q$normalizedSearch';
  }

  String _approvedPrefix(String userId) =>
      '${AppKvCacheKeyPrefixes.clientAgentsApproved}${userId}_p';

  String _approvedKey({
    required String userId,
    required PaginatedQuery query,
    String? search,
    String? status,
  }) {
    final normalizedSearch = _normalizeOptionalSegment(search);
    final normalizedStatus = _normalizeOptionalSegment(status);
    return '${_approvedPrefix(userId)}${query.page}_s${query.pageSize}_q$normalizedSearch'
        '_st$normalizedStatus';
  }

  String _requestsKey({
    required String userId,
    required PaginatedQuery query,
    String? search,
    String? status,
  }) {
    final normalizedSearch = _normalizeOptionalSegment(search);
    final normalizedStatus = _normalizeOptionalSegment(status);
    return '${AppKvCacheKeyPrefixes.clientAgentsRequests}'
        '${userId}_p${query.page}_s${query.pageSize}_q$normalizedSearch'
        '_st$normalizedStatus';
  }

  String _catalogAgentKey(String userId, String agentId) {
    return '${AppKvCacheKeyPrefixes.clientAgentsCatalogAgent}'
        '${userId}_$agentId';
  }

  String _detailKey(String userId, String agentId) {
    return '${AppKvCacheKeyPrefixes.clientAgentsDetail}${userId}_$agentId';
  }

  String _pendingActionsKey(String userId) {
    return '${AppKvCacheKeyPrefixes.clientAgentsPendingActions}$userId';
  }

  String _onlineKey(String userId) {
    return '${AppKvCacheKeyPrefixes.clientAgentsOnline}$userId';
  }

  String _managedAgentsKey(String userId) {
    return '${AppKvCacheKeyPrefixes.clientAgentsManaged}$userId';
  }

  String _ownerAccessRequestsKey(String userId) {
    return '${AppKvCacheKeyPrefixes.clientAgentsOwnerRequests}$userId';
  }

  String _ownerApprovedClientsKey(String userId, String agentId) {
    return '${AppKvCacheKeyPrefixes.clientAgentsOwnerApprovedClients}'
        '${userId}_$agentId';
  }

  String _normalizeOptionalSegment(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return 'all';
    }
    final lower = trimmed.toLowerCase();
    final slug = lower.replaceAll(RegExp('[^a-z0-9]+'), '_');
    final digest = sha1.convert(utf8.encode(trimmed));
    return '${slug}_h$digest';
  }

  Map<String, Object?> _readMapLogContext(String key) {
    return <String, Object?>{
      'operation': 'readClientAgentsCache',
      'cacheKeyLength': key.length,
      'cacheKeyHash': key.hashCode,
    };
  }
}
