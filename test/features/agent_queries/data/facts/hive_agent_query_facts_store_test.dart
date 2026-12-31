import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/cache/indexed_db_app_cache_store.dart';
import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_envelope.dart';
import 'package:colmeia/features/agent_queries/data/facts/hive_agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_key_prefix.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store_metrics.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_shim.dart';
import 'package:mocktail/mocktail.dart';

import 'memory_agent_query_facts_store.dart';

class _Factory extends Mock implements IdbFactory {}

class _Database extends Mock implements Database {}

class _FailingBatchCache extends IndexedDbAppCacheStore {
  _FailingBatchCache() : super(newIdbFactoryMemory());

  String? failedKey;
  final sizes = <int>[];

  @override
  Future<void> putStringsOrThrow(Map<String, String> values) async {
    sizes.add(values.length);
    if (values.containsKey(failedKey)) throw StateError('batch failed');
    await super.putStringsOrThrow(values);
  }

  @override
  Future<void> putStringOrThrow({required String key, required String value}) {
    if (key == failedKey) throw StateError('write failed');
    return super.putStringOrThrow(key: key, value: value);
  }
}

void main() {
  group('HiveAgentQueryFactsStore', () {
    group('bounded transactions', () {
      final keys = List.generate(365, (day) => 'user:a:dailySales:$day');
      final metrics = AgentQueryFactsStoreMetrics.instance;
      setUp(metrics.reset);
      tearDown(metrics.reset);

      const box = IndexedDbAppCacheStore.objectStoreName;
      Future<(_Database, HiveAgentQueryFactsStore)> openStore() async {
        final backend = kIsWeb
            ? idbFactoryWeb.sandbox(
                path: 'fact-test-${DateTime.now().microsecondsSinceEpoch}',
              )
            : newIdbFactoryMemory();
        addTearDown(
          () => backend.deleteDatabase(IndexedDbAppCacheStore.databaseName),
        );
        final database = await backend.open(
          IndexedDbAppCacheStore.databaseName,
          onUpgradeNeeded: (event) => event.database.createObjectStore(box),
        );
        addTearDown(database.close);
        final db = _Database();
        when(() => db.objectStoreNames).thenReturn(database.objectStoreNames);
        when(() => db.onVersionChange)
            .thenAnswer((_) => database.onVersionChange);
        when(() => db.transaction(box, idbModeReadOnly))
            .thenAnswer((_) => database.transaction(box, idbModeReadOnly));
        when(() => db.transaction(box, idbModeReadWrite))
            .thenAnswer((_) => database.transaction(box, idbModeReadWrite));
        final factory = _Factory();
        when(
          () => factory.open(
            any(),
            onUpgradeNeeded: any(named: 'onUpgradeNeeded'),
          ),
        ).thenAnswer((_) async => db);
        final cache = IndexedDbAppCacheStore(factory);
        addTearDown(cache.close);
        return (db, HiveAgentQueryFactsStore(cache));
      }

      test(
        'should commit 365 daily facts in twelve batches plus one index write',
        () async {
          final (db, store) = await openStore();
          final prefix = AgentQueryFactsKeyPrefix.forUser('year');
          final daily = [for (final key in keys) '$prefix$key'];

          await store.writePayloads([
            for (var i = 0; i < daily.length; i++)
              (storageKey: daily[i], payload: [i % 256], schemaVersion: 1),
          ]);

          verify(() => db.transaction(box, idbModeReadWrite)).called(13);
          expect(metrics.writes, 365);
          expect(await store.readPayloadsForKeys(storageKeys: daily), {
            for (var i = 0; i < daily.length; i++) daily[i]: [i % 256],
          });
        },
      );

      test(
        'should confirm only the last value per key in IndexedDB batch order',
        () async {
          final cache = IndexedDbAppCacheStore(newIdbFactoryMemory());
          addTearDown(cache.close);
          final store = HiveAgentQueryFactsStore(cache, maxEntriesPerUser: 2);
          final prefix = AgentQueryFactsKeyPrefix.forUser('duplicate');
          final a = '${prefix}a:dailySales:1';
          final b = '${prefix}a:dailySales:2';
          final c = '${prefix}a:dailySales:3';
          await store.writePayloads([
            (storageKey: a, payload: [1], schemaVersion: 1),
            (storageKey: b, payload: [2], schemaVersion: 1),
            (storageKey: a, payload: [3], schemaVersion: 1),
            (storageKey: c, payload: [4], schemaVersion: 1),
          ]);

          expect(metrics.writes, 3);
          expect(await store.readPayloadsForKeys(storageKeys: [a, b, c]), {
            a: [3],
            c: [4],
          });
        },
      );

      test(
        'should isolate unconfirmed refreshes when an IndexedDB batch fails',
        () async {
          final cache = _FailingBatchCache();
          addTearDown(cache.close);
          final store = HiveAgentQueryFactsStore(cache);
          final prefix = AgentQueryFactsKeyPrefix.forUser('batch');
          final daily = [for (final key in keys.take(66)) '$prefix$key'];
          final stale = daily[33];
          await store.writePayload(
            storageKey: stale,
            payload: [1],
            schemaVersion: 1,
          );
          cache.failedKey = stale;
          metrics.reset();

          await expectLater(
            store.writePayloads([
              for (final key in daily)
                (storageKey: key, payload: [2], schemaVersion: 1),
            ], refresh: true),
            throwsStateError,
          );

          expect(cache.sizes, [32, 32, 2]);
          expect(metrics.writes, 65);
          expect(await cache.getStringOrThrow(stale), isNull);
          expect(
            jsonDecode((await cache.getStringOrThrow('${prefix}__lru_v1'))!),
            daily.where((key) => key != stale).toList(),
          );
          expect(await store.readPayloadsForKeys(storageKeys: daily), {
            for (final key in daily)
              if (key != stale) key: [2],
          });
        },
      );

      test(
        'a year of daily facts uses twelve read transactions in IndexedDB',
        () async {
          final (db, store) = await openStore();
          await store.writePayloads([
            for (final day in [0, 31, 32, 364])
              (storageKey: keys[day], payload: [day % 256], schemaVersion: 1),
          ]);

          final hits = await store.readPayloadsForKeys(
            storageKeys: keys,
            expectedSchemaVersion: 1,
          );
          expect(hits.keys, [keys[0], keys[31], keys[32], keys[364]]);
          expect(hits.values, [
            [0],
            [31],
            [32],
            [108],
          ]);
          expect(metrics.hits, 4);
          expect(metrics.misses, 361);
          verify(() => db.transaction(box, idbModeReadOnly)).called(12);
        },
      );

      test(
        'limits concurrent requests on stores with single-key reads',
        () async {
          final cache = _TrackedCacheStore();
          final store = HiveAgentQueryFactsStore(cache);
          expect(await store.readPayloadsForKeys(storageKeys: keys), isEmpty);
          expect(cache.reads, 365);
          expect(metrics.misses, 365);
          expect(cache.peakReads, inInclusiveRange(2, 32));
        },
      );

      test('batch decoding evicts only corrupt or stale entries and accounts for duplicates', () async {
        final cache = IndexedDbAppCacheStore(newIdbFactoryMemory());
        addTearDown(cache.close);
        final store = HiveAgentQueryFactsStore(cache);
        await store.writePayloads([
          (storageKey: keys[0], payload: [1], schemaVersion: 1),
          (storageKey: keys[1], payload: [2], schemaVersion: 2),
        ]);
        await cache.putString(key: keys[2], value: 'broken');
        final hits = await store.readPayloadsForKeys(
          storageKeys: [keys[1], keys[0], keys[2], keys[3], keys[1]],
          expectedSchemaVersion: 2,
        );
        expect(hits, {
          keys[1]: [2],
        });
        expect(metrics.hits, 2);
        expect(metrics.misses, 3);
        expect(metrics.staleSchemaEvictions, 1);
        expect(await cache.getString(keys[0]), isNull);
        expect(await cache.getString(keys[1]), isNotNull);
        expect(await cache.getString(keys[2]), isNull);
      });
    });

    group('read recency', () {
      final prefix = AgentQueryFactsKeyPrefix.forUser('first');
      final other = AgentQueryFactsKeyPrefix.forUser('second');
      final index = '${prefix}__lru_v1';
      final a = '${prefix}a:dailySales:1';
      final b = '${prefix}a:dailySales:2';
      final c = '${prefix}b:monthlyParcels:1';
      final d = '${prefix}b:monthlyParcels:2';
      late MemoryAppCacheStore memory;
      late HiveAgentQueryFactsStore store;

      Future<void> write(List<String> keys, {Set<String> remove = const {}}) =>
          store.writePayloads([
            for (final key in keys)
              (storageKey: key, payload: [1], schemaVersion: 1),
          ], removeKeys: remove);

      setUp(() async {
        memory = MemoryAppCacheStore();
        store = HiveAgentQueryFactsStore(memory, maxEntriesPerUser: 3);
        await write([a, b, c]);
        memory.reads.clear();
        memory.writes.clear();
      });

      test('should never evict another user through a damaged index', () async {
        final foreign = '${other}a:dailySales:1';
        await write([foreign]);
        await memory.putString(
          key: index,
          value: jsonEncode([foreign, a, b, c]),
        );
        await write([d]);
        expect(await store.readPayload(storageKey: foreign), [1]);
        expect(jsonDecode((await memory.getString(index))!), [b, c, d]);
      });

      test('should preserve recency when the index read fails once', () async {
        await store.readPayload(storageKey: a);
        memory.failNextRead = index;
        await write([d]);
        expect(jsonDecode((await memory.getString(index))!), [c, a, d]);
        expect(await memory.getString(b), isNull);
      });

      for (final damaged in [
        null,
        'broken',
        jsonEncode([b, c]),
      ]) {
        test(
          'should recover orphan facts on reopening with index $damaged',
          () async {
            if (damaged == null) {
              await memory.removeString(index);
            } else {
              await memory.putString(key: index, value: damaged);
            }
            store = HiveAgentQueryFactsStore(memory, maxEntriesPerUser: 3);
            await write([d]);
            expect(jsonDecode((await memory.getString(index))!), [b, c, d]);
            expect(await memory.getString(a), isNull);
          },
        );
      }

      test(
        'should reconcile orphan writes after index persistence fails',
        () async {
          memory.failedWriteKey = index;
          await expectLater(write([d]), throwsStateError);
          memory.failedWriteKey = null;
          await write([a]);
          final retained = await store.readPayloadsForKeys(
            storageKeys: [a, b, c, d],
          );
          expect(retained, hasLength(3));
          expect(
            jsonDecode((await memory.getString(index))!),
            unorderedEquals(retained.keys),
          );
        },
      );

      test('should keep a frequently read fact without extra index I/O or invalidating prefetch', () async {
        final revision = store.readRevision;
        for (var i = 0; i < 10; i++) {
          expect(await store.readPayload(storageKey: a), [1]);
        }
        expect(memory.reads, List.filled(10, a));
        expect(memory.writes, isEmpty);
        expect(store.readRevision, revision);

        await write([d]);

        expect(memory.reads.where((key) => key == index), hasLength(1));
        expect(memory.writes, [d, index]);
        expect(jsonDecode((await memory.getString(index))!), [c, a, d]);
        expect(await store.readPayload(storageKey: b), isNull);
        expect(await store.readPayload(storageKey: a), [1]);
      });

      test(
        'should merge batch hits in last-use order per user and skip misses',
        () async {
          final e = '${other}a:dailySales:1';
          final f = '${other}a:dailySales:2';
          final g = '${other}a:dailySales:3';
          await write([e, f, g]);
          memory.writes.clear();
          final hits = await store.readPayloadsForKeys(
            storageKeys: [a, e, b, d, a],
          );
          expect(hits.keys, unorderedEquals([a, b, e]));
          expect(memory.writes, isEmpty);
          await write([d]);
          await write(['${other}a:dailySales:4']);
          expect(jsonDecode((await memory.getString(index))!), [b, a, d]);
          expect(await memory.getString(c), isNull);
          expect(await memory.getString(f), isNull);
          expect(await memory.getString(e), isNotNull);
        },
      );

      test('should discard read promotions on logout even if persisted data remains', () async {
        await store.readPayload(storageKey: a);
        await store.invalidatePendingWrites();
        await write([d]);
        expect(jsonDecode((await memory.getString(index))!), [b, c, d]);
      });

      test('should ignore a batch hit that finishes after logout', () async {
        final pending = store.readPayloadsForKeys(storageKeys: [a]);
        await store.invalidatePendingWrites();
        expect(await pending, isEmpty);
        await write([d]);
        expect(jsonDecode((await memory.getString(index))!), [b, c, d]);
      });

      test(
        'should not restore removed, corrupt or stale facts from buffered hits',
        () async {
          await store.readPayloadsForKeys(storageKeys: [a, b, c]);
          await memory.putString(key: a, value: 'broken');
          expect(await store.readPayload(storageKey: a), isNull);
          expect(
            await store.readPayload(storageKey: b, expectedSchemaVersion: 2),
            isNull,
          );
          await write([d], remove: {c});
          expect(jsonDecode((await memory.getString(index))!), [d]);
        },
      );

      test(
        'should ignore a hit removed by another store before the next write',
        () async {
          await store.readPayload(storageKey: a);
          await HiveAgentQueryFactsStore(memory).removeKey(a);
          await write([d]);
          expect(jsonDecode((await memory.getString(index))!), [b, c, d]);
        },
      );
    });

    test('should update each user index once and retain the latest writes in a batch', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory, maxEntriesPerUser: 2);
      final first = AgentQueryFactsKeyPrefix.forUser('first');
      final other = AgentQueryFactsKeyPrefix.forUser('other');
      final day = '${first}a:dailySales:1';
      final month = '${first}b:monthlyParcels:1';
      final secondDay = '${first}a:dailySales:2';
      final otherDay = '${other}a:dailySales:1';

      await store.writePayloads([
        (storageKey: day, payload: [1], schemaVersion: 2),
        (storageKey: month, payload: [2], schemaVersion: 3),
        (storageKey: otherDay, payload: [3], schemaVersion: 2),
        (storageKey: day, payload: [4], schemaVersion: 2),
        (storageKey: secondDay, payload: [5], schemaVersion: 2),
      ]);

      expect(memory.reads, ['${first}__lru_v1', '${other}__lru_v1']);
      expect(
        memory.writes.where((key) => key.endsWith('__lru_v1')),
        memory.reads,
      );
      expect(jsonDecode((await memory.getString('${first}__lru_v1'))!), [
        day,
        secondDay,
      ]);
      expect(jsonDecode((await memory.getString('${other}__lru_v1'))!), [
        otherDay,
      ]);
      expect(
        await store.readPayload(storageKey: day, expectedSchemaVersion: 2),
        [4],
      );
      expect(await store.readPayload(storageKey: month), isNull);
      expect(await store.readPayload(storageKey: otherDay), [3]);
    });

    test(
      'should remove obsolete facts before applying retention once',
      () async {
        final memory = MemoryAppCacheStore();
        final store = HiveAgentQueryFactsStore(memory, maxEntriesPerUser: 2);
        final prefix = AgentQueryFactsKeyPrefix.forUser('first');
        final keep = '${prefix}b:dailySales:1';
        final stale = '${prefix}a:dailySales:1';
        final fresh = '${prefix}a:dailySales:2';
        final index = '${prefix}__lru_v1';
        await store.writePayloads([
          (storageKey: keep, payload: [1], schemaVersion: 2),
          (storageKey: stale, payload: [2], schemaVersion: 2),
        ]);
        memory.writes.clear();

        await store.writePayloads(
          [
            (storageKey: fresh, payload: [3], schemaVersion: 2),
          ],
          removeKeys: {stale},
        );

        expect(memory.writes.where((key) => key == index), hasLength(1));
        expect(jsonDecode((await memory.getString(index))!), [keep, fresh]);
        expect(await store.readPayload(storageKey: keep), [1]);
        expect(await store.readPayload(storageKey: stale), isNull);
      },
    );

    test('a failed refresh removes only the stale fact and counts confirmed writes', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory);
      final prefix = AgentQueryFactsKeyPrefix.forUser('user');
      final keys = [for (var i = 1; i <= 3; i++) '${prefix}a:dailySales:$i'];
      Future<void> write(int value) => store.writePayloads([
        for (final key in keys)
          (storageKey: key, payload: [value], schemaVersion: 1),
      ], refresh: true);
      await write(1);
      final before = AgentQueryFactsStoreMetrics.instance.writes;
      memory.failedWriteKey = keys[1];
      await expectLater(write(2), throwsStateError);

      expect(AgentQueryFactsStoreMetrics.instance.writes - before, 2);
      expect(jsonDecode((await memory.getString('${prefix}__lru_v1'))!), [
        keys.first,
        keys.last,
      ]);
      expect(await store.readPayloadsForKeys(storageKeys: keys), {
        keys.first: [2],
        keys.last: [2],
      });
      expect(
        await HiveAgentQueryFactsStore(memory).readPayload(storageKey: keys[1]),
        isNull,
      );
      memory.failedWriteKey = null;
      await write(3);
      expect(await store.readPayload(storageKey: keys[1]), [3]);
    });

    for (final dropRemoval in [false, true]) {
      test(
        'detects silently discarded refreshes without checked storage (remove lost: $dropRemoval)',
        () async {
          final memory = _TrackedCacheStore();
          final store = HiveAgentQueryFactsStore(memory);
          final key =
              '${AgentQueryFactsKeyPrefix.forUser('user')}a:dailySales:1';
          Future<void> refresh(int value) => store.writePayloads([
            (storageKey: key, payload: [value], schemaVersion: 1),
          ], refresh: true);
          await refresh(1);
          memory
            ..discardKey = key
            ..dropRemoval = dropRemoval;
          final before = AgentQueryFactsStoreMetrics.instance.writes;
          await expectLater(refresh(2), throwsStateError);
          expect(AgentQueryFactsStoreMetrics.instance.writes, before);
          expect(await store.readPayload(storageKey: key), isNull);
          expect(await store.readPayloadsForKeys(storageKeys: [key]), isEmpty);
          memory.discardKey = null;
          await refresh(3);
          expect(await store.readPayload(storageKey: key), [3]);
        },
      );
    }

    test('should index completed writes if a later payload fails and allow queued invalidation', () async {
      final memory = _TrackedCacheStore()..failAtWrite = 2;
      final store = HiveAgentQueryFactsStore(memory);
      final prefix = AgentQueryFactsKeyPrefix.forUser('user');
      final first = '${prefix}a:dailySales:1';
      final second = '${prefix}a:dailySales:2';

      await expectLater(
        store.writePayloads([
          (storageKey: first, payload: [1], schemaVersion: 2),
          (storageKey: second, payload: [2], schemaVersion: 2),
        ]),
        throwsStateError,
      );

      expect(jsonDecode((await memory.getString('${prefix}__lru_v1'))!), [
        first,
      ]);
      expect(await store.readPayload(storageKey: second), isNull);
      await Future.wait([
        store.writePayloads([
          (storageKey: first, payload: [3], schemaVersion: 2),
          (storageKey: second, payload: [4], schemaVersion: 2),
        ]),
        store.removeMatching(prefix),
      ]);
      expect(await memory.getString('${prefix}__lru_v1'), isNull);
      expect(await store.readPayload(storageKey: first), isNull);
      expect(await store.readPayload(storageKey: second), isNull);
    });

    test('should enforce per-user capacity during concurrent writes', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory, maxEntriesPerUser: 2);
      final prefix = AgentQueryFactsKeyPrefix.forUser('concurrent');
      await Future.wait(<Future<void>>[
        for (var index = 0; index < 6; index++)
          store.writePayload(
            storageKey: '${prefix}agent:dailySales:$index',
            payload: <int>[index],
            schemaVersion: 1,
          ),
      ]);
      for (var index = 0; index < 6; index++) {
        expect(
          await store.readPayload(
            storageKey: '${prefix}agent:dailySales:$index',
          ),
          index < 4 ? isNull : <int>[index],
        );
      }
    });

    group('revoked facts', () {
      final prefix = AgentQueryFactsKeyPrefix.forUser('first');
      final a = '${prefix}a:dailySales:1';
      final b = '${prefix}b:monthlyParcels:1';
      late _TrackedCacheStore cache;
      late HiveAgentQueryFactsStore store;
      setUp(() async {
        cache = _TrackedCacheStore();
        store = HiveAgentQueryFactsStore(cache);
        await store.writePayloads([
          (storageKey: a, payload: [1], schemaVersion: 1),
          (storageKey: b, payload: [2], schemaVersion: 1),
        ]);
      });

      test(
        'should suppress a single result when removed during the read',
        () async {
          final pending = store.readPayload(storageKey: a);
          await store.removeKey(a);
          expect(await pending, isNull);
        },
      );

      test('should filter even earlier batches when the last batch revokes an agent', () async {
        late Future<void> removal;
        cache.afterRead = (key) {
          if (key == b) removal = store.removeMatching('${prefix}a:');
        };
        final hits = await store.readPayloadsForKeys(
          storageKeys: [a, ...List.filled(31, 'missing'), b],
        );
        await removal;
        expect(hits, {
          b: [2],
        });
      });

      test('should retry a failed purge before writing a fresh fact without restoring siblings', () async {
        final sibling = '${prefix}a:dailySales:2';
        await store.writePayload(
          storageKey: sibling,
          payload: [3],
          schemaVersion: 1,
        );
        cache
          ..dropRemoval = true
          ..discardKey = sibling;
        await expectLater(
          store.removeMatching('${prefix}a:'),
          throwsStateError,
        );
        await expectLater(
          store.writePayload(storageKey: a, payload: [4], schemaVersion: 1),
          throwsStateError,
        );
        expect(await store.readPayload(storageKey: sibling), isNull);
        cache.dropRemoval = false;
        await store.writePayload(storageKey: a, payload: [5], schemaVersion: 1);
        expect(await store.readPayloadsForKeys(storageKeys: [a, sibling, b]), {
          a: [5],
          b: [2],
        });
        expect(await cache.getString(sibling), isNull);
      });

      for (final scope in ['key', 'prefix', 'kind']) {
        test(
          'should block only affected facts when a $scope removal is lost',
          () async {
            Future<void> remove() => switch (scope) {
              'key' => store.removeKey(a),
              'prefix' => store.removeMatching('${prefix}a:'),
              _ => store.removeMatchingFactKind(
                userId: 'first',
                factKind: AgentQueryFactKind.dailySales,
              ),
            };
            cache
              ..dropRemoval = true
              ..discardKey = a;
            await expectLater(remove(), throwsStateError);
            expect(await store.readPayload(storageKey: a), isNull);
            expect(await store.readPayloadsForKeys(storageKeys: [a, b]), {
              b: [2],
            });

            cache
              ..dropRemoval = false
              ..discardKey = null;
            await remove();
            expect(await cache.getString(a), isNull);
            await store.writePayload(
              storageKey: a,
              payload: [3],
              schemaVersion: 1,
            );
            expect(await store.readPayload(storageKey: a), [3]);
          },
        );
      }
    });

    test('should prune an agent prefix from the user eviction index', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory);
      final prefix = AgentQueryFactsKeyPrefix.forUser('user');
      final first = '${prefix}a:dailySales:1';
      final second = '${prefix}b:dailySales:1';
      await store.writePayload(
        storageKey: first,
        payload: <int>[1],
        schemaVersion: 1,
      );
      await store.writePayload(
        storageKey: second,
        payload: <int>[2],
        schemaVersion: 1,
      );
      await store.removeMatching(
        AgentQueryFactsKeyPrefix.forAgent(userId: 'user', agentId: 'a'),
      );
      expect(
        jsonDecode((await memory.getString('${prefix}__lru_v1'))!),
        <String>[second],
      );
      expect(await store.readPayload(storageKey: second), <int>[2]);
    });

    test(
      'should update the index only once when removing a fact kind',
      () async {
        final memory = _TrackedCacheStore();
        final store = HiveAgentQueryFactsStore(memory);
        final prefix = AgentQueryFactsKeyPrefix.forUser('bulk');
        for (var i = 0; i < 20; i++) {
          await store.writePayload(
            storageKey: '${prefix}a:dailySales:$i',
            payload: <int>[i],
            schemaVersion: 1,
          );
        }
        await store.writePayload(
          storageKey: '${prefix}a:monthlyParcels:1',
          payload: <int>[1],
          schemaVersion: 1,
        );
        memory
          ..reads = 0
          ..writes = 0;
        await store.removeMatchingFactKind(
          userId: 'bulk',
          factKind: AgentQueryFactKind.dailySales,
        );
        expect(memory.reads, 1);
        expect(memory.writes, 1);
        expect(
          await store.readPayload(storageKey: '${prefix}a:monthlyParcels:1'),
          <int>[1],
        );
      },
    );

    test('should continue queued writes after a storage failure', () async {
      final memory = _TrackedCacheStore()..failAtWrite = 1;
      final store = HiveAgentQueryFactsStore(memory);
      final prefix = AgentQueryFactsKeyPrefix.forUser('failure');
      final failed = expectLater(
        store.writePayload(
          storageKey: '${prefix}a:dailySales:1',
          payload: <int>[1],
          schemaVersion: 1,
        ),
        throwsStateError,
      );
      final next = store.writePayload(
        storageKey: '${prefix}a:dailySales:2',
        payload: <int>[2],
        schemaVersion: 1,
      );
      await failed;
      await next;
      expect(
        await store.readPayload(storageKey: '${prefix}a:dailySales:2'),
        <int>[2],
      );
    });

    test(
      'should not recreate the index after a queued user invalidation',
      () async {
        final memory = MemoryAppCacheStore();
        final store = HiveAgentQueryFactsStore(memory);
        final prefix = AgentQueryFactsKeyPrefix.forUser('cleared');
        await Future.wait(<Future<void>>[
          store.writePayload(
            storageKey: '${prefix}a:dailySales:1',
            payload: <int>[1],
            schemaVersion: 1,
          ),
          store.removeMatching(prefix),
        ]);
        expect(await memory.getString('${prefix}__lru_v1'), isNull);
        expect(
          await store.readPayload(storageKey: '${prefix}a:dailySales:1'),
          isNull,
        );
      },
    );

    test(
      'should preserve a replacement written during corrupt-data cleanup',
      () async {
        final memory = _TrackedCacheStore();
        final store = HiveAgentQueryFactsStore(memory);
        final key =
            '${AgentQueryFactsKeyPrefix.forUser('replace')}a:dailySales:1';
        await memory.putString(key: key, value: 'invalid-json');
        late Future<void> replacement;
        memory.afterRead = (readKey) {
          if (readKey == key) {
            memory.afterRead = null;
            replacement = store.writePayload(
              storageKey: key,
              payload: <int>[7],
              schemaVersion: 1,
            );
          }
        };
        expect(await store.readPayload(storageKey: key), isNull);
        await replacement;
        expect(await store.readPayload(storageKey: key), <int>[7]);
      },
    );

    test('writePayload then readPayload round-trips bytes', () async {
      final store = memoryAgentQueryFactsStore();
      const key = 'agent_query_facts_test';
      const payload = <int>[1, 2, 3];

      await store.writePayload(
        storageKey: key,
        payload: payload,
        schemaVersion: 1,
      );

      final read = await store.readPayload(
        storageKey: key,
        expectedSchemaVersion: 1,
      );
      expect(read, payload);
    });

    test('stale schema version is treated as miss and key removed', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory);
      const key = 'agent_query_facts_stale';

      await memory.putString(
        key: key,
        value: jsonEncode(
          AgentQueryFactsEnvelope(
            schemaVersion: 0,
            payloadBase64: AgentQueryFactsEnvelope.encodePayloadBase64(
              const <int>[1],
            ),
          ).toJson(),
        ),
      );

      final read = await store.readPayload(
        storageKey: key,
        expectedSchemaVersion: 1,
      );
      expect(read, isNull);
      expect(await memory.getString(key), isNull);
    });

    test('removeMatching deletes all keys under user prefix', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory);
      const userId = 'user-a';

      await memory.putString(
        key:
            '${AgentQueryFactsKeyPrefix.forUser(userId)}agent1:dailySales:2026-01-01',
        value: 'a',
      );
      await memory.putString(
        key:
            '${AgentQueryFactsKeyPrefix.forUser(userId)}agent2:monthlyParcels:2026-01',
        value: 'b',
      );
      await memory.putString(
        key:
            '${AgentQueryFactsKeyPrefix.forUser('other')}agent1:dailySales:2026-01-01',
        value: 'c',
      );

      await store.removeMatching(AgentQueryFactsKeyPrefix.forUser(userId));

      expect(
        await memory.getString(
          '${AgentQueryFactsKeyPrefix.forUser(userId)}agent1:dailySales:2026-01-01',
        ),
        isNull,
      );
      expect(
        await memory.getString(
          '${AgentQueryFactsKeyPrefix.forUser('other')}agent1:dailySales:2026-01-01',
        ),
        isNotNull,
      );
    });

    test('invalid JSON evicts key on read', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory);
      const key = 'agent_query_facts_corrupt';

      await memory.putString(key: key, value: 'not-json');

      final first = await store.readPayload(
        storageKey: key,
        expectedSchemaVersion: 1,
      );
      expect(first, isNull);
      expect(await memory.getString(key), isNull);

      final second = await store.readPayload(
        storageKey: key,
        expectedSchemaVersion: 1,
      );
      expect(second, isNull);
    });

    test('evicts oldest entries when per-user cap is exceeded', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory, maxEntriesPerUser: 4);
      const userId = 'user-cap';
      final prefix = AgentQueryFactsKeyPrefix.forUser(userId);

      for (var index = 0; index < 6; index++) {
        await store.writePayload(
          storageKey: '${prefix}agent1:dailySales:2026-01-0$index',
          payload: <int>[index],
          schemaVersion: 1,
        );
      }

      expect(
        await memory.getString('${prefix}agent1:dailySales:2026-01-00'),
        isNull,
      );
      expect(
        await memory.getString('${prefix}agent1:dailySales:2026-01-01'),
        isNull,
      );
      expect(
        await memory.getString('${prefix}agent1:dailySales:2026-01-05'),
        isNotNull,
      );
    });

    test(
      'direct removals reject only affected keys from a pending batch',
      () async {
        final store = memoryAgentQueryFactsStore();
        final first = AgentQueryFactsKeyPrefix.forUser('first');
        final other = AgentQueryFactsKeyPrefix.forUser('other');
        final guard = store.writeGuard;
        final blocked = [
          '${first}a:dailySales:1',
          '${first}b:monthlyParcels:1',
          '${first}c:monthlyParcels:1',
        ];
        final allowed = [
          '${first}a:monthlyParcels:1',
          '${first}c:monthlyParcels:2',
          '${other}a:dailySales:1',
        ];

        await store.removeMatchingFactKind(
          userId: 'first',
          factKind: AgentQueryFactKind.dailySales,
        );
        await store.removeMatching('${first}b:');
        final removal = store.removeKey(blocked.last);
        final late = store.writePayloads([
          for (final key in [...blocked, ...allowed])
            (storageKey: key, payload: [1], schemaVersion: 1),
        ], guard: guard);
        await Future.wait([removal, late]);

        for (final key in blocked) {
          expect(await store.readPayload(storageKey: key), isNull, reason: key);
        }
        for (final key in allowed) {
          expect(await store.readPayload(storageKey: key), [1], reason: key);
        }
      },
    );

    test(
      'should order overlapping refresh writes and removals per key',
      () async {
        final store = memoryAgentQueryFactsStore();
        final prefix = AgentQueryFactsKeyPrefix.forUser('u1');
        final first = '${prefix}a:dailySales:1';
        final second = '${prefix}a:dailySales:2';
        final third = '${prefix}a:dailySales:3';
        final oldest = store.writeGuard;
        final middle = store.writeGuard;
        final latest = store.writeGuard;
        final ordinary = store.writeGuard;

        await store.writePayloads(
          [
            (storageKey: first, payload: [1], schemaVersion: 1),
          ],
          removeKeys: {second},
          guard: middle,
          refresh: true,
        );
        await store.writePayloads(
          [
            (storageKey: second, payload: [2], schemaVersion: 1),
          ],
          removeKeys: {first},
          guard: latest,
          refresh: true,
        );
        await store.writePayloads(
          [
            (storageKey: first, payload: [0], schemaVersion: 1),
            (storageKey: third, payload: [3], schemaVersion: 1),
          ],
          removeKeys: {second},
          guard: oldest,
          refresh: true,
        );
        await store.writePayloads([
          (storageKey: second, payload: [0], schemaVersion: 1),
        ], guard: ordinary);

        expect(await store.readPayload(storageKey: first), isNull);
        expect(await store.readPayload(storageKey: second), [2]);
        expect(await store.readPayload(storageKey: third), [3]);
      },
    );

    test(
      'should block every pending refresh after explicit invalidation',
      () async {
        final store = memoryAgentQueryFactsStore();
        final key = '${AgentQueryFactsKeyPrefix.forUser('u1')}a:dailySales:1';
        final older = store.writeGuard;
        final newer = store.writeGuard;
        await store.removeKey(key);
        for (final guard in [older, newer]) {
          await store.writePayloads(
            [
              (storageKey: key, payload: [1], schemaVersion: 1),
            ],
            guard: guard,
            refresh: true,
          );
        }
        expect(await store.readPayload(storageKey: key), isNull);
      },
    );

    test(
      'refresh protects new values and empty buckets from a late result',
      () async {
        final store = memoryAgentQueryFactsStore();
        final prefix = AgentQueryFactsKeyPrefix.forUser('first');
        final fresh = '${prefix}a:dailySales:1';
        final empty = '${prefix}a:dailySales:2';
        final other = '${prefix}b:dailySales:1';
        final guard = store.writeGuard;
        await store.writePayloads(
          [
            (storageKey: fresh, payload: [2], schemaVersion: 1),
          ],
          removeKeys: {empty},
          refresh: true,
        );
        await store.writePayloads(
          [
            (storageKey: empty, payload: [1], schemaVersion: 1),
            (storageKey: other, payload: [1], schemaVersion: 1),
          ],
          removeKeys: {fresh},
          guard: guard,
          refresh: true,
        );
        expect(await store.readPayload(storageKey: fresh), [2]);
        expect(await store.readPayload(storageKey: empty), isNull);
        expect(await store.readPayload(storageKey: other), [1]);
      },
    );

    test('removeMatchingFactKind deletes only matching fact kind', () async {
      final memory = MemoryAppCacheStore();
      final store = HiveAgentQueryFactsStore(memory);
      const userId = 'user-b';

      await memory.putString(
        key:
            '${AgentQueryFactsKeyPrefix.forUser(userId)}a1:dailySales:2026-01-01',
        value: 'd',
      );
      await memory.putString(
        key:
            '${AgentQueryFactsKeyPrefix.forUser(userId)}a1:monthlyParcels:2026-01',
        value: 'm',
      );

      await store.removeMatchingFactKind(
        userId: userId,
        factKind: AgentQueryFactKind.dailySales,
      );

      expect(
        await memory.getString(
          '${AgentQueryFactsKeyPrefix.forUser(userId)}a1:dailySales:2026-01-01',
        ),
        isNull,
      );
      expect(
        await memory.getString(
          '${AgentQueryFactsKeyPrefix.forUser(userId)}a1:monthlyParcels:2026-01',
        ),
        isNotNull,
      );
    });
  });
}

