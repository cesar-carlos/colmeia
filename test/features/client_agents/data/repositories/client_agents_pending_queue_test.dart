import 'dart:async';
import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/cache/app_kv_cache_key_prefixes.dart';
import 'package:colmeia/core/cache/hive_app_cache_store.dart';
import 'package:colmeia/core/cache/indexed_db_app_cache_store.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_local_datasource.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_remote_datasource.dart';
import 'package:colmeia/features/client_agents/data/models/client_approved_agents_response_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_request_access_response_dto.dart';
import 'package:colmeia/features/client_agents/data/repositories/client_agents_repository_impl.dart';
import 'package:colmeia/features/client_agents/data/sync/pending_client_agent_actions_synchronizer.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agents_list_page_size.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';
import 'package:colmeia/features/client_agents/domain/entities/pending_agent_action.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:idb_shim/idb_shim.dart';
import 'package:mocktail/mocktail.dart';

class _Remote extends Mock implements ClientAgentsRemoteDataSource {}

class _Box extends Mock implements Box<String> {}

class _Storage extends Fake implements AppCacheStore {
  final values = <String, String>{};
  bool dropWrites = false;
  bool throwOnWrite = false;
  bool failPurge = false;
  Future<void> Function(String key)? onRead;

  @override
  Future<String?> getString(String key) async {
    final value = values[key];
    await onRead?.call(key);
    return value;
  }

  @override
  Future<void> putString({required String key, required String value}) async {
    if (throwOnWrite) throw StateError('quota');
    if (!dropWrites) values[key] = value;
  }

  @override
  Future<void> removeString(String key) async => values.remove(key);

  @override
  Future<void> removeKeysWithPrefix(String prefix) async {
    values.removeWhere((key, _) => key.startsWith(prefix));
  }

  @override
  Future<void> removeKeysWhere({
    required String prefix,
    required bool Function(String key) predicate,
  }) async {
    if (failPurge) throw StateError('storage unavailable');
    values.removeWhere((key, _) => key.startsWith(prefix) && predicate(key));
  }
}

