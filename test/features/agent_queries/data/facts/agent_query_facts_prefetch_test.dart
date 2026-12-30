import 'package:colmeia/features/agent_queries/data/facts/agent_query_facts_prefetch.dart';
import 'package:colmeia/features/agent_queries/data/facts/hive_agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_key_prefix.dart';
import 'package:flutter_test/flutter_test.dart';

import 'memory_agent_query_facts_store.dart';

void main() {
  final user = AgentQueryFactsKeyPrefix.forUser('user');
  final day = '${user}a:dailySales:1';
  final other = '${user}b:dailySales:1';
  late MemoryAppCacheStore memory;
  late HiveAgentQueryFactsStore store;
  late AgentQueryFactsPrefetch prefetch;

  Future<Map<String, List<int>>> read({
    HiveAgentQueryFactsStore? source,
    List<String>? keys,
    int schema = 2,
  }) => AgentQueryFactsPrefetch.readPayloads(
    store: source ?? store,
    storageKeys: keys ?? [day],
    schemaVersion: schema,
  );

  setUp(() async {
    memory = MemoryAppCacheStore();
    store = HiveAgentQueryFactsStore(memory);
    await store.writePayloads([
      (storageKey: day, payload: [1], schemaVersion: 2),
      (storageKey: other, payload: [2], schemaVersion: 2),
    ]);
    prefetch = AgentQueryFactsPrefetch(store);
    expect(await prefetch.probe(day, 2), isTrue);
    memory.reads.clear();
  });

  test(
    'should consume a probe once and read only missing keys in its own load',
    () async {
      await AgentQueryFactsPrefetch.run(prefetch, () async {
        expect(await read(keys: [day, other]), {
          day: [1],
          other: [2],
        });
        expect(memory.reads, [other]);
        expect(await read(), {
          day: [1],
        });
        expect(memory.reads, [other, day]);
      });
    },
  );

  test(
    'should isolate simultaneous loads, stores and schema versions',
    () async {
      final separate = HiveAgentQueryFactsStore(MemoryAppCacheStore());
      await separate.writePayload(
        storageKey: day,
        payload: [3],
        schemaVersion: 2,
      );
      await Future.wait([
        AgentQueryFactsPrefetch.run(prefetch, () async {
          expect(await read(source: separate), {
            day: [3],
          });
          expect(await read(), {
            day: [1],
          });
        }),
        read().then(
          (value) => expect(value, {
            day: [1],
          }),
        ),
      ]);
      expect(memory.reads, [day]);

      final oldSchema = AgentQueryFactsPrefetch(store);
      expect(await oldSchema.probe(day, 2), isTrue);
      await AgentQueryFactsPrefetch.run(oldSchema, () async {
        expect(await read(schema: 3), isEmpty);
      });
      expect(await store.readPayload(storageKey: day), isNull);
    },
  );

  test(
    'should order refreshes by load start across delayed prefetch scopes',
    () async {
      final newer = AgentQueryFactsPrefetch(store);
      Future<void> publish(AgentQueryFactsPrefetch load, int value) =>
          AgentQueryFactsPrefetch.run(
            load,
            () => store.writePayloads(
              [
                (storageKey: day, payload: [value], schemaVersion: 2),
              ],
              guard: AgentQueryFactsPrefetch.guardFor(store),
              refresh: true,
            ),
          );

      await publish(prefetch, 10);
      await publish(newer, 20);
      await publish(prefetch, 30);
      expect(await store.readPayload(storageKey: day), [20]);
    },
  );

  test(
    'should discard a prefetched key when it is revoked during a second read',
    () async {
      await AgentQueryFactsPrefetch.run(prefetch, () async {
        final pending = read(keys: [day, other]);
        await store.removeKey(day);
        expect(await pending, {
          other: [2],
        });
      });
    },
  );

  test('should discard a probe after replacement or invalidation', () async {
    await store.writePayload(storageKey: day, payload: [4], schemaVersion: 2);
    await AgentQueryFactsPrefetch.run(prefetch, () async {
      expect(await read(), {
        day: [4],
      });
    });
    final fresh = AgentQueryFactsPrefetch(store);
    expect(await fresh.probe(day, 2), isTrue);
    final invalidation = store.removeMatching(user);
    expect(store.readRevision, isNull);
    await invalidation;
    await AgentQueryFactsPrefetch.run(fresh, () async {
      expect(await read(), isEmpty);
    });
  });
}