class _TrackedCacheStore implements AppCacheStore {
  final _delegate = MemoryAppCacheStore();
  int reads = 0;
  int activeReads = 0;
  int peakReads = 0;
  int writes = 0;
  int? failAtWrite;
  String? discardKey;
  bool dropRemoval = false;
  void Function(String)? afterRead;
  @override
  Future<String?> getString(String key) async {
    reads++;
    activeReads++;
    if (activeReads > peakReads) peakReads = activeReads;
    final value = await _delegate.getString(key);
    activeReads--;
    afterRead?.call(key);
    return value;
  }

  @override
  Future<void> putString({required String key, required String value}) async {
    writes++;
    if (key == discardKey) return;
    if (writes == failAtWrite) {
      throw StateError('storage unavailable');
    }
    await _delegate.putString(key: key, value: value);
  }

  @override
  Future<void> removeString(String key) async {
    if (dropRemoval && key == discardKey) return;
    await _delegate.removeString(key);
  }

  @override
  Future<void> removeKeysWithPrefix(String prefix) =>
      removeKeysWhere(prefix: prefix, predicate: (_) => true);
  @override
  Future<void> removeKeysWhere({
    required String prefix,
    required bool Function(String key) predicate,
  }) => _delegate.removeKeysWhere(
    prefix: prefix,
    predicate: (key) => predicate(key) && !(dropRemoval && key == discardKey),
  );
  @override
  Future<void> clearAll() => _delegate.clearAll();
}
