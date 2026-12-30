import 'dart:async';
import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/application/sync/cache_refresh_coordinator.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/cache_refresh_lock_native.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/local_cache_refresh_schedule_repository.dart';
import 'package:colmeia/features/agent_queries/domain/scheduling/cache_refresh_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../application/sync/cache_refresh_coordinator_test.dart'
    show Executor, MemoryCache, Presence, until;

// Platform stores return a miss on best-effort reads but expose the actual
// error to callers using the checked API.
class _CheckedCache extends MemoryCache implements CheckedAppCacheStore {
  String? failRead;
  String? failWrite;

  @override
  Future<String?> getString(String key) async =>
      key == failRead ? null : super.getString(key);

  @override
  Future<String?> getStringOrThrow(String key) async {
    if (key == failRead) throw StateError('read failed');
    return super.getString(key);
  }

  @override
  Future<void> putStringOrThrow({
    required String key,
    required String value,
  }) async {
    if (key == failWrite) throw StateError('write failed');
    await super.putString(key: key, value: value);
  }
}

void main() {
  late MemoryCache cache;
  late LocalCacheRefreshLock lock;
  late LocalCacheRefreshScheduleRepository store;
  CacheRefreshSchedule schedule(
    String id, {
    String report = 'productSales',
    Map<String, Object?> filters = const {},
  }) => CacheRefreshSchedule(
    id: id,
    userId: 'user',
    agentId: id,
    reportId: report,
    filters: filters,
  );
  setUp(() {
    cache = MemoryCache();
    lock = LocalCacheRefreshLock();
    store = LocalCacheRefreshScheduleRepository(cache, lock);
  });

  group('schedule index', () {
    const index = 'refresh/v1/user/index';
    const job = 'refresh/v1/user/job/A';
    late _CheckedCache checked;
    setUp(() async {
      checked = _CheckedCache();
      store = LocalCacheRefreshScheduleRepository(checked, lock);
      await store.save(schedule('A'));
    });

    test(
      'a transient index error cannot replace existing jobs on save',
      () async {
        final before = Map.of(checked.values);
        checked.failRead = index;
        await expectLater(
          store.save(schedule('B')),
          throwsA(isA<StorageFailure>()),
        );
        expect(checked.values, before);
        checked.failRead = null;
        await store.save(schedule('B'));
        expect((await store.list('user')).map((r) => r.schedule.id), [
          'A',
          'B',
        ]);
      },
    );

    test('an unreadable index stops removal before deleting the job', () async {
      await store.save(schedule('B'));
      final before = Map.of(checked.values);
      checked.failRead = index;
      await expectLater(
        store.remove('user', 'A'),
        throwsA(isA<StorageFailure>()),
      );
      expect(checked.values, before);
      checked.failRead = null;
      await store.remove('user', 'A');
      expect((await store.list('user')).single.schedule.id, 'B');
    });

    test('a metadata read error cannot reset a published snapshot', () async {
      await store.commit(
        (await store.read('user', 'A'))!,
        const CacheRefreshState(),
        snapshot: {'total': 42},
      );
      final before = Map.of(checked.values);
      checked.failRead = job;
      await expectLater(
        store.save(schedule('A')),
        throwsA(isA<StorageFailure>()),
      );
      expect(checked.values, before);
      checked.failRead = null;
      expect((await store.read('user', 'A'))!.snapshot, {'total': 42});
    });

    test('a failed index write does not publish a new job', () async {
      final before = Map.of(checked.values);
      checked.failWrite = index;
      await expectLater(
        store.save(schedule('B')),
        throwsA(isA<StorageFailure>()),
      );
      expect(checked.values, before);
    });

    test('saving an existing schedule scans the index once', () async {
      checked.reads.clear();
      await store.save(schedule('A'));
      expect(checked.reads.where((key) => key == index), hasLength(1));
    });

    test(
      'listing isolates invalid IDs and returns each valid job once',
      () async {
        await store.save(schedule('B'));
        const mixed = '["A",42,"B","A"," ",null]';
        checked.values[index] = mixed;
        expect((await store.list('user')).map((r) => r.schedule.id), [
          'A',
          'B',
        ]);
        expect(checked.values[index], mixed);
      },
    );

    test('refuses a blank job ID before it can corrupt the index', () async {
      final before = Map.of(checked.values);
      await expectLater(
        store.save(schedule(' ')),
        throwsA(isA<ValidationFailure>()),
      );
      expect(checked.values, before);
    });

    test(
      'a transient snapshot error is not mistaken for a missing payload',
      () async {
        await store.commit(
          (await store.read('user', 'A'))!,
          const CacheRefreshState(),
          snapshot: {'amount': 12},
        );
        checked.failRead = checked.values.keys.singleWhere(
          (key) => key.contains('/snapshots/'),
        );
        await expectLater(
          store.read('user', 'A'),
          throwsA(isA<StorageFailure>()),
        );
        checked.failRead = null;
        expect((await store.read('user', 'A'))!.snapshot, {'amount': 12});
      },
    );

    for (final invalid in ['{bad', '{}', '["A",1]', '["A"," "]', '["A","A"]']) {
      test('a malformed index cannot be overwritten ($invalid)', () async {
        checked.values[index] = invalid;
        final before = Map.of(checked.values);
        await expectLater(
          store.save(schedule('B')),
          throwsA(isA<StorageFailure>()),
        );
        await expectLater(
          store.remove('user', 'A'),
          throwsA(isA<StorageFailure>()),
        );
        expect(checked.values, before);
      });
    }
  });

  for (final badKey in <Object?>[1, null, ' ']) {
    test(
      'quarantines a malformed query key before migration or listing ($badKey)',
      () async {
        await store.save(schedule('A'));
        await store.save(schedule('B'));
        const key = 'refresh/v1/user/job/A';
        final json = (await store.read('user', 'A'))!.toJson()
          ..['version'] = 1
          ..['queryKeys'] = ['valid', badKey];
        final original = cache.values[key] = jsonEncode(json);
        final records = await store.list('user');
        expect(records.first.isQuarantined, isTrue);
        expect(records.first.schedule.enabled, isFalse);
        expect(records.last.schedule.id, 'B');
        expect(records.last.isQuarantined, isFalse);
        expect(cache.values[key], original);
        await store.remove('user', 'A');
        expect((await store.list('user')).single.schedule.id, 'B');
      },
    );
  }

  test(
    'quota failure is visible even when diagnostic metadata cannot be saved',
    () async {
      await store.save(schedule('A'));
      await store.commit(
        (await store.read('user', 'A'))!,
        const CacheRefreshState(),
        snapshot: {'old': true},
      );
      final executor = Executor();
      final coordinator = CacheRefreshCoordinator(
        repository: store,
        executor: executor,
        presence: Presence(),
        lock: lock,
        online: () => true,
      );
      addTearDown(coordinator.dispose);
      cache.failWrites = true;
      coordinator.start('user');
      await until(
        () => executor.calls.isNotEmpty && coordinator.runningIds.isEmpty,
      );
      expect(coordinator.unpersistedState('A')!.reason, 'storage_unavailable');
      expect(
        coordinator.unpersistedState('A')!.status,
        CacheRefreshStatus.deferred,
      );
      expect((await store.read('user', 'A'))!.snapshot, {'old': true});
    },
  );
  test('metadata listing does not read a large financial snapshot', () async {
    await store.save(schedule('A'));
    await store.commit(
      (await store.read('user', 'A'))!,
      const CacheRefreshState(),
      snapshot: {'rows': List.filled(10000, 'large row')},
    );
    cache.reads.clear();
    final list = await store.list('user');
    expect(list.single.snapshot, isNull);
    expect(list.single.snapshotBytes, greaterThan(100000));
    expect(cache.reads.any((key) => key.contains('/snapshots/')), isFalse);
    final bytesRead = cache.reads.fold<int>(
      0,
      (sum, key) => sum + utf8.encode(cache.values[key] ?? '').length,
    );
    expect(bytesRead, lessThan(2000));
    expect(
      (await store.read('user', 'A'))!.snapshot!['rows'],
      hasLength(10000),
    );
  });
  group('decoded generations', () {
    Future<void> publish(String id, {String? value}) async {
      await store.save(schedule(id));
      await store.commit(
        (await store.read('user', id))!,
        const CacheRefreshState(),
        snapshot: {
          'rows': [
            {'value': value ?? id},
          ],
        },
      );
    }

    Iterable<String> payloadReads() =>
        cache.reads.where((key) => key.contains('/snapshots/'));

    test('should keep shared snapshot data immutable at every level', () async {
      await publish('A');
      final snapshot = (await store.read('user', 'A'))!.snapshot!;
      final rows = snapshot['rows'] as List;
      expect(
        () => (rows.single as Map)['value'] = 'changed',
        throwsUnsupportedError,
      );
      expect(rows.clear, throwsUnsupportedError);
      expect(snapshot.clear, throwsUnsupportedError);
      expect((await store.read('user', 'A'))!.snapshot, same(snapshot));
    });

    test('should evict the least recently used job when a fifth generation is read', () async {
      for (final id in ['A', 'B', 'C', 'D', 'E']) {
        await publish(id);
      }
      for (final id in ['A', 'B', 'C', 'D', 'A', 'E']) {
        await store.read('user', id);
      }
      cache.reads.clear();
      await store.read('user', 'A');
      await store.read('user', 'B');
      expect(payloadReads().single, contains('/snapshots/B/'));
    });

    test(
      'should still read oversized snapshots without retaining them',
      () async {
        await publish('A', value: 'x' * (8 * 1024 * 1024));
        cache.reads.clear();
        for (var i = 0; i < 2; i++) {
          expect((await store.read('user', 'A'))!.snapshot, isNotNull);
        }
        expect(payloadReads(), hasLength(2));
      },
    );

    test('should limit the combined encoded size across jobs', () async {
      final value = 'x' * (4 * 1024 * 1024);
      await publish('A', value: value);
      await publish('B', value: value);
      await store.read('user', 'A');
      await store.read('user', 'B');
      cache.reads.clear();
      await store.read('user', 'B');
      await store.read('user', 'A');
      expect(payloadReads().single, contains('/snapshots/A/'));
    });

    test('should reload a retained generation when a second store changes its revision', () async {
      await publish('A');
      final saved = (await store.read('user', 'A'))!;
      final writer = LocalCacheRefreshScheduleRepository(cache, lock);
      await writer.commit(saved, const CacheRefreshState());
      cache.reads.clear();
      final current = (await store.read('user', 'A'))!;
      expect(current.revision, isNot(saved.revision));
      expect(current.snapshotId, saved.snapshotId);
      expect(current.snapshot, saved.snapshot);
      expect(payloadReads(), hasLength(1));
    });

    test('should retry a missing or malformed payload after repair', () async {
      await publish('A');
      final key = cache.values.keys.singleWhere(
        (key) => key.contains('/snapshots/'),
      );
      final saved = cache.values.remove(key)!;
      expect((await store.read('user', 'A'))!.snapshot, isNull);
      cache.values[key] = '{bad json';
      expect((await store.read('user', 'A'))!.isQuarantined, isTrue);
      cache.values[key] = saved;
      expect((await store.read('user', 'A'))!.snapshot, jsonDecode(saved));
    });

    test(
      'should block and forget a cached payload after a session change',
      () async {
        var authorized = true;
        store = LocalCacheRefreshScheduleRepository(
          cache,
          lock,
          isAuthorized: (_) => authorized,
        );
        await publish('A');
        await store.read('user', 'A');
        authorized = false;
        await expectLater(
          store.read('user', 'A'),
          throwsA(isA<SessionFailure>()),
        );
        authorized = true;
        cache.reads.clear();
        await store.read('user', 'A');
        expect(payloadReads(), hasLength(1));
      },
    );
  });

  test('v1 migrates once and preserves the snapshot without rewriting raw results during listing', () async {
    await store.save(schedule('A'));
    final key = cache.values.keys.firstWhere((key) => key.contains('/job/'));
    final old = (await store.read('user', 'A'))!.toJson();
    old['version'] = 1;
    old['snapshot'] = {
      'data': {
        'queries': {
          'hash': {
            'rows': [1],
          },
        },
      },
      'currentDayPartial': true,
    };
    cache.values[key] = jsonEncode(old);
    final migrated = (await store.list('user')).single;
    expect(migrated.snapshot, isNull);
    expect(migrated.queryKeys, ['hash']);
    expect(migrated.currentDayPartial, isTrue);
    expect((jsonDecode(cache.values[key]!) as Map)['version'], 2);
    cache.reads.clear();
    await store.list('user');
    expect(cache.reads.any((key) => key.contains('/snapshots/')), isFalse);
    expect((await store.read('user', 'A'))!.snapshot, old['snapshot']);
  });
  test('failed metadata publication retains the previous generation', () async {
    await store.save(schedule('A'));
    await store.commit(
      (await store.read('user', 'A'))!,
      const CacheRefreshState(),
      snapshot: {'old': true},
    );
    final before = (await store.read('user', 'A'))!;
    cache.failWriteContaining = '/job/';
    await expectLater(
      store.commit(before, const CacheRefreshState(), snapshot: {'new': true}),
      throwsA(isA<StorageFailure>()),
    );
    expect((await store.read('user', 'A'))!.snapshot, {'old': true});
    expect((await store.read('user', 'A'))!.revision, before.revision);
  });
  test('failed migration leaves the v1 record intact', () async {
    await store.save(schedule('A'));
    final key = cache.values.keys.firstWhere((key) => key.contains('/job/'));
    final old = (await store.read('user', 'A'))!.toJson()
      ..['version'] = 1
      ..['snapshot'] = {'old': true};
    cache.values[key] = jsonEncode(old);
    cache.failWriteContaining = '/snapshots/';
    await expectLater(store.list('user'), throwsA(isA<StorageFailure>()));
    expect(jsonDecode(cache.values[key]!), old);
  });
  test('invalid records are quarantined and do not block valid jobs', () async {
    await store.save(schedule('A'));
    await store.save(schedule('B'));
    final key = cache.values.keys.firstWhere((key) => key.endsWith('/job/A'));
    cache.values[key] = '{invalid';
    final executor = Executor();
    final coordinator = CacheRefreshCoordinator(
      repository: store,
      executor: executor,
      presence: Presence(),
      lock: lock,
      online: () => true,
    );
    addTearDown(coordinator.dispose);
    coordinator.start('user');
    await until(
      () => executor.calls.contains('B') && coordinator.runningIds.isEmpty,
    );
    expect(executor.calls, ['B']);
    expect((await store.read('user', 'A'))!.isQuarantined, isTrue);
    expect(cache.values[key], '{invalid');
    await store.remove('user', 'A');
    expect((await store.list('user')).single.schedule.id, 'B');
  });
  test('normalization deduplicates defaults even when saving outside the controller', () async {
    final first = schedule('A');
    await store.save(first);
    final duplicate = CacheRefreshSchedule(
      id: 'other',
      userId: 'user',
      agentId: 'A',
      reportId: 'productSales',
      filters: {'origem': ' FrenteLoja ', 'page': 1, 'pageSize': 20},
    );
    expect(duplicate.identity, first.identity);
    await expectLater(store.save(duplicate), throwsA(isA<ValidationFailure>()));
    expect(
      schedule(
        'A',
        report: 'purchaseNotes',
        filters: {
          'codEmpresa': 1,
          'codFilial': 1,
          'pageSize': 50,
          'searchTerm': ' ',
        },
      ).filters,
      isEmpty,
    );
    expect(
      schedule('A', report: 'movingAverage', filters: {'codFilial': 1}).filters,
      {'codFilial': 1},
    );
  });
  test(
    'two occupied global slots defer a third coordinator without executing SQL',
    () async {
      await store.save(schedule('C'));
      final occupied = Completer<void>();
      final a = lock.run('capacity-user-0', () => occupied.future);
      final b = lock.run('capacity-user-1', () => occupied.future);
      final executor = Executor();
      var now = DateTime.now();
      final coordinator = CacheRefreshCoordinator(
        repository: store,
        executor: executor,
        presence: Presence(),
        lock: lock,
        online: () => true,
        clock: () => now,
      );
      addTearDown(coordinator.dispose);
      coordinator.start('user');
      for (var attempt = 0; attempt < 100; attempt++) {
        if ((await store.read('user', 'C'))!.state.reason == 'capacity_busy') {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(executor.calls, isEmpty);
      expect((await store.read('user', 'C'))!.state.reason, 'capacity_busy');
      occupied.complete();
      await Future.wait([a, b]);
      now = now.add(const Duration(seconds: 6));
      coordinator.resume();
      await until(
        () => executor.calls.isNotEmpty && coordinator.runningIds.isEmpty,
      );
      expect(executor.calls, ['C']);
    },
  );
}