void main() {
  const user = 'user-1';
  const key = '${AppKvCacheKeyPrefixes.clientAgentsPendingActions}$user';
  late _Storage storage;
  late _Remote remote;
  late ClientAgentsLocalDataSource local;
  late ClientAgentsRepositoryImpl repo;

  ClientAgentsRepositoryImpl repository(AppCacheStore store) =>
      ClientAgentsRepositoryImpl(
        localDataSource: ClientAgentsLocalDataSource(store),
        remoteDataSource: remote,
      );

  PendingClientAgentActionsSynchronizer synchronizer() =>
      PendingClientAgentActionsSynchronizer(
        localDataSource: local,
        remoteDataSource: remote,
      );

  Future<List<PendingAgentAction>> pending() =>
      local.readPendingActions(userId: user);

  setUp(() {
    storage = _Storage();
    remote = _Remote();
    local = ClientAgentsLocalDataSource(storage);
    repo = repository(storage);
  });

  group('confirmed removal with a storage failure', () {
    const page = PaginatedQuery(page: 2);
    setUp(() async {
      await local.saveApprovedAgents(
        userId: user,
        query: page,
        payload: ClientApprovedAgentsResponseDto.fromJson({
          'agentIds': ['a'],
        }),
      );
    });

    test(
      'should invalidate pages even if the queue cannot be reconciled',
      () async {
        await repo.queueRemoveAccess(userId: user, agentIds: {'a'});
        when(() => remote.removeAccess(agentIds: {'a'})).thenAnswer((_) async {
          storage.dropWrites = true;
          return {'a'};
        });
        final result = await repo.syncPendingActions(userId: user);
        expect(result.exceptionOrNull(), isA<StorageFailure>());
        expect(
          await local.readApprovedAgents(userId: user, query: page),
          isNull,
        );
      },
    );

    test('should retry a failed purge before serving offline data', () async {
      storage.failPurge = true;
      when(() => remote.fetchApprovedAgentDetailOrNull('a'))
          .thenAnswer((_) async => null);
      final result = await repo.probeApprovedAgentLink(
        userId: user,
        agentId: 'a',
      );
      expect(result.isError(), isTrue);
      storage.failPurge = false;
      when(() => remote.fetchApprovedAgents(query: page))
          .thenThrow(StateError('offline'));
      final offline = await repo.loadApprovedAgents(
        userId: user,
        query: page,
        includeOnlineStatus: false,
      );
      expect(offline.isError(), isTrue);
      expect(await local.readApprovedAgents(userId: user, query: page), isNull);
    });
  });

  group('Concurrent pending actions', () {
    test('should preserve both changes across repository instances', () async {
      final results = await Future.wait([
        repo.queueRequestAccess(userId: user, agentIds: {'a'}),
        repository(storage).queueRemoveAccess(userId: user, agentIds: {'b'}),
      ]);
      expect(results.every((r) => r.isSuccess()), isTrue);
      expect((await pending()).map((a) => a.agentId), ['a', 'b']);
    });

    test('should preserve both changes across IndexedDB connections', () async {
      final factory = kIsWeb
          ? idbFactoryWeb.sandbox(
              path:
                  'pending-queue-test-${DateTime.now().microsecondsSinceEpoch}',
            )
          : newIdbFactoryMemory();
      addTearDown(
        () => factory.deleteDatabase(IndexedDbAppCacheStore.databaseName),
      );
      final first = IndexedDbAppCacheStore(factory);
      final second = IndexedDbAppCacheStore(factory);
      addTearDown(first.close);
      addTearDown(second.close);
      await first.getString(key);
      await second.getString(key);
      final results = await Future.wait([
        repository(first).queueRequestAccess(userId: user, agentIds: {'a'}),
        repository(second).queueRemoveAccess(userId: user, agentIds: {'b'}),
      ]);
      expect(results.every((r) => r.isSuccess()), isTrue);
      final actions = await repository(second).readPendingActions(userId: user);
      expect(
        actions.getOrThrow().map((a) => a.agentId),
        unorderedEquals(['a', 'b']),
      );
    });

    test(
      'should not restore discarded requests during another enqueue',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a', 'keep'});
        await Future.wait([
          repo.discardQueuedRequestAccessForAgents(
            userId: user,
            agentIds: {'a'},
          ),
          repo.queueRemoveAccess(userId: user, agentIds: {'b'}),
        ]);
        expect((await pending()).map((a) => a.agentId), ['keep', 'b']);
      },
    );

    test(
      'should apply the last intent once when an agent changes direction',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a'});
        await Future.wait([
          repo.queueRemoveAccess(userId: user, agentIds: {'a'}),
          repo.queueRequestAccess(userId: user, agentIds: {' a ', 'a'}),
        ]);
        final action = (await pending()).single;
        expect(action.type, PendingAgentActionType.requestAccess);
        expect(action.state, PendingAgentActionState.queued);
      },
    );

    test(
      'should let another user enqueue during a blocked local read',
      () async {
        final started = Completer<void>();
        final release = Completer<void>();
        storage.onRead = (readKey) async {
          if (readKey != key || started.isCompleted) return;
          started.complete();
          await release.future;
        };
        final first = repo.queueRequestAccess(userId: user, agentIds: {'a'});
        await started.future;
        try {
          final second = await repo.queueRemoveAccess(
            userId: 'other',
            agentIds: {'b'},
          );
          expect(second.isSuccess(), isTrue);
          expect(
            (await local.readPendingActions(userId: 'other')).single.agentId,
            'b',
          );
        } finally {
          release.complete();
          await first;
        }
        expect((await pending()).single.agentId, 'a');
      },
    );
  });

  group('Changes during synchronization', () {
    test(
      'should keep queue reads and remote attempts in the calling zone',
      () async {
        final marker = Object();
        final observed = <Object?>[];
        storage.onRead = (_) async {
          observed.add(Zone.current[marker]);
        };
        when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer((_) async {
          observed.add(Zone.current[marker]);
          return const ClientRequestAccessResponseDto(requested: ['a']);
        });
        final result = await runZoned(() async {
          await repo.queueRequestAccess(userId: user, agentIds: {'a'});
          return synchronizer().synchronize(userId: user);
        }, zoneValues: {marker: user});
        expect(result.successfulActionCount, 1);
        expect(observed, everyElement(user));
      },
    );

    for (final failure in [false, true]) {
      test(
        'should preserve a new agent when a pending request completes (failure: $failure)',
        () async {
          await repo.queueRequestAccess(userId: user, agentIds: {'a'});
          final started = Completer<void>();
          final reply = Completer<ClientRequestAccessResponseDto>();
          when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer((_) {
            started.complete();
            return reply.future;
          });
          final sync = synchronizer().synchronize(userId: user);
          await started.future;
          expect(
            (await pending()).single.state,
            PendingAgentActionState.syncing,
          );
          final queued = await repo.queueRemoveAccess(
            userId: user,
            agentIds: {'b'},
          );
          expect(queued.isSuccess(), isTrue);
          if (failure) {
            reply.completeError(StateError('offline'));
          } else {
            reply.complete(
              const ClientRequestAccessResponseDto(requested: ['a']),
            );
          }
          final result = await sync;
          final actions = await pending();
          expect(result.failedActionCount, failure ? 1 : 0);
          expect(actions.map((a) => a.agentId), [if (failure) 'a', 'b']);
          expect(actions.last.state, PendingAgentActionState.queued);
          expect(actions.last.attemptCount, 0);
          if (failure) {
            expect(actions.first.state, PendingAgentActionState.failed);
            expect(actions.first.attemptCount, 1);
          }
        },
      );
    }

    test(
      'should retain a replacement even if the original type is queued again',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a'});
        when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer((_) async {
          await repo.queueRemoveAccess(userId: user, agentIds: {'a'});
          await repo.queueRequestAccess(userId: user, agentIds: {'a'});
          return const ClientRequestAccessResponseDto(requested: ['a']);
        });
        await synchronizer().synchronize(userId: user);
        final current = (await pending()).single;
        expect(current.type, PendingAgentActionType.requestAccess);
        expect(current.state, PendingAgentActionState.queued);
        expect(current.attemptCount, 0);
      },
    );

    test(
      'should not replace an opposite intent on partial acknowledgement',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a', 'b'});
        when(() => remote.requestAccess(agentIds: {'a', 'b'}))
            .thenAnswer((_) async {
              await repo.queueRemoveAccess(userId: user, agentIds: {'b'});
              return const ClientRequestAccessResponseDto(requested: ['a']);
            });
        await synchronizer().synchronize(userId: user);
        final current = (await pending()).single;
        expect(current.agentId, 'b');
        expect(current.type, PendingAgentActionType.removeAccess);
        expect(current.state, PendingAgentActionState.queued);
      },
    );

    test(
      'should not dispatch a removal replaced while an earlier batch runs',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a'});
        await repo.queueRemoveAccess(userId: user, agentIds: {'b'});
        when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer((_) async {
          await repo.queueRequestAccess(userId: user, agentIds: {'b'});
          return const ClientRequestAccessResponseDto(requested: ['a']);
        });
        await synchronizer().synchronize(userId: user);
        verifyNever(
          () => remote.removeAccess(agentIds: any(named: 'agentIds')),
        );
        expect(
          (await pending()).single.type,
          PendingAgentActionType.requestAccess,
        );
      },
    );

    test('should honor a discard before the next batch is claimed', () async {
      final first = {
        for (var i = 0; i < kClientAgentsRequestAccessSyncBatchSize; i++)
          'agent-$i',
      };
      await repo.queueRequestAccess(userId: user, agentIds: {...first, 'last'});
      when(() => remote.requestAccess(agentIds: first)).thenAnswer((_) async {
        await repo.discardQueuedRequestAccessForAgents(
          userId: user,
          agentIds: {'last'},
        );
        return ClientRequestAccessResponseDto(requested: first.toList());
      });
      final result = await synchronizer().synchronize(userId: user);
      expect(result.successfulActionCount, first.length);
      verify(() => remote.requestAccess(agentIds: any(named: 'agentIds')))
          .called(1);
      expect(await pending(), isEmpty);
    });

    test(
      'should preserve another request when an individual DELETE fails',
      () async {
        await repo.queueRemoveAccess(userId: user, agentIds: {'a', 'b'});
        when(() => remote.removeAccess(agentIds: {'a', 'b'}))
            .thenAnswer((_) async => {'a'});
        when(() => remote.removeApprovedAgentById('b')).thenAnswer((_) async {
          await repo.queueRequestAccess(userId: user, agentIds: {'c'});
          throw StateError('offline');
        });
        final result = await synchronizer().synchronize(userId: user);
        expect(result.successfulActionCount, 1);
        expect(result.failedActionCount, 1);
        final actions = await pending();
        expect(actions.map((a) => a.agentId), ['b', 'c']);
        expect(actions.first.state, PendingAgentActionState.failed);
        expect(actions.last.state, PendingAgentActionState.queued);
      },
    );

    test(
      'should skip per-id DELETE when the bulk removal is superseded',
      () async {
        await repo.queueRemoveAccess(userId: user, agentIds: {'a'});
        when(() => remote.removeAccess(agentIds: {'a'})).thenAnswer((_) async {
          await repo.queueRequestAccess(userId: user, agentIds: {'a'});
          return <String>{};
        });
        await synchronizer().synchronize(userId: user);
        verifyNever(() => remote.removeApprovedAgentById(any()));
        expect(
          (await pending()).single.type,
          PendingAgentActionType.requestAccess,
        );
      },
    );

    test('should not restore cleared data after a network failure', () async {
      await repo.queueRequestAccess(userId: user, agentIds: {'a'});
      when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer((_) async {
        storage.values.clear();
        throw StateError('offline');
      });
      await synchronizer().synchronize(userId: user);
      expect(storage.values, isEmpty);
    });

    test(
      'should send each request once when two synchronizers overlap',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a'});
        final started = Completer<void>();
        final release = Completer<void>();
        when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer((_) async {
          if (!started.isCompleted) started.complete();
          await release.future;
          return const ClientRequestAccessResponseDto(requested: ['a']);
        });
        final first = synchronizer().synchronize(userId: user);
        await started.future;
        final second = synchronizer().synchronize(userId: user);
        release.complete();
        final results = await Future.wait([first, second]);
        expect(results.map((r) => r.successfulActionCount), [1, 0]);
        verify(() => remote.requestAccess(agentIds: {'a'})).called(1);
        expect(await pending(), isEmpty);
      },
    );
  });

  group('Queue persistence', () {
    for (final throws in [false, true]) {
      test(
        'should report storage failure and allow retry when a write fails (throws: $throws)',
        () async {
          storage
            ..dropWrites = true
            ..throwOnWrite = throws;
          final failed = await repo.queueRequestAccess(
            userId: user,
            agentIds: {'a'},
          );
          expect(failed.exceptionOrNull(), isA<StorageFailure>());
          expect(
            failed.exceptionOrNull()?.context['operation'],
            'queueRequestAccess',
          );
          storage
            ..dropWrites = false
            ..throwOnWrite = false;
          final retried = await repo.queueRequestAccess(
            userId: user,
            agentIds: {'a'},
          );
          expect(retried.isSuccess(), isTrue);
          expect((await pending()).single.agentId, 'a');
        },
      );
    }

    test('should not overwrite an unreadable queue', () async {
      storage.values[key] = '{"items":[null]}';
      final result = await repo.queueRemoveAccess(
        userId: user,
        agentIds: {'b'},
      );
      expect(result.exceptionOrNull(), isA<StorageFailure>());
      expect(storage.values[key], '{"items":[null]}');
    });

    final legacy = {
      'id': 'requestAccess_a',
      'agentId': 'a',
      'type': 'requestAccess',
      'state': 'queued',
      'createdAt': '2025-01-01T00:00:00Z',
    };

    test('should still sync a persisted action with a legacy id', () async {
      storage.values[key] = jsonEncode({
        'items': [legacy],
      });
      when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer(
        (_) async => const ClientRequestAccessResponseDto(requested: ['a']),
      );
      final result = await synchronizer().synchronize(userId: user);
      expect(result.successfulActionCount, 1);
      expect(await pending(), isEmpty);
    });

    for (final field in ['type', 'state']) {
      test('should refuse to send an action with unknown $field', () async {
        final raw = jsonEncode({
          'items': [
            {...legacy, field: 'unknown'},
          ],
        });
        storage.values[key] = raw;
        final result = await repo.syncPendingActions(userId: user);
        expect(result.exceptionOrNull(), isA<StorageFailure>());
        expect(storage.values[key], raw);
        verifyZeroInteractions(remote);
      });
    }

    test(
      'should not collapse conflicting records on an unrelated enqueue',
      () async {
        final raw = jsonEncode({
          'items': [
            legacy,
            {...legacy, 'id': 'removeAccess_a', 'type': 'removeAccess'},
          ],
        });
        storage.values[key] = raw;
        final result = await repo.queueRemoveAccess(
          userId: user,
          agentIds: {'b'},
        );
        expect(result.exceptionOrNull(), isA<StorageFailure>());
        expect(storage.values[key], raw);
      },
    );

    test('should not treat a Hive read failure as an empty queue', () async {
      final box = _Box();
      when(() => box.get(key)).thenThrow(StateError('read failed'));
      final result = await repository(HiveAppCacheStore(box))
          .queueRequestAccess(
            userId: user,
            agentIds: {'a'},
          );
      expect(result.exceptionOrNull(), isA<StorageFailure>());
      verifyNever(() => box.put(any<String>(), any()));
    });

    test(
      'should report a Hive write failure even if the value is visible',
      () async {
        final box = _Box();
        String? cached;
        when(() => box.get(key)).thenAnswer((_) => cached);
        when(() => box.put(key, any())).thenAnswer((invocation) async {
          cached = invocation.positionalArguments.last as String;
          throw StateError('disk full');
        });
        final result = await repository(HiveAppCacheStore(box))
            .queueRequestAccess(userId: user, agentIds: {'a'});
        expect(result.exceptionOrNull(), isA<StorageFailure>());
        expect(cached, isNotNull);
      },
    );

    test(
      'should report unavailable IndexedDB when reading the queue',
      () async {
        final store = IndexedDbAppCacheStore.lazy(
          () => throw StateError('blocked'),
        );
        addTearDown(store.close);
        final result = await repository(store).readPendingActions(userId: user);
        expect(result.exceptionOrNull(), isA<StorageFailure>());
      },
    );

    test(
      'should not confirm a discarded request if storage dropped the write',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a'});
        storage.dropWrites = true;
        final result = await repo.discardQueuedRequestAccessForAgents(
          userId: user,
          agentIds: {'a'},
        );
        expect(result.exceptionOrNull(), isA<StorageFailure>());
        expect((await pending()).single.agentId, 'a');
      },
    );

    test(
      'should not contact the server before persisting the attempt',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a'});
        storage.dropWrites = true;
        final result = await repo.syncPendingActions(userId: user);
        expect(result.exceptionOrNull(), isA<StorageFailure>());
        verifyNever(
          () => remote.requestAccess(agentIds: any(named: 'agentIds')),
        );
        expect((await pending()).single.state, PendingAgentActionState.queued);
      },
    );

    test(
      'should expose failed cleanup after remote success without resending',
      () async {
        await repo.queueRequestAccess(userId: user, agentIds: {'a'});
        when(() => remote.requestAccess(agentIds: {'a'})).thenAnswer((_) async {
          storage.dropWrites = true;
          return const ClientRequestAccessResponseDto(requested: ['a']);
        });
        final result = await repo.syncPendingActions(userId: user);
        expect(result.exceptionOrNull(), isA<StorageFailure>());
        verify(() => remote.requestAccess(agentIds: {'a'})).called(1);
        expect((await pending()).single.state, PendingAgentActionState.syncing);
      },
    );
  });
}
