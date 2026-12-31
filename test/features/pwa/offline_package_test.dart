import 'dart:async';
import 'dart:convert';

import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/di/injector_user_context.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/pwa/pwa_platform.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/cache_refresh_lock_native.dart';
import 'package:colmeia/features/overview/data/models/overview_model.dart';
import 'package:colmeia/features/overview/domain/entities/overview_payment_kpis.dart';
import 'package:colmeia/features/pwa/application/pwa_package_service.dart';
import 'package:colmeia/features/pwa/data/offline_package_store.dart';
import 'package:colmeia/features/pwa/domain/offline_authorization.dart';
import 'package:colmeia/features/pwa/domain/offline_download_stage.dart';
import 'package:colmeia/features/pwa/domain/offline_package.dart';
import 'package:colmeia/features/pwa/domain/offline_package_exception.dart';
import 'package:colmeia/features/pwa/domain/offline_package_repository.dart';
import 'package:colmeia/features/user_context/data/datasources/user_context_local_datasource.dart';
import 'package:colmeia/features/user_context/data/datasources/user_context_remote_datasource.dart';
import 'package:colmeia/features/user_context/domain/repositories/user_context_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:mocktail/mocktail.dart';

class _Platform extends Mock implements PwaPlatform {}

class _RemoteContext extends Mock implements UserContextRemoteDataSource {}

class _LocalContext extends Mock implements UserContextLocalDataSource {}

Map<String, dynamic> _datasets(String agent, DateTime start, DateTime end) => {
  'context': {
    'userId': 'user',
    'name': 'User',
    'roleLabel': 'User',
    'activeStoreId': 'store',
    'allowedStores': [
      {'id': 'store', 'name': 'Store'},
    ],
    'permissions': ['viewDashboard'],
    'dashboardGrants': <Map<String, dynamic>>[],
  },
  'overview': OverviewModel(
    periodStart: start,
    periodEnd: DateTime(
      end.year,
      end.month,
      end.day + 1,
    ).subtract(const Duration(microseconds: 1)),
    sourceAgentIds: [agent],
    kpis: const OverviewPaymentKpis(
      totalSalesCount: 0,
      totalAmount: 0,
      averageTicket: 0,
      paymentMethodCount: 0,
    ),
    paymentMethods: const [],
    agentRankings: const [],
    userRankings: const [],
  ).toJson(includeDerivedSnapshots: true),
  'salesByBranch': <Map<String, dynamic>>[],
  'includesPartialCurrentDay': true,
};

class _Authorization extends Mock implements OfflineAuthorizationGateway {}

class _CheckedCache extends _Cache implements CheckedAppCacheStore {
  bool failRead = false;
  bool failWrite = false;
  String? rejectedKey;

  @override
  Future<String?> getStringOrThrow(String key) async {
    if (failRead && key.startsWith('pwa/selected/')) {
      throw StateError('Selection read failed');
    }
    return data[key];
  }

  @override
  Future<void> putStringOrThrow({
    required String key,
    required String value,
  }) async {
    if (key == rejectedKey || (failWrite && key.startsWith('pwa/selected/'))) {
      throw StateError('Write rejected');
    }
    data[key] = value;
  }
}

class _Cache implements AppCacheStore {
  final data = <String, String>{};
  bool quota = false;
  bool discardWrites = false;
  bool discardRemovals = false;
  Future<void> Function()? onPackageRead;
  String? failNextRead;
  String? discardKey;
  void Function(String key)? afterWrite;
  @override
  Future<String?> getString(String key) async {
    if (failNextRead == key) {
      failNextRead = null;
      return null;
    }
    final value = data[key];
    if (key.startsWith('pwa/package/')) await onPackageRead?.call();
    return value;
  }

  @override
  Future<void> putString({required String key, required String value}) async {
    if (quota) throw StateError('QuotaExceededError');
    if (discardWrites || key == discardKey) return;
    data[key] = value;
    afterWrite?.call(key);
  }

  @override
  Future<void> removeString(String key) async {
    if (discardRemovals && key.startsWith('pwa/package/')) return;
    data.remove(key);
  }

  @override
  Future<void> clearAll() async {
    data.clear();
  }

  @override
  Future<void> removeKeysWithPrefix(String prefix) async {
    if (discardRemovals) return;
    data.removeWhere((k, _) => k.startsWith(prefix));
  }

