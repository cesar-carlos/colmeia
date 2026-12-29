import 'dart:async';

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/orchestration/agent_query_target_resolver.dart';
import 'package:colmeia/features/agent_queries/data/orchestration/in_memory_agent_query_target_resolution_cache.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_catalog_status.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agent.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_result.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:colmeia/features/client_agents/domain/repositories/client_agents_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _MockClientAgentsRepository extends Mock
    implements ClientAgentsRepository {}

class _MockAgentClientTokenReader extends Mock
    implements AgentClientTokenReader {}

void main() {
  late _MockClientAgentsRepository agentsRepository;
  late _MockAgentClientTokenReader tokenStore;
  late AgentQueryTargetResolverImpl resolver;
  late InMemoryAgentQueryTargetResolutionCache resolutionCache;

  setUpAll(() {
    registerFallbackValue(const PaginatedQuery(pageSize: 1));
    registerFallbackValue(false);
  });

  setUp(() {
    agentsRepository = _MockClientAgentsRepository();
    tokenStore = _MockAgentClientTokenReader();
    resolutionCache = InMemoryAgentQueryTargetResolutionCache();
    resolver = AgentQueryTargetResolverImpl(
      clientAgentsRepository: agentsRepository,
      clientTokenReader: tokenStore,
      resolutionCache: resolutionCache,
    );
    when(
      () => tokenStore.readMany(
        userId: any(named: 'userId'),
        agentIds: any(named: 'agentIds'),
      ),
    ).thenAnswer((_) async => <String, String>{});
    when(
      () => agentsRepository.loadOnlineAgentIds(
        userId: any(named: 'userId'),
      ),
    ).thenAnswer((_) async => null);
  });

  group('approved agent pagination', () {
    const user = 'user-1';
    final requests = <PaginatedQuery>[];
    void pages(PaginatedResult<ClientAgent> Function(int page) response) {
      requests.clear();
      when(
        () => agentsRepository.loadApprovedAgents(
          userId: user,
          query: any(named: 'query'),
          includeOnlineStatus: false,
        ),
      ).thenAnswer((invocation) async {
        final query = invocation.namedArguments[#query] as PaginatedQuery;
        requests.add(query);
        return Success(response(query.page));
      });
    }

    PaginatedResult<ClientAgent> batch(
      int page,
      List<String> ids, {
      int total = 3,
      int pageSize = 2,
      bool truncated = false,
    }) => PaginatedResult(
      items: ids.map(_agent).toList(),
      count: ids.length,
      total: total,
      page: page,
      pageSize: pageSize,
      isResultTruncated: truncated,
    );

    test('shares a 50-agent catalog and reads only the union of approved selections', () async {
      pages(
        (page) => batch(
          page,
          List.generate(50, (i) => 'id-$i'),
          total: 50,
          pageSize: 50,
        ),
      );
      final reads = <List<String>>[];
      when(
        () => tokenStore.readMany(
          userId: user,
          agentIds: any(named: 'agentIds'),
        ),
      ).thenAnswer((invocation) async {
        final ids = (invocation.namedArguments[#agentIds] as Iterable<String>)
            .toList();
        reads.add(ids);
        return {for (final id in ids) id: 'token-$id'};
      });
      final results = await Future.wait([
        resolver.resolve(userId: user, selectedAgentIds: {' id-3 ', 'unknown'}),
        resolver.resolve(userId: user, selectedAgentIds: {'id-9'}),
        resolver.resolve(userId: user, selectedAgentIds: {'id-3'}),
      ]);
      expect(requests, hasLength(1));
      expect(reads, [
        ['id-3', 'id-9'],
      ]);
      verify(() => agentsRepository.loadOnlineAgentIds(userId: user)).called(1);
      expect(
        results.map(
          (r) => r.getOrThrow().consideredApprovedTargets.single.clientToken,
        ),
        ['token-id-3', 'token-id-9', 'token-id-3'],
      );
      expect(resolutionCache.read(userId: user), isNull);
      final all = (await resolver.resolve(userId: user)).getOrThrow();
      expect(all.consideredApprovedAgentCount, 50);
      expect(all.missingClientTokenTargets, isEmpty);
      expect(requests, hasLength(1));
    });

    test(
      'shares pending tokens and fetches only new ids when a selection expands',
      () async {
        pages((page) => batch(page, ['a', 'b', 'c'], pageSize: 3));
        final firstRead = Completer<void>();
        final secondRead = Completer<void>();
        final release = Completer<void>();
        final reads = <List<String>>[];
        when(
          () => tokenStore.readMany(
            userId: user,
            agentIds: any(named: 'agentIds'),
          ),
        ).thenAnswer((invocation) async {
          final ids = (invocation.namedArguments[#agentIds] as Iterable<String>)
              .toList();
          reads.add(ids);
          if (reads.length == 1) {
            firstRead.complete();
            await release.future;
          } else {
            secondRead.complete();
          }
          return {for (final id in ids) id: 'token-$id'};
        });
        final first = resolver.resolve(userId: user, selectedAgentIds: {'a'});
        await firstRead.future;
        final expanded = resolver.resolve(
          userId: user,
          selectedAgentIds: {'a', 'b'},
        );
        await secondRead.future;
        final independent = await resolver.resolve(
          userId: user,
          selectedAgentIds: {'b'},
        );
        expect(
          independent.getOrThrow().consideredApprovedTargets.single.clientToken,
          'token-b',
        );
        release.complete();
        expect(
          (await first).getOrThrow().consideredApprovedTargets.single.agentId,
          'a',
        );
        expect(
          (await expanded).getOrThrow().consideredApprovedTargets.map(
            (t) => t.clientToken,
          ),
          ['token-a', 'token-b'],
        );
        expect(reads, [
          ['a'],
          ['b'],
        ]);
        expect(requests, hasLength(1));
      },
    );

    test('concurrent users never share a catalog or tokens', () async {
      when(
        () => agentsRepository.loadApprovedAgents(
          userId: any(named: 'userId'),
          query: any(named: 'query'),
          includeOnlineStatus: false,
        ),
      ).thenAnswer((_) async => Success(batch(1, ['a'], total: 1)));
      when(
        () => tokenStore.readMany(
          userId: any(named: 'userId'),
          agentIds: any(named: 'agentIds'),
        ),
      ).thenAnswer(
        (invocation) async => {
          'a': 'token-${invocation.namedArguments[#userId]}',
        },
      );
      final results = await Future.wait([
        for (final id in ['first', 'second'])
          resolver.resolve(userId: id, selectedAgentIds: {'a'}),
      ]);
      expect(
        results.map(
          (r) => r.getOrThrow().consideredApprovedTargets.single.clientToken,
        ),
        ['token-first', 'token-second'],
      );
      verify(
        () => agentsRepository.loadApprovedAgents(
          userId: any(named: 'userId'),
          query: any(named: 'query'),
          includeOnlineStatus: false,
        ),
      ).called(2);
    });

    test(
      'invalidation starts a new lookup while the previous tokens are pending',
      () async {
        pages((page) => batch(page, ['a'], total: 1));
        final started = Completer<void>();
        final release = Completer<void>();
        when(
          () => tokenStore.readMany(
            userId: user,
            agentIds: any(named: 'agentIds'),
          ),
        ).thenAnswer((_) async {
          if (started.isCompleted) return {'a': 'new'};
          started.complete();
          await release.future;
          return {'a': 'old'};
        });
        final old = resolver.resolve(userId: user);
        await started.future;
        resolutionCache.clearAll();
        final current = resolver.resolve(userId: user);
        release.complete();
        expect((await old).exceptionOrNull(), isA<OperationCancelledFailure>());
        expect(
          (await current)
              .getOrThrow()
              .consideredApprovedTargets
              .single
              .clientToken,
          'new',
        );
        expect(requests, hasLength(2));
        expect(
          resolutionCache
              .read(userId: user)!
              .consideredApprovedTargets
              .single
              .clientToken,
          'new',
        );
      },
    );

    test(
      'catalog expires even when other selections were resolved later',
      () async {
        var now = DateTime.utc(2026);
        resolutionCache = InMemoryAgentQueryTargetResolutionCache(
          now: () => now,
          ttl: () => const Duration(seconds: 5),
        );
        resolver = AgentQueryTargetResolverImpl(
          clientAgentsRepository: agentsRepository,
          clientTokenReader: tokenStore,
          resolutionCache: resolutionCache,
        );
        pages((page) => batch(page, ['a', 'b'], total: 2));
        await resolver.resolve(userId: user, selectedAgentIds: {'a'});
        now = now.add(const Duration(seconds: 4));
        await resolver.resolve(userId: user, selectedAgentIds: {'b'});
        expect(requests, hasLength(1));
        now = now.add(const Duration(seconds: 1));
        await resolver.resolve(userId: user, selectedAgentIds: {'b'});
        expect(requests, hasLength(2));
      },
    );

    test(
      'should resolve all 50 agents when the server limits pages to 20',
      () async {
        pages(
          (page) => batch(
            page,
            List.generate(
              page == 3 ? 10 : 20,
              (i) => 'id-${(page - 1) * 20 + i}',
            ),
            total: 50,
            pageSize: 20,
          ),
        );
        final result = await resolver.resolve(
          userId: user,
          selectedAgentIds: {'id-49'},
        );
        expect(
          result.getOrThrow().consideredApprovedTargets.single.agentId,
          'id-49',
        );
        expect(requests.map((q) => q.page), [1, 2, 3]);
        expect(requests.map((q) => q.pageSize), [50, 20, 20]);
        final all = await resolver.resolve(userId: user);
        expect(all.getOrThrow().consideredApprovedAgentCount, 50);
        expect(requests, hasLength(3));
      },
    );

    test('should count only distinct IDs across overlapping pages', () async {
      pages(
        (page) => batch(page, switch (page) {
          1 => ['b', 'a'],
          2 => ['b', 'c'],
          _ => ['d'],
        }, total: 4),
      );
      final result = await resolver.resolve(userId: user);
      final ids = result.getOrThrow().consideredApprovedTargets.map(
        (target) => target.agentId,
      );
      expect(ids, ['a', 'b', 'c', 'd']);
      expect(requests, hasLength(3));
      final tokenIds =
          verify(
                () => tokenStore.readMany(
                  userId: user,
                  agentIds: captureAny(named: 'agentIds'),
                ),
              ).captured.single
              as Iterable<String>;
      expect(tokenIds, ['a', 'b', 'c', 'd']);
    });

    test(
      'should use the effective page size when the total is unknown',
      () async {
        pages((page) => batch(page, page == 1 ? ['a', 'b'] : ['c'], total: 0));
        final result = await resolver.resolve(userId: user);
        expect(result.getOrThrow().consideredApprovedAgentCount, 3);
        expect(requests, hasLength(2));
      },
    );

    for (final reason in [
      'no progress',
      'empty',
      'truncated',
      'wrong page',
      'changed total',
      'blank id',
      'mixed blank id',
      'overflow',
    ]) {
      test(
        'should reject incomplete catalogs before hydration when $reason',
        () async {
          pages((page) {
            if (page == 1) return batch(1, ['a', 'b']);
            return switch (reason) {
              'no progress' => batch(page, ['b', 'a']),
              'empty' => batch(page, []),
              'truncated' => batch(page, ['c'], truncated: true),
              'wrong page' => batch(1, ['c']),
              'changed total' => batch(page, ['c'], total: 2),
              'blank id' => batch(page, [' ']),
              'mixed blank id' => batch(page, ['c', ' ']),
              _ => batch(page, ['c', 'd']),
            };
          });
          final result = await resolver.resolve(userId: user);
          expect(result.isError(), isTrue);
          expect(requests, hasLength(2));
          expect(resolutionCache.read(userId: user), isNull);
          verifyNever(
            () => tokenStore.readMany(
              userId: user,
              agentIds: any(named: 'agentIds'),
            ),
          );
          verifyNever(() => agentsRepository.loadOnlineAgentIds(userId: user));
        },
      );
    }

    test(
      'should fail at the safety cap without caching a partial catalog',
      () async {
        pages((page) => batch(page, ['id-$page'], total: 401, pageSize: 1));
        final result = await resolver.resolve(userId: user);
        expect(result.isError(), isTrue);
        expect(requests, hasLength(400));
        expect(resolutionCache.read(userId: user), isNull);
      },
    );

    test(
      'should retry after an empty catalog instead of caching it as success',
      () async {
        pages(
          (page) => requests.length == 1
              ? batch(page, [], total: 0)
              : batch(page, ['a'], total: 1),
        );
        expect(
          (await resolver.resolve(userId: user)).exceptionOrNull(),
          isA<ValidationFailure>(),
        );
        final retry = await resolver.resolve(userId: user);
        expect(retry.getOrThrow().consideredApprovedAgentCount, 1);
        expect(requests, hasLength(2));
      },
    );
  });

  for (final invalidation in ['resolver', 'cache', 'clearAll', 'other']) {
    test(
      'in-flight token resolution respects invalidation via $invalidation',
      () async {
        when(
          () => agentsRepository.loadApprovedAgents(
            userId: any(named: 'userId'),
            query: any(named: 'query'),
            includeOnlineStatus: any(named: 'includeOnlineStatus'),
          ),
        ).thenAnswer(
          (_) async => Success(
            PaginatedResult<ClientAgent>(
              items: [_agent('agent-a')],
              count: 1,
              total: 1,
              page: 1,
              pageSize: 50,
            ),
          ),
        );
        final tokens = Completer<Map<String, String>>();
        final started = Completer<void>();
        when(
          () => tokenStore.readMany(
            userId: any(named: 'userId'),
            agentIds: any(named: 'agentIds'),
          ),
        ).thenAnswer((_) {
          if (!started.isCompleted) started.complete();
          return tokens.future;
        });
        final pending = resolver.resolve(userId: 'user-1');
        await started.future;
        switch (invalidation) {
          case 'resolver':
            resolver.invalidate(userId: 'user-1');
          case 'cache':
            resolutionCache.invalidate(userId: 'user-1');
          case 'clearAll':
            resolutionCache.clearAll();
          case 'other':
            resolutionCache.invalidate(userId: 'other');
        }
        tokens.complete({'agent-a': 'token-a'});
        final result = await pending;
        if (invalidation != 'other') {
          expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
          expect(resolutionCache.read(userId: 'user-1'), isNull);
          expect(
            (await resolver.resolve(userId: 'user-1')).isSuccess(),
            isTrue,
          );
          expect(resolutionCache.read(userId: 'user-1'), isNotNull);
        } else {
          expect(result.isSuccess(), isTrue);
          expect(resolutionCache.read(userId: 'user-1'), isNotNull);
        }
      },
    );
  }

  test(
    'publishes resolved presence instead of contradictory cached ids',
    () async {
      when(
        () => agentsRepository.loadApprovedAgents(
          userId: any(named: 'userId'),
          query: any(named: 'query'),
          includeOnlineStatus: any(named: 'includeOnlineStatus'),
        ),
      ).thenAnswer(
        (_) async => Success<PaginatedResult<ClientAgent>, AppFailure>(
          PaginatedResult<ClientAgent>(
            items: [
              _agent('online'),
              _agent(
                'offline',
                connectionStatus: AgentConnectionStatus.offline,
              ),
            ],
            count: 2,
            total: 2,
            page: 1,
            pageSize: 50,
          ),
        ),
      );
      when(() => agentsRepository.loadOnlineAgentIds(userId: 'user-1'))
          .thenAnswer((_) async => {'offline'});
      when(
        () => tokenStore.readMany(
          userId: any(named: 'userId'),
          agentIds: any(named: 'agentIds'),
        ),
      ).thenAnswer((_) async => {'online': 'token-a', 'offline': 'token-b'});

      final resolution = (await resolver.resolve(userId: 'user-1'))
          .getOrThrow();
      expect(resolution.hubPresenceOnlineAgentIdsSnapshot, {'online'});
      expect(
        resolution.skippedDueToHubPresenceTargets.map(
          (target) => target.agentId,
        ),
        ['offline'],
      );
      expect(resolution.sqlEligibleConsideredTargetCount, 1);

      final selected = (await resolver.resolve(
        userId: 'user-1',
        selectedAgentIds: {'offline'},
      )).getOrThrow();
      expect(selected.hubPresenceOnlineAgentIdsSnapshot, {'online'});
      final cached = (await resolver.resolve(userId: 'user-1')).getOrThrow();
      expect(cached.hubPresenceOnlineAgentIdsSnapshot, {'online'});
    },
  );

  test('should fail when no approved agents exist', () async {
    when(
      () => agentsRepository.loadApprovedAgents(
        userId: any(named: 'userId'),
        query: any(named: 'query'),
        search: any(named: 'search'),
        status: any(named: 'status'),
        includeOnlineStatus: any(named: 'includeOnlineStatus'),
        refresh: any(named: 'refresh'),
      ),
    ).thenAnswer(
      (_) async => const Success<PaginatedResult<ClientAgent>, AppFailure>(
        PaginatedResult<ClientAgent>(
          items: <ClientAgent>[],
          count: 0,
          total: 0,
          page: 1,
          pageSize: 50,
        ),
      ),
    );

    final result = await resolver.resolve(userId: 'user-1');

    check(result.isError()).isTrue();
    check(result.exceptionOrNull()).isA<ValidationFailure>();
  });

  test(
    'should return success with no targets when selection matches none',
    () async {
      when(
        () => agentsRepository.loadApprovedAgents(
          userId: any(named: 'userId'),
          query: any(named: 'query'),
          search: any(named: 'search'),
          status: any(named: 'status'),
          includeOnlineStatus: any(named: 'includeOnlineStatus'),
          refresh: any(named: 'refresh'),
        ),
      ).thenAnswer(
        (_) async => Success<PaginatedResult<ClientAgent>, AppFailure>(
          PaginatedResult<ClientAgent>(
            items: <ClientAgent>[_agent('agent-a')],
            count: 1,
            total: 1,
            page: 1,
            pageSize: 50,
          ),
        ),
      );

      final result = await resolver.resolve(
        userId: 'user-1',
        selectedAgentIds: {'agent-missing'},
      );

      check(result.isSuccess()).isTrue();
      final resolution = result.getOrThrow();
      check(resolution.consideredApprovedTargets).isEmpty();
      check(resolution.consideredApprovedAgentCount).equals(0);
      verifyZeroInteractions(tokenStore);
    },
  );

  test(
    'should return success with no targets when selection is explicitly empty',
    () async {
      final result = await resolver.resolve(
        userId: 'user-1',
        selectedAgentIds: <String>{},
      );

      check(result.isSuccess()).isTrue();
      final resolution = result.getOrThrow();
      check(resolution.consideredApprovedTargets).isEmpty();
      check(resolution.consideredApprovedAgentCount).equals(0);
      check(resolution.selectedAgentIds).isNotNull();
      check(resolution.selectedAgentIds!.isEmpty).isTrue();
      verifyNever(
        () => agentsRepository.loadApprovedAgents(
          userId: any(named: 'userId'),
          query: any(named: 'query'),
          search: any(named: 'search'),
          status: any(named: 'status'),
          includeOnlineStatus: any(named: 'includeOnlineStatus'),
          refresh: any(named: 'refresh'),
        ),
      );
    },
  );

  test('should sort agents and split missing client token targets', () async {
    when(
      () => agentsRepository.loadApprovedAgents(
        userId: any(named: 'userId'),
        query: any(named: 'query'),
        search: any(named: 'search'),
        status: any(named: 'status'),
        includeOnlineStatus: any(named: 'includeOnlineStatus'),
        refresh: any(named: 'refresh'),
      ),
    ).thenAnswer(
      (_) async => Success<PaginatedResult<ClientAgent>, AppFailure>(
        PaginatedResult<ClientAgent>(
          items: <ClientAgent>[
            _agent('agent-b', name: 'Agente B'),
            _agent('agent-a', name: 'Agente A'),
          ],
          count: 2,
          total: 2,
          page: 1,
          pageSize: 50,
        ),
      ),
    );
    when(
      () => tokenStore.readMany(
        userId: any(named: 'userId'),
        agentIds: any(named: 'agentIds'),
      ),
    ).thenAnswer(
      (_) async => <String, String>{'agent-b': 'token-b'},
    );

    final result = await resolver.resolve(userId: 'user-1');

    check(result.isSuccess()).isTrue();
    final resolution = result.getOrThrow();
    check(
      resolution.consideredApprovedTargets.map((target) => target.agentId),
    ).deepEquals(const <String>['agent-a', 'agent-b']);
    check(
      resolution.missingClientTokenTargets.map((target) => target.agentId),
    ).deepEquals(const <String>['agent-a']);
    check(resolution.consideredApprovedTargets.first.displayName).equals(
      'Agente A',
    );
  });

  test(
    'should reuse recent all-target resolution for selected calls',
    () async {
      var current = DateTime.utc(2026, 5, 14, 10);
      final cache = InMemoryAgentQueryTargetResolutionCache(now: () => current);
      resolver = AgentQueryTargetResolverImpl(
        clientAgentsRepository: agentsRepository,
        clientTokenReader: tokenStore,
        resolutionCache: cache,
      );
      when(
        () => agentsRepository.loadApprovedAgents(
          userId: any(named: 'userId'),
          query: any(named: 'query'),
          search: any(named: 'search'),
          status: any(named: 'status'),
          includeOnlineStatus: any(named: 'includeOnlineStatus'),
          refresh: any(named: 'refresh'),
        ),
      ).thenAnswer(
        (_) async => Success<PaginatedResult<ClientAgent>, AppFailure>(
          PaginatedResult<ClientAgent>(
            items: <ClientAgent>[_agent('agent-a'), _agent('agent-b')],
            count: 2,
            total: 2,
            page: 1,
            pageSize: 50,
          ),
        ),
      );
      when(
        () => tokenStore.readMany(
          userId: any(named: 'userId'),
          agentIds: any(named: 'agentIds'),
        ),
      ).thenAnswer(
        (_) async => <String, String>{
          'agent-a': 'token-a',
          'agent-b': 'token-b',
        },
      );

      final allResult = await resolver.resolve(userId: 'user-1');
      current = current.add(const Duration(seconds: 2));
      final selectedResult = await resolver.resolve(
        userId: 'user-1',
        selectedAgentIds: <String>{'agent-a'},
      );

      check(allResult.isSuccess()).isTrue();
      check(selectedResult.isSuccess()).isTrue();
      check(
        selectedResult.getOrThrow().consideredApprovedTargets.map(
          (target) => target.agentId,
        ),
      ).deepEquals(const <String>['agent-a']);
      verify(
        () => agentsRepository.loadApprovedAgents(
          userId: 'user-1',
          query: any(named: 'query'),
          search: any(named: 'search'),
          status: any(named: 'status'),
          includeOnlineStatus: false,
          refresh: any(named: 'refresh'),
        ),
      ).called(1);
      verify(
        () => tokenStore.readMany(
          userId: 'user-1',
          agentIds: any(named: 'agentIds'),
        ),
      ).called(1);
    },
  );

  test('invalidate clears cached resolution for the user', () async {
    var current = DateTime.utc(2026, 5, 14, 10);
    final cache = InMemoryAgentQueryTargetResolutionCache(now: () => current);
    resolver = AgentQueryTargetResolverImpl(
      clientAgentsRepository: agentsRepository,
      clientTokenReader: tokenStore,
      resolutionCache: cache,
    );
    when(
      () => agentsRepository.loadApprovedAgents(
        userId: any(named: 'userId'),
        query: any(named: 'query'),
        search: any(named: 'search'),
        status: any(named: 'status'),
        includeOnlineStatus: any(named: 'includeOnlineStatus'),
        refresh: any(named: 'refresh'),
      ),
    ).thenAnswer(
      (_) async => Success<PaginatedResult<ClientAgent>, AppFailure>(
        PaginatedResult<ClientAgent>(
          items: <ClientAgent>[_agent('agent-a')],
          count: 1,
          total: 1,
          page: 1,
          pageSize: 50,
        ),
      ),
    );
    when(
      () => tokenStore.readMany(
        userId: any(named: 'userId'),
        agentIds: any(named: 'agentIds'),
      ),
    ).thenAnswer((_) async => <String, String>{'agent-a': 'token-a'});

    final first = await resolver.resolve(userId: 'user-1');
    resolver.invalidate(userId: 'user-1');
    current = current.add(const Duration(seconds: 2));
    final second = await resolver.resolve(userId: 'user-1');

    check(first.isSuccess()).isTrue();
    check(second.isSuccess()).isTrue();
    verify(
      () => agentsRepository.loadApprovedAgents(
        userId: 'user-1',
        query: any(named: 'query'),
        search: any(named: 'search'),
        status: any(named: 'status'),
        includeOnlineStatus: false,
        refresh: any(named: 'refresh'),
      ),
    ).called(2);
  });

  test('should load approved agents with online status disabled', () async {
    when(
      () => agentsRepository.loadApprovedAgents(
        userId: any(named: 'userId'),
        query: any(named: 'query'),
        search: any(named: 'search'),
        status: any(named: 'status'),
        includeOnlineStatus: any(named: 'includeOnlineStatus'),
        refresh: any(named: 'refresh'),
      ),
    ).thenAnswer(
      (_) async => Success<PaginatedResult<ClientAgent>, AppFailure>(
        PaginatedResult<ClientAgent>(
          items: <ClientAgent>[_agent('agent-a')],
          count: 1,
          total: 1,
          page: 1,
          pageSize: 50,
        ),
      ),
    );

    await resolver.resolve(userId: 'user-1');

    verify(
      () => agentsRepository.loadApprovedAgents(
        userId: 'user-1',
        query: any(named: 'query'),
        search: any(named: 'search'),
        status: any(named: 'status'),
        includeOnlineStatus: false,
      ),
    ).called(1);
    verify(
      () => agentsRepository.loadOnlineAgentIds(userId: 'user-1'),
    ).called(1);
  });

  test(
    'marks token-ready agents offline when presence snapshot exists and '
    'agent is not in online set',
    () async {
      when(
        () => agentsRepository.loadApprovedAgents(
          userId: any(named: 'userId'),
          query: any(named: 'query'),
          search: any(named: 'search'),
          status: any(named: 'status'),
          includeOnlineStatus: any(named: 'includeOnlineStatus'),
          refresh: any(named: 'refresh'),
        ),
      ).thenAnswer(
        (_) async => Success<PaginatedResult<ClientAgent>, AppFailure>(
          PaginatedResult<ClientAgent>(
            items: <ClientAgent>[
              _agent(
                'agent-x',
                connectionStatus: AgentConnectionStatus.unknown,
              ),
            ],
            count: 1,
            total: 1,
            page: 1,
            pageSize: 50,
          ),
        ),
      );
      when(
        () => agentsRepository.loadOnlineAgentIds(
          userId: any(named: 'userId'),
        ),
      ).thenAnswer((_) async => <String>{});
      when(
        () => tokenStore.readMany(
          userId: any(named: 'userId'),
          agentIds: any(named: 'agentIds'),
        ),
      ).thenAnswer((_) async => <String, String>{'agent-x': 'tok-x'});

      final result = await resolver.resolve(userId: 'user-1');

      check(result.isSuccess()).isTrue();
      final resolution = result.getOrThrow();
      check(resolution.hubPresenceOnlineAgentIdsSnapshot).isNotNull();
      check(resolution.hubPresenceOnlineAgentIdsSnapshot!.length).equals(0);
      check(
        resolution.consideredApprovedTargets.single.connectionStatus,
      ).equals(AgentConnectionStatus.offline);
      check(resolution.skippedDueToHubPresenceTargets.length).equals(1);
      check(
        resolution.skippedDueToHubPresenceTargets.single.agentId,
      ).equals('agent-x');
    },
  );
}

ClientAgent _agent(
  String id, {
  String name = 'Agente Teste',
  AgentConnectionStatus connectionStatus = AgentConnectionStatus.online,
}) {
  return ClientAgent(
    agentId: id,
    name: name,
    catalogStatus: AgentCatalogStatus.active,
    connectionStatus: connectionStatus,
    createdAt: DateTime(2025),
    updatedAt: DateTime(2025),
  );
}
