import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/cache/indexed_db_app_cache_store.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:idb_shim/idb_shim.dart';
import 'package:mocktail/mocktail.dart';

class _UnavailableFactory extends Mock implements IdbFactory {}

void main() {
  late IdbFactory factory;
  late IndexedDbAppCacheStore first;
  late IndexedDbAppCacheStore second;

  setUp(() {
    factory = kIsWeb
        ? idbFactoryWeb.sandbox(
            path: 'cache-test-${DateTime.now().microsecondsSinceEpoch}',
          )
        : newIdbFactoryMemory();
    first = IndexedDbAppCacheStore(factory);
    second = IndexedDbAppCacheStore(factory);
  });
  tearDown(() async {
    await first.close();
    await second.close();
    await factory.deleteDatabase(IndexedDbAppCacheStore.databaseName);
  });

  test(
    'reads committed updates and deletions from another connection',
    () async {
      await first.putString(key: 'user:report', value: 'old');
      expect(await second.getString('user:report'), 'old');
      await first.putString(key: 'user:report', value: 'new');
      expect(await second.getString('user:report'), 'new');
      await first.removeString('user:report');
      expect(await second.getString('user:report'), isNull);
    },
  );

  test(
    'clears values in all connections without deleting the database',
    () async {
      await first.putString(key: 'user:a', value: 'a');
      expect(await second.getString('user:a'), 'a');
      await first.clearAll();
      expect(await second.getString('user:a'), isNull);
      await second.putString(key: 'user:b', value: 'b');
      expect(await first.getString('user:b'), 'b');
    },
  );

  test('batched reads see committed changes from other connections and omit misses', () async {
    const keys = ['user:b', 'missing', 'user:a', 'user:b'];
    await first.putString(key: 'user:a', value: 'one');
    await first.putString(key: 'user:b', value: 'two');
    expect(await second.getStrings(keys), {'user:b': 'two', 'user:a': 'one'});
    await first.removeString('user:b');
    await first.putString(key: 'user:a', value: 'new');
    expect(await second.getStrings(keys), {'user:a': 'new'});
    await first.clearAll();
    expect(await second.getStrings(keys), isEmpty);
  });

  test(
    'non-string values do not hide neighboring strings in the same batch',
    () async {
      await first.putString(key: 'good', value: 'ok');
      final db = await factory.open(IndexedDbAppCacheStore.databaseName);
      addTearDown(db.close);
      const box = IndexedDbAppCacheStore.objectStoreName;
      final tx = db.transaction(box, idbModeReadWrite);
      await tx.objectStore(box).put(42, 'bad');
      await tx.completed;
      expect(await second.getStrings(['bad', 'good']), {'good': 'ok'});
    },
  );

  test(
    'an empty batch skips opening storage and a failed open can be retried',
    () async {
      await first.putString(key: 'a', value: 'committed');
      var opens = 0;
      final cache = IndexedDbAppCacheStore.lazy(() {
        if (++opens == 1) throw StateError('storage unavailable');
        return factory;
      });
      addTearDown(cache.close);
      expect(await cache.getStrings([]), isEmpty);
      expect(opens, 0);
      expect(await cache.getStrings(['a']), isEmpty);
      expect(await cache.getStrings(['a']), {'a': 'committed'});
      expect(opens, 2);
    },
  );

  test('prefix and predicate removals preserve unrelated users', () async {
    for (final key in ['a:keep', 'a:drop', 'b:drop']) {
      await first.putString(key: key, value: key);
    }
    await second.removeKeysWhere(
      prefix: 'a:',
      predicate: (key) => key.endsWith('drop'),
    );
    expect(await first.getString('a:drop'), isNull);
    expect(await first.getString('a:keep'), 'a:keep');
    await second.removeKeysWithPrefix('');
    expect(await first.getString('b:drop'), 'b:drop');
    await second.removeKeysWithPrefix('a:');
    expect(await first.getString('a:keep'), isNull);
    expect(await first.getString('b:drop'), 'b:drop');
  });

  test(
    'prefix range includes Unicode boundaries and excludes neighbors',
    () async {
      for (final key in [
        'a',
        'a\uffff',
        'a\ufffftail',
        'b',
        '\uffff',
        '\ufffftail',
      ]) {
        await first.putString(key: key, value: key);
      }
      await first.removeKeysWithPrefix('a');
      expect(await second.getString('a'), isNull);
      expect(await second.getString('a\uffff'), isNull);
      expect(await second.getString('a\ufffftail'), isNull);
      expect(await second.getString('b'), 'b');
      await first.removeKeysWithPrefix('\uffff');
      expect(await second.getString('\uffff'), isNull);
      expect(await second.getString('\ufffftail'), isNull);
      expect(await second.getString('b'), 'b');
    },
  );

  test('opens the existing Hive Web string-box schema', () async {
    final database = await factory.open(
      'app_kv_cache',
      version: 1,
      onUpgradeNeeded: (event) => event.database.createObjectStore('box'),
    );
    final transaction = database.transaction('box', idbModeReadWrite);
    await transaction.objectStore('box').put('legacy payload', 'legacy');
    await transaction.completed;
    database.close();
    expect(await first.getString('legacy'), 'legacy payload');
  });

  test(
    'blocked IndexedDB getter does not prevent cache construction',
    () async {
      final cache = IndexedDbAppCacheStore.lazy(
        () =>
            throw StateError('SecurityError while accessing window.indexedDB'),
      );
      addTearDown(cache.close);
      expect(await cache.getString('key'), isNull);
      await cache.putString(key: 'key', value: 'value');
    },
  );

  test(
    'should commit targeted private purges before another connection reads',
    () async {
      for (final key in ['u:a:1', 'u:a:2', 'u:b:1', 'user:a:1']) {
        await first.putStringOrThrow(key: key, value: key);
      }
      await first.purgeMatching('u:a:', predicate: (key) => key.endsWith('1'));
      expect(await second.getStringOrThrow('u:a:1'), isNull);
      expect(await second.getStringOrThrow('u:a:2'), 'u:a:2');
      await first.purgeMatching('u:a:');
      expect(await second.getStringOrThrow('u:a:2'), isNull);
      expect(await second.getStringOrThrow('u:b:1'), 'u:b:1');
      await first.purgeKey('u:b:1');
      expect(await second.getStringOrThrow('u:b:1'), isNull);
      expect(await second.getStringOrThrow('user:a:1'), 'user:a:1');
      await first.clearAllOrThrow();
      expect(await second.getStringOrThrow('user:a:1'), isNull);
    },
  );

  test(
    'should report failed private purges when storage is unavailable',
    () async {
      final cache = IndexedDbAppCacheStore.lazy(
        () => throw StateError('blocked'),
      );
      addTearDown(cache.close);
      await expectLater(cache.purgeKey('u:a'), throwsStateError);
      await expectLater(cache.purgeMatching('u:'), throwsStateError);
      await expectLater(cache.clearAllOrThrow(), throwsStateError);
    },
  );

  test('unavailable browser storage does not fail a cache operation', () async {
    final unavailable = _UnavailableFactory();
    when(
      () => unavailable.open(
        any(),
        onUpgradeNeeded: any(named: 'onUpgradeNeeded'),
      ),
    ).thenAnswer((_) async => throw StateError('IndexedDB blocked'));
    final cache = IndexedDbAppCacheStore(unavailable);
    addTearDown(cache.close);
    expect(await cache.getString('key'), isNull);
    await cache.putString(key: 'key', value: 'value');
    await cache.clearAll();
  });
}