  @override
  Future<void> removeKeysWhere({
    required String prefix,
    required bool Function(String key) predicate,
  }) async {
    data.removeWhere((k, _) => k.startsWith(prefix) && predicate(k));
  }
}

void main() {
  final now = DateTime.utc(2026, 10, 26, 12);
  OfflineAuthorization grant({int hours = 24, String agent = 'agent'}) =>
      OfflineAuthorization(
        userId: 'user',
        agentIds: {agent},
        issuedAt: now,
        expiresAt: now.add(Duration(hours: hours)),
      );
  test(
    'authorization expires at the absolute boundary and isolates identities',
    () {
      final lease = grant();
      expect(lease.permits('user', 'agent', now), isTrue);
      expect(lease.permits('other', 'agent', now), isFalse);
      expect(lease.permits('user', 'other', now), isFalse);
      expect(
        lease.permits(
          'user',
          'agent',
          now.subtract(const Duration(seconds: 1)),
        ),
        isFalse,
      );
      expect(
        lease.permits('user', 'agent', now.add(const Duration(hours: 24))),
        isFalse,
      );
      expect(grant(hours: 25).permits('user', 'agent', now), isFalse);
    },
  );
  late _Cache cache;
  late _Platform platform;
  late _Authorization authorization;
  late OfflinePackageStore store;
  late PwaPackageService service;
  late DateTime currentTime;
  late Future<Map<String, dynamic>> Function() load;
  setUp(() {
    currentTime = now;
    cache = _Cache();
    platform = _Platform();
    authorization = _Authorization();
    store = OfflinePackageStore(cache);
    when(() => platform.online).thenReturn(true);
    when(() => platform.withLock(any(), any())).thenAnswer(
      (call) => (call.positionalArguments[1] as Future<void> Function())(),
    );
    when(() => authorization.authorize('agent'))
        .thenAnswer((_) async => grant());
    load = () async => {
      'rows': [1],
    };
    service = PwaPackageService(
      platform: platform,
      store: store,
      cache: cache,
      authorization: authorization,
      loader: (_, agent, start, end, _) async => {
        ..._datasets(agent, start, end),
        ...await load(),
      },
      clock: () => currentTime,
    );
  });
  group('package integrity', () {
    const key = 'pwa/package/user/agent';
    Map<String, dynamic> snapshot() {
      final end = DateTime(2026, 10, 26);
      final start = DateTime(2026, 9, 27);
      return jsonDecode(
        jsonEncode(
          OfflinePackage(
            authorization: grant(),
            agentId: 'agent',
            savedAt: now,
            periodStart: start,
            periodEnd: end,
            datasets: _datasets('agent', start, end),
          ).toJson(),
        ),
      ) as Map<String, dynamic>;
    }

    test('reads a complete existing v1 package with empty reports', () async {
      cache.data[key] = jsonEncode(snapshot());
      expect(
        (await service.read('user', 'agent'))?.datasets['salesByBranch'],
        isEmpty,
      );
    });

    for (final field in [
      'context',
      'overview',
      'salesByBranch',
      'includesPartialCurrentDay',
    ]) {
      test(
        'rejects a package missing $field even without its metadata',
        () async {
          final value = snapshot();
          (value['datasets'] as Map).remove(field);
          (value['datasetMetadata'] as Map).remove(field);
          cache.data[key] = jsonEncode(value);
          cache.data['pwa/selected/user'] = '["agent"]';
          when(() => platform.online).thenReturn(false);
          expect(await service.canRestoreOffline('user'), isFalse);
          expect(() => OfflinePackage.fromJson(value), throwsFormatException);
        },
      );
    }

    for (final entry in <String, Object?>{
      'agentId': 'other',
      'userId': 'other',
      'formatVersion': 2,
      'complete': false,
      'currentDayPartial': false,
      'periodStart': '2026-09-28',
      'periodEnd': '2026-10-25',
      'collectedAt': '2026-10-26T11:59:00.000Z',
      'parameters': {
        'agentIds': ['agent', 'other'],
      },
    }.entries) {
      test('rejects inconsistent ${entry.key} on a single dataset', () {
        final value = snapshot();
        final metadata = value['datasetMetadata'] as Map<String, dynamic>;
        (metadata['overview'] as Map<String, dynamic>)[entry.key] = entry.value;
        expect(() => OfflinePackage.fromJson(value), throwsFormatException);
      });
    }

    Map<String, dynamic> datasets(Map<String, dynamic> json) =>
        json['datasets'] as Map<String, dynamic>;
    Map<String, dynamic> context(Map<String, dynamic> json) =>
        datasets(json)['context'] as Map<String, dynamic>;
    Map<String, dynamic> overview(Map<String, dynamic> json) =>
        datasets(json)['overview'] as Map<String, dynamic>;

    for (final entry in <String, void Function(Map<String, dynamic>)>{
      'missing metadata': (v) => v.remove('datasetMetadata'),
      'missing entry': (v) =>
          (v['datasetMetadata'] as Map).remove('salesByBranch'),
      'wrong period': (v) => v['periodStart'] = v['periodEnd'],
      'wrong user': (v) => context(v)['userId'] = 'other',
      'unauthorized store': (v) => context(v)['activeStoreId'] = 'no',
      'malformed context': (v) => context(v)['name'] = 1,
      'wrong overview scope': (v) => overview(v)['sourceAgentIds'] = ['other'],
      'wrong overview period': (v) =>
          overview(v)['periodEnd'] = v['periodStart'],
      'missing overview section': (v) => overview(v).remove('dailySalesTrend'),
      'partial report': (v) => overview(v)['dailySalesTrendLoadFailed'] = true,
      'corrupt report': (v) => overview(v)['kpis'] = <String, dynamic>{},
      'invalid sales': (v) => datasets(v)['salesByBranch'] = [null],
    }.entries) {
      test('cannot restore a package with ${entry.key}', () async {
        final value = snapshot();
        entry.value(value);
        cache.data[key] = jsonEncode(value);
        expect(await service.read('user', 'agent'), isNull);
      });
    }

    test(
      'a rejected pointer write leaves the existing package readable',
      () async {
        final checked = _CheckedCache();
        final packages = OfflinePackageStore(checked);
        final package = OfflinePackage.fromJson(snapshot());
        await packages.publish(package);
        final original = Map.of(checked.data);
        checked.rejectedKey = key;
        await expectLater(
          packages.publish(package),
          throwsA(isA<OfflinePackageException>()),
        );
        expect(await packages.read('user', 'agent', now), isNotNull);
        expect(checked.data, original);
      },
    );

    test(
      'readers see the previous package until staging is confirmed',
      () async {
        await service.synchronize('user', 'agent');
        load = () async => {
          'rows': [2],
        };
        final verifying = Completer<void>();
        final resume = Completer<void>();
        cache.afterWrite = (written) {
          if (!written.startsWith('pwa/package/')) return;
          cache
            ..afterWrite = null
            ..onPackageRead = () {
              cache.onPackageRead = null;
              verifying.complete();
              return resume.future;
            };
        };
        final publishing = service.synchronize('user', 'agent');
        await verifying.future;
        final before = await service.read('user', 'agent');
        resume.complete();
        await publishing;
        expect(before?.datasets['rows'], [1]);
        expect((await service.read('user', 'agent'))?.datasets['rows'], [2]);
      },
    );

    test(
      'a reader can follow a replacement if its generation was reclaimed',
      () async {
        await service.synchronize('user', 'agent');
        final reading = Completer<void>();
        final resume = Completer<void>();
        cache.onPackageRead = () {
          cache.onPackageRead = null;
          reading.complete();
          return resume.future;
        };
        final pending = service.read('user', 'agent');
        await reading.future;
        load = () async => {
          'rows': [2],
        };
        await service.synchronize('user', 'agent');
        resume.complete();
        expect((await pending)?.datasets['rows'], [2]);
      },
    );

    for (final failPointer in [false, true]) {
      test(
        'confirmation failure preserves active generation (pointer: $failPointer)',
        () async {
          await service.synchronize('user', 'agent');
          final original = Map.of(cache.data);
          load = () async => {
            'rows': [2],
          };
          cache.afterWrite = (written) {
            if (failPointer
                ? written != key
                : !written.startsWith('pwa/package/')) {
              return;
            }
            cache
              ..afterWrite = null
              ..failNextRead = written;
          };
          await expectLater(
            service.synchronize('user', 'agent'),
            throwsA(isA<OfflinePackageException>()),
          );
          final reopened = OfflinePackageStore(cache);
          expect(
            (await reopened.read('user', 'agent', now))?.datasets['rows'],
            [1],
          );
          expect(cache.data, original);
        },
      );
    }

    test('failed validation cannot replace a working package', () async {
      await service.synchronize('user', 'agent');
      load = () async => {'context': null};
      await expectLater(
        service.synchronize('user', 'agent'),
        throwsA(
          isA<OfflinePackageException>().having(
            (e) => e.issue,
            'issue',
            OfflinePackageIssue.incomplete,
          ),
        ),
      );
      expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
    });

    test(
      'does not leave inactive generations after refresh and removal',
      () async {
        await service.synchronize('user', 'agent');
        final count = cache.data.length;
        for (var i = 0; i < 3; i++) {
          await service.synchronize('user', 'agent');
          expect(cache.data.length, count);
        }
        await service.remove('user', 'agent');
        expect(
          cache.data.keys.where((k) => k.startsWith('pwa/package/')),
          isEmpty,
        );
      },
    );
  });

  group('automatic refresh', () {
    test('crossing midnight refreshes a seven-minute-old package', () async {
      currentTime = DateTime.utc(2026, 10, 26, 23, 57);
      await service.synchronize('user', 'agent');
      currentTime = DateTime.utc(2026, 10, 27, 0, 4);
      await service.synchronize('user', 'agent', ifStale: true);
      final current = (await service.read('user', 'agent'))!;
      expect(current.periodStart, DateTime(2026, 9, 28));
      expect(current.periodEnd, DateTime(2026, 10, 27));
      verify(() => authorization.authorize('agent')).called(4);
    });

    test(
      'does not activate data when the grant expires during staging',
      () async {
        await service.synchronize('user', 'agent');
        final previous = Map.of(cache.data);
        when(() => authorization.authorize('agent'))
            .thenAnswer((_) async => grant(hours: 1));
        cache.afterWrite = (written) {
          if (written.startsWith('pwa/package/')) {
            currentTime = now.add(const Duration(hours: 1));
          }
        };
        await expectLater(
          service.synchronize('user', 'agent'),
          throwsA(
            isA<OfflinePackageException>().having(
              (error) => error.issue,
              'issue',
              OfflinePackageIssue.authorizationExpired,
            ),
          ),
        );
        expect(cache.data, previous);
        expect(await service.read('user', 'agent'), isNotNull);
      },
    );

    test('skips a fresh package until exactly fifteen minutes', () async {
      await service.synchronize('user', 'agent');
      clearInteractions(authorization);
      currentTime = now.add(const Duration(minutes: 14, seconds: 59));
      await service.synchronize('user', 'agent', ifStale: true);
      verifyNever(() => authorization.authorize('agent'));
      currentTime = now.add(const Duration(minutes: 15));
      await service.synchronize('user', 'agent', ifStale: true);
      verify(() => authorization.authorize('agent')).called(2);
    });

    test(
      'an expired grant cannot skip a refresh even on the same day',
      () async {
        when(() => authorization.authorize('agent')).thenAnswer(
          (_) async => OfflineAuthorization(
            userId: 'user',
            agentIds: {'agent'},
            issuedAt: now,
            expiresAt: now.add(const Duration(minutes: 3)),
          ),
        );
        await service.synchronize('user', 'agent');
        when(() => authorization.authorize('agent'))
            .thenAnswer((_) async => grant());
        currentTime = now.add(const Duration(minutes: 3));
        await service.synchronize('user', 'agent', ifStale: true);
        expect((await service.read('user', 'agent'))?.savedAt, currentTime);
      },
    );
  });

  for (final hasValidPackage in [true, false]) {
    test(
      'offline context skips invalid packages without a remote call (valid: $hasValidPackage)',
      () async {
        final remote = _RemoteContext();
        final local = _LocalContext();
        when(() => local.readActiveStoreId('user'))
            .thenAnswer((_) async => null);
        final locator = GetIt.asNewInstance()
          ..registerSingleton<PwaPackageService>(service)
          ..registerSingleton<UserContextLocalDataSource>(local)
          ..registerSingleton<UserContextRemoteDataSource>(remote);
        addTearDown(locator.reset);
        registerInjectorUserContext(locator);
        if (hasValidPackage) await service.synchronize('user', 'agent');
        cache.data['pwa/selected/user'] = '["missing","agent"]';
        cache.data['pwa/package/user/missing'] = '{"version":1}';
        when(() => platform.online).thenReturn(false);
        final result = await locator<UserContextRepository>().loadUserContext(
          userId: 'user',
        );
        if (hasValidPackage) {
          expect(result.getOrThrow().isValidFor('user'), isTrue);
        } else {
          expect(result.exceptionOrNull(), isA<ValidationFailure>());
        }
        verifyNever(() => remote.loadUserContext(userId: 'user'));
      },
    );
  }

  group('offline selection', () {
    const packageKey = 'pwa/package/user/agent';
    const selectionKey = 'pwa/selected/user';
    Matcher issue(OfflinePackageIssue expected) => throwsA(
      isA<OfflinePackageException>().having(
        (error) => error.issue,
        'issue',
        expected,
      ),
    );

    Future<void> saveOtherStore() async {
      when(() => authorization.authorize('other'))
          .thenAnswer((_) async => grant(agent: 'other'));
      await service.synchronize('user', 'other');
    }

    test(
      'a failed first publication leaves no automatic refresh entry',
      () async {
        await saveOtherStore();
        cache.discardKey = packageKey;

        await expectLater(
          service.synchronize('user', 'agent'),
          issue(OfflinePackageIssue.storageUnavailable),
        );

        expect(await service.selectedAgents('user'), ['other']);
        expect(await service.read('user', 'agent'), isNull);
        expect(await service.read('user', 'other'), isNotNull);
        cache.discardKey = null;
        await service.synchronize('user', 'agent');
        expect(await service.selectedAgents('user'), ['agent', 'other']);
      },
    );

    test('a store is only selected after its package is saved', () async {
      bool? savedWhenSelected;
      cache.afterWrite = (key) {
        if (key == selectionKey) {
          savedWhenSelected = cache.data.containsKey(packageKey);
        }
      };

      await service.synchronize('user', 'agent');

      expect(savedWhenSelected, isTrue);
    });

    test(
      'revocation removes only the affected store from automatic refresh',
      () async {
        await saveOtherStore();
        await service.synchronize('user', 'agent');
        when(() => authorization.authorize('agent')).thenThrow(
          const AuthorizationFailure(
            message: 'revoked',
            userMessage: 'revoked',
          ),
        );

        await expectLater(
          service.synchronize('user', 'agent'),
          throwsA(isA<AuthorizationFailure>()),
        );

        expect(await service.read('user', 'agent'), isNull);
        expect(await service.selectedAgents('user'), ['other']);
        expect(await service.read('user', 'other'), isNotNull);
      },
    );

    test('should block a package and deselect it when deletion is silently discarded', () async {
      await saveOtherStore();
      await service.synchronize('user', 'agent');
      cache.discardRemovals = true;

      await expectLater(
        service.remove('user', 'agent'),
        issue(OfflinePackageIssue.storageUnavailable),
      );

      expect(await service.read('user', 'agent'), isNull);
      expect(await store.read('user', 'agent', now), isNull);
      expect(await service.selectedAgents('user'), ['other']);
      expect(await service.read('user', 'other'), isNotNull);
      cache.discardRemovals = false;
      await service.synchronize('user', 'agent');
      expect(await service.read('user', 'agent'), isNotNull);
    });

    test(
      'should keep the denial when authorization and package cleanup both fail',
      () async {
        await service.synchronize('user', 'agent');
        cache.discardRemovals = true;
        when(() => authorization.authorize('agent')).thenThrow(
          const AuthorizationFailure(message: 'revoked'),
        );

        await expectLater(
          service.synchronize('user', 'agent'),
          throwsA(isA<AuthorizationFailure>()),
        );
        expect(await service.read('user', 'agent'), isNull);
        when(() => platform.online).thenReturn(false);
        expect(await service.canRestoreOffline('user'), isFalse);
      },
    );

    test(
      'should block the user and clear selections when a bulk deletion is lost',
      () async {
        await service.synchronize('user', 'agent');
        cache.discardRemovals = true;
        await expectLater(
          service.clearUser('user'),
          issue(OfflinePackageIssue.storageUnavailable),
        );
        expect(await service.selectedAgents('user'), isEmpty);
        expect(await service.read('user', 'agent'), isNull);
        cache.discardRemovals = false;
        await service.clearUser('user');
        expect(cache.data[packageKey], isNull);
      },
    );

    test(
      'should keep revoked data blocked when the removal lock fails',
      () async {
        await service.synchronize('user', 'agent');
        when(() => platform.withLock(any(), any()))
            .thenThrow(StateError('lock failed'));
        await expectLater(service.remove('user', 'agent'), throwsStateError);
        expect(await service.read('user', 'agent'), isNull);
        when(() => platform.online).thenReturn(false);
        expect(await service.canRestoreOffline('user'), isFalse);
      },
    );

    test(
      'should invalidate the session even when clearing offline packages fails',
      () async {
        await service.synchronize('user', 'agent');
        cache.discardRemovals = true;
        var revoked = false;
        final packages = PwaPackageService(
          platform: platform,
          store: store,
          cache: cache,
          authorization: authorization,
          loader: (_, agent, start, end, _) async =>
              _datasets(agent, start, end),
          clock: () => now,
          onRevoked: () => revoked = true,
        );
        when(() => authorization.authorize('agent')).thenThrow(
          const SessionFailure(message: 'revoked'),
        );
        await expectLater(
          packages.synchronize('user', 'agent'),
          throwsA(isA<SessionFailure>()),
        );
        expect(revoked, isTrue);
        expect(await packages.read('user', 'agent'), isNull);
      },
    );

    for (final action in ['expiry', 'logout', 'remove', 'clear']) {
      test(
        'should reject in-flight package and restore reads after $action',
        () async {
          await service.synchronize('user', 'agent');
          when(() => platform.online).thenReturn(false);
          final ready = Completer<void>();
          final resume = Completer<void>();
          var count = 0;
          cache.onPackageRead = () {
            if (++count == 2) ready.complete();
            return resume.future;
          };
          final reading = service.read('user', 'agent');
          final restoring = service.canRestoreOffline('user');
          await ready.future;
          cache.onPackageRead = null;
          switch (action) {
            case 'expiry':
              currentTime = grant().expiresAt;
            case 'logout':
              service.invalidateSession();
            case 'remove':
              await service.remove('user', 'agent');
            case 'clear':
              await service.clearUser('user');
          }
          resume.complete();
          expect(await reading, isNull);
          expect(await restoring, isFalse);
        },
      );
    }

    test(
      'manual removal keeps other selections and permits a new download',
      () async {
        await saveOtherStore();
        await service.synchronize('user', 'agent');

        await service.remove('user', 'agent');

        expect(await service.read('user', 'agent'), isNull);
        expect(await service.selectedAgents('user'), ['other']);
        await service.synchronize('user', 'agent');
        expect(await service.selectedAgents('user'), ['agent', 'other']);
      },
    );

    for (final key in [packageKey, selectionKey]) {
      test(
        'cancelling the first download while writing $key preserves other stores',
        () async {
          await saveOtherStore();
          cache.afterWrite = (writtenKey) {
            if (writtenKey != key) return;
            cache.afterWrite = null;
            service.cancel(agentId: 'agent');
          };

          await expectLater(
            service.synchronize('user', 'agent'),
            issue(OfflinePackageIssue.cancelled),
          );

          expect(await service.selectedAgents('user'), ['other']);
          expect(await service.read('user', 'agent'), isNull);
          expect(await service.read('user', 'other'), isNotNull);
        },
      );
    }

    test('a failed selection write leaves no unselected package', () async {
      await saveOtherStore();
      cache.discardKey = selectionKey;

      await expectLater(
        service.synchronize('user', 'agent'),
        issue(OfflinePackageIssue.storageUnavailable),
      );

      expect(await service.selectedAgents('user'), ['other']);
      expect(await service.read('user', 'agent'), isNull);
    });

    test('cancelling the only selection rolls back both writes', () async {
      cache.afterWrite = (key) {
        if (key == selectionKey) service.cancel();
      };

      await expectLater(
        service.synchronize('user', 'agent'),
        issue(OfflinePackageIssue.cancelled),
      );

      expect(await service.selectedAgents('user'), isEmpty);
      expect(await service.read('user', 'agent'), isNull);
      expect(cache.data, isEmpty);
    });

    test('an invalid selection cannot replace an existing package', () async {
      await service.synchronize('user', 'agent');
      cache.data[selectionKey] = '["other",null]';
      load = () async => {
        'rows': [2],
      };

      await expectLater(
        service.synchronize('user', 'agent'),
        issue(OfflinePackageIssue.storageUnavailable),
      );

      expect(cache.data[selectionKey], '["other",null]');
      expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
    });

    for (final operation in ['read', 'write']) {
      test(
        'a checked selection $operation error preserves the other stores',
        () async {
          final checked = _CheckedCache()
            ..data[selectionKey] = '["other"]'
            ..failRead = operation == 'read'
            ..failWrite = operation == 'write';
          final packages = PwaPackageService(
            platform: platform,
            store: OfflinePackageStore(checked),
            cache: checked,
            authorization: authorization,
            loader: (_, agent, start, end, _) async =>
                _datasets(agent, start, end),
            clock: () => now,
          );

          await expectLater(
            packages.synchronize('user', 'agent'),
            issue(OfflinePackageIssue.storageUnavailable),
          );

          expect(await packages.selectedAgents('user'), ['other']);
          expect(await packages.read('user', 'agent'), isNull);
        },
      );
    }

    test(
      'a failed refresh keeps the selection and the previous package',
      () async {
        await service.synchronize('user', 'agent');
        cache.discardKey = packageKey;
        load = () async => {
          'rows': [2],
        };

        await expectLater(
          service.synchronize('user', 'agent'),
          issue(OfflinePackageIssue.storageUnavailable),
        );

        expect(await service.selectedAgents('user'), ['agent']);
        expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
      },
    );
  });

  test(
    'cancellation during publication restores the previous generation',
    () async {
      await service.synchronize('user', 'agent');
      load = () async => {
        'rows': [2],
      };
      cache.afterWrite = (key) {
        if (!key.startsWith('pwa/package/')) return;
        cache.afterWrite = null;
        service.cancel();
      };
      await expectLater(
        service.synchronize('user', 'agent'),
        throwsA(isA<OfflinePackageException>()),
      );
      expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
      expect(await service.selectedAgents('user'), ['agent']);
    },
  );
  test(
    'logout in another tab cannot restore a previous private generation',
    () async {
      await service.synchronize('user', 'agent');
      load = () async => {
        'rows': [2],
      };
      cache.afterWrite = (key) {
        if (!key.startsWith('pwa/package/')) return;
        cache.afterWrite = null;
        service.invalidateSession();
      };
      await expectLater(
        service.synchronize('user', 'agent'),
        throwsA(isA<OfflinePackageException>()),
      );
      expect(await service.read('user', 'agent'), isNull);
    },
  );
  test(
    'best-effort cache write failures cannot masquerade as saved packages',
    () async {
      await service.synchronize('user', 'agent');
      cache.discardWrites = true;
      load = () async => {
        'rows': [2],
      };
      await expectLater(
        service.synchronize('user', 'agent'),
        throwsA(isA<OfflinePackageException>()),
      );
      expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
    },
  );
  test('invalid or future formats remain stored but cannot be read', () async {
    for (final raw in ['[]', '{"version":999}', 'invalid']) {
      cache.data['pwa/package/user/agent'] = raw;
      expect(await service.read('user', 'agent'), isNull);
      expect(cache.data['pwa/package/user/agent'], raw);
    }
  });
  test(
    'cancelled downloads preserve the previously published generation',
    () async {
      await service.synchronize('user', 'agent');
      final gate = Completer<Map<String, dynamic>>();
      load = () => gate.future;
      final failure = expectLater(
        service.synchronize('user', 'agent'),
        throwsA(isA<OfflinePackageException>()),
      );
      await Future<void>.delayed(Duration.zero);
      service.cancel();
      gate.complete({
        'rows': [2],
      });
      await failure;
      expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
    },
  );
  test('reports download stages in order before publication', () async {
    final stages = <OfflineDownloadStage>[];
    await service.synchronize('user', 'agent', onProgress: stages.add);
    expect(stages, OfflineDownloadStage.values);
    expect(await service.read('user', 'agent'), isNotNull);
  });
  test(
    'cancellation before lock acquisition never contacts authorization',
    () async {
      when(() => platform.withLock(any(), any())).thenAnswer((call) async {
        service.cancel();
        await (call.positionalArguments[1] as Future<void> Function())();
      });
      await expectLater(
        service.synchronize('user', 'agent'),
        throwsA(isA<OfflinePackageException>()),
      );
      verifyNever(() => authorization.authorize(any()));
      expect(await service.read('user', 'agent'), isNull);
    },
  );
  test('publishes all data together and refuses another user', () async {
    await service.synchronize('user', 'agent');
    expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
    expect(await service.read('other', 'agent'), isNull);
    expect(await service.selectedAgents('user'), ['agent']);
  });
  test(
    'quota and interrupted download preserve the previous generation',
    () async {
      await service.synchronize('user', 'agent');
      cache.quota = true;
      load = () async => {
        'rows': [2],
      };
      await expectLater(service.synchronize('user', 'agent'), throwsStateError);
      expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
      cache.quota = false;
      load = () => Future.error(StateError('disconnected'));
      await expectLater(service.synchronize('user', 'agent'), throwsStateError);
      expect((await service.read('user', 'agent'))?.datasets['rows'], [1]);
    },
  );
  test(
    'logout cancels an in-flight generation and removes private data',
    () async {
      await service.synchronize('user', 'agent');
      final gate = Completer<Map<String, dynamic>>();
      load = () => gate.future;
      final operation = service.synchronize('user', 'agent');
      final failure = expectLater(
        operation,
        throwsA(isA<OfflinePackageException>()),
      );
      await Future<void>.delayed(Duration.zero);
      await service.clearUser('user');
      gate.complete({
        'rows': [2],
      });
      await failure;
      expect(await service.read('user', 'agent'), isNull);
      expect(await service.selectedAgents('user'), isEmpty);
    },
  );
  test('selection cleanup errors do not hide a confirmed revocation', () async {
    await service.synchronize('user', 'agent');
    cache.discardKey = 'pwa/selected/user';
    when(() => authorization.authorize('agent')).thenThrow(
      const AuthorizationFailure(message: 'revoked', userMessage: 'revoked'),
    );

    await expectLater(
      service.synchronize('user', 'agent'),
      throwsA(isA<AuthorizationFailure>()),
    );

    expect(await service.read('user', 'agent'), isNull);
  });
  test(
    'should not query after cancellation while authorization is pending',
    () async {
      final entered = Completer<void>();
      final pending = Completer<OfflineAuthorization>();
      when(() => authorization.authorize('agent')).thenAnswer((_) {
        entered.complete();
        return pending.future;
      });
      var queries = 0;
      load = () async {
        queries++;
        return {
          'rows': [1],
        };
      };
      final operation = service.synchronize('user', 'agent');
      final failure = expectLater(
        operation,
        throwsA(
          isA<OfflinePackageException>().having(
            (e) => e.issue,
            'issue',
            OfflinePackageIssue.cancelled,
          ),
        ),
      );
      await entered.future;
      service.cancel();
      pending.complete(grant());
      await failure;
      expect(queries, 0);
      expect(await service.selectedAgents('user'), isEmpty);
      expect(await service.read('user', 'agent'), isNull);
    },
  );
  test('offline reads never authorize or query remote sources', () async {
    await service.synchronize('user', 'agent');
    clearInteractions(authorization);
    when(() => platform.online).thenReturn(false);
    expect(await service.canRestoreOffline('user'), isTrue);
    await expectLater(
      service.synchronize('user', 'agent'),
      throwsA(isA<OfflinePackageException>()),
    );
    verifyNever(() => authorization.authorize(any()));
  });
  test(
    'cancelling agent A preserves independent agent B publication',
    () async {
      final waiting = Completer<void>();
      final entered = Completer<void>();
      when(() => authorization.authorize(any())).thenAnswer(
        (_) async => OfflineAuthorization(
          userId: 'user',
          agentIds: {'A', 'B'},
          issuedAt: now,
          expiresAt: now.add(const Duration(hours: 24)),
        ),
      );
      final concurrent = PwaPackageService(
        platform: platform,
        store: store,
        cache: cache,
        authorization: authorization,
        clock: () => now,
        selectionLock: LocalCacheRefreshLock(),
        loader: (_, agent, start, end, _) async {
          if (agent == 'A') {
            entered.complete();
            await waiting.future;
          }
          return {
            ..._datasets(agent, start, end),
            'rows': [agent],
          };
        },
      );
      final first = concurrent.synchronize('user', 'A');
      final cancelled = expectLater(
        first,
        throwsA(isA<OfflinePackageException>()),
      );
      await entered.future;
      await concurrent.synchronize('user', 'B');
      concurrent.cancel(agentId: 'A');
      waiting.complete();
      await cancelled;
      expect(await concurrent.read('user', 'A'), isNull);
      expect((await concurrent.read('user', 'B'))!.datasets['rows'], ['B']);
      expect(await concurrent.selectedAgents('user'), ['B']);
    },
  );
}
