import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/cache/hive_app_cache_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:mocktail/mocktail.dart';

class _Box extends Mock implements Box<String> {}

void main() {
  late _Box box;
  late HiveAppCacheStore cache;

  setUp(() {
    box = _Box();
    cache = HiveAppCacheStore(box);
  });

  test(
    'should report unconfirmed private deletions when Hive retains keys',
    () async {
      when(() => box.delete('u:a')).thenAnswer((_) async {});
      when(() => box.containsKey('u:a')).thenReturn(true);
      when(() => box.keys).thenReturn(['u:a', 'u:b', 'other:a']);
      when(() => box.deleteAll(any())).thenAnswer((_) async {});
      when(box.clear).thenAnswer((_) async => 0);
      when(() => box.isNotEmpty).thenReturn(true);

      await expectLater(cache.purgeKey('u:a'), throwsStateError);
      await expectLater(
        cache.purgeMatching('u:', predicate: (key) => key.endsWith(':a')),
        throwsStateError,
      );
      verify(() => box.deleteAll(['u:a'])).called(1);
      await expectLater(cache.clearAllOrThrow(), throwsStateError);
    },
  );

  test(
    'should surface the original storage failure during a private purge',
    () async {
      final failure = StateError('unavailable');
      when(() => box.delete('u:a')).thenThrow(failure);
      when(() => box.keys).thenThrow(failure);
      when(box.clear).thenThrow(failure);

      await expectLater(cache.purgeKey('u:a'), throwsA(same(failure)));
      await expectLater(cache.purgeMatching('u:'), throwsA(same(failure)));
      await expectLater(cache.clearAllOrThrow(), throwsA(same(failure)));
    },
  );
}
