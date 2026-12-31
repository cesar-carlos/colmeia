import 'dart:async';
import 'dart:convert';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_diario_vendas_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/facts/hive_agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching/caching_resumo_total_diario_vendas_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_cache_invalidate_scope.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/resumo_total_diario_vendas_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:result_dart/result_dart.dart';

import '../../facts/memory_agent_query_facts_store.dart';

void main() {
  const strategy = ResumoTotalDiarioVendasCacheStrategy();
  final clock = DateTime(2026, 6, 3);

  group('CachingResumoTotalDiarioVendasRepositoryImpl', () {
    late _FakeDelegate fakeDelegate;
    late CachingResumoTotalDiarioVendasRepositoryImpl cachingRepo;

    setUp(() {
      fakeDelegate = _FakeDelegate();
      cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
        delegate: fakeDelegate,
        factsStore: memoryAgentQueryFactsStore(),
        clock: () => clock,
      );
    });

    for (final policy in AgentQueryLoadPolicy.values) {
      test(
        'rejects reversed dates before planning with ${policy.name}',
        () async {
          var clockReads = 0;
          final repository = CachingResumoTotalDiarioVendasRepositoryImpl(
            delegate: fakeDelegate,
            factsStore: memoryAgentQueryFactsStore(),
            clock: () {
              clockReads++;
              return clock;
            },
            useExecuteBatchForBuckets: false,
          );
          final result = await repository.load(
            userId: 'u1',
            agentId: ' a1 ',
            filter: ResumoTotalDiarioVendasFilter(
              dataVendaInicio: DateTime(2026, 6, 2),
              dataVendaFim: DateTime(2026, 6),
            ),
            cachePolicy: policy,
          );

          final failure = result.exceptionOrNull();
          expect(failure, isA<ValidationFailure>());
          expect(
            failure!.message,
            'dataVendaFim must be on or after dataVendaInicio',
          );
          expect(failure.context['operation'], 'loadResumoTotalDiarioVendas');
          expect(failure.context['agentId'], 'a1');
          expect(clockReads, 0);
          expect(fakeDelegate.loadCount, 0);
        },
      );
    }

    test('cancellation takes precedence over invalid dates', () async {
      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6, 2),
          dataVendaFim: DateTime(2026, 6),
        ),
        cancelScope: AgentQueriesCancelScope()..cancelAll(),
      );

      expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
      expect(fakeDelegate.loadCount, 0);
    });

    test(
      'a valid calendar day with no sales still returns an empty success',
      () async {
        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: ResumoTotalDiarioVendasFilter(
            dataVendaInicio: DateTime(2026, 6, 1, 18),
            dataVendaFim: DateTime(2026, 6, 1, 9),
          ),
        );

        expect(result.getOrThrow(), isEmpty);
        expect(fakeDelegate.loadCount, 1);
      },
    );

    for (final newerFirst in [false, true]) {
      test(
        'should retain the latest refresh when the ${newerFirst ? 'newer' : 'older'} request finishes first',
        () async {
          final day = DateTime(2026, 6);
          final filter = ResumoTotalDiarioVendasFilter(
            dataVendaInicio: day,
            dataVendaFim: day,
          );
          final started = [Completer<void>(), Completer<void>()];
          final release = [Completer<void>(), Completer<void>()];
          fakeDelegate.onLoad = () async {
            final index = fakeDelegate.loadCount - 1;
            started[index].complete();
            await release[index].future;
            fakeDelegate.rows = [
              ResumoTotalDiarioVendasRow(
                codEmpresa: 1,
                codFilial: 1,
                dataVenda: day,
                qtdVendas: 1,
                valorTotalDiarioVenda: (index + 1) * 100.0,
              ),
            ];
          };
          Future<AppResult<List<ResumoTotalDiarioVendasRow>>> refresh() =>
              cachingRepo.load(
                userId: 'u1',
                agentId: 'a1',
                filter: filter,
                cachePolicy: AgentQueryLoadPolicy.forceRefresh,
              );

          final older = refresh();
          await started.first.future;
          final newer = refresh();
          await started.last.future;
          final pending = [older, newer];
          for (final index in newerFirst ? [1, 0] : [0, 1]) {
            release[index].complete();
            final response = await pending[index];
            expect(
              response.getOrThrow().single.valorTotalDiarioVenda,
              (index + 1) * 100,
            );
          }
          fakeDelegate.onLoad = null;
          final cached = await cachingRepo.load(
            userId: 'u1',
            agentId: 'a1',
            filter: filter,
          );
          expect(cached.getOrThrow().single.valorTotalDiarioVenda, 200);
          expect(fakeDelegate.loadCount, 2);
        },
      );
    }

    for (final days in [1, 2]) {
      for (final action in [
        'cancellation',
        'repository',
        'fact kind',
        'logout',
      ]) {
        final cancel = action == 'cancellation';
        test(
          'should prevent late $days-day writes after $action',
          () async {
            final started = Completer<void>();
            final release = Completer<void>();
            fakeDelegate
              ..onLoad = () async {
                if (!started.isCompleted) started.complete();
                await release.future;
              }
              ..rows = [
                for (var day = 1; day <= days; day++)
                  ResumoTotalDiarioVendasRow(
                    codEmpresa: 1,
                    codFilial: 1,
                    dataVenda: DateTime(2026, 6, day),
                    qtdVendas: day,
                    valorTotalDiarioVenda: day.toDouble(),
                  ),
              ];
            final filter = ResumoTotalDiarioVendasFilter(
              dataVendaInicio: DateTime(2026, 6),
              dataVendaFim: DateTime(2026, 6, days, 23, 59, 59),
            );
            final scope = AgentQueriesCancelScope();
            final pending = cachingRepo.load(
              userId: 'u1',
              agentId: 'a1',
              filter: filter,
              cancelScope: scope,
            );
            await started.future;
            if (cancel) {
              scope.cancelAll();
            } else if (action == 'fact kind') {
              await cachingRepo.factsStore.removeMatchingFactKind(
                userId: 'u1',
                factKind: AgentQueryFactKind.dailySales,
              );
            } else if (action == 'logout') {
              await cachingRepo.factsStore.invalidatePendingWrites();
            } else {
              await cachingRepo.invalidateCache(
                const AgentQueryCacheInvalidateUser(userId: 'u1'),
              );
            }
            release.complete();
            final result = await pending;
            if (cancel) {
              expect(
                result.exceptionOrNull(),
                isA<OperationCancelledFailure>(),
              );
            } else {
              expect(result.isSuccess(), isTrue);
            }
            for (var day = 1; day <= days; day++) {
              expect(
                await cachingRepo.factsStore.readPayload(
                  storageKey: strategy.storageKey(
                    userId: 'u1',
                    agentId: 'a1',
                    bucketId: '2026-06-0$day',
                    rangeFilter: filter,
                  ),
                  expectedSchemaVersion: strategy.schemaVersion,
                ),
                isNull,
              );
            }
            fakeDelegate.onLoad = null;
            await cachingRepo.load(userId: 'u1', agentId: 'a1', filter: filter);
            expect(
              await cachingRepo.factsStore.readPayload(
                storageKey: strategy.storageKey(
                  userId: 'u1',
                  agentId: 'a1',
                  bucketId: '2026-06-01',
                  rangeFilter: filter,
                ),
                expectedSchemaVersion: strategy.schemaVersion,
              ),
              isNotNull,
            );
          },
        );
      }
    }

    test(
      'should cancel a mixed result when its cache hit is revoked during SQL',
      () async {
        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6),
          dataVendaFim: DateTime(2026, 6, 2),
        );
        final key = strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-06-01',
          rangeFilter: filter,
        );
        await cachingRepo.factsStore.writePayload(
          storageKey: key,
          payload: strategy.encodePayload([
            ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: DateTime(2026, 6),
              qtdVendas: 1,
              valorTotalDiarioVenda: 10,
            ),
          ]),
          schemaVersion: strategy.schemaVersion,
        );
        fakeDelegate.onLoad = () => cachingRepo.factsStore.removeKey(key);
        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );
        expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
      },
    );

    test(
      'defaultLoad reads closed bucket from store without delegate',
      () async {
        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6),
          dataVendaFim: DateTime(2026, 6, 1, 23, 59, 59, 999, 999),
        );
        final row = ResumoTotalDiarioVendasRow(
          codEmpresa: 1,
          codFilial: 1,
          dataVenda: DateTime(2026, 6),
          qtdVendas: 2,
          valorTotalDiarioVenda: 10,
        );
        final storageKey = strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-06-01',
          rangeFilter: filter,
        );
        await cachingRepo.factsStore.writePayload(
          storageKey: storageKey,
          payload: strategy.encodePayload([row]),
          schemaVersion: strategy.schemaVersion,
        );

        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );

        final loaded = result.getOrNull();
        expect(loaded, isNotNull);
        expect(loaded!.single.qtdVendas, row.qtdVendas);
        expect(fakeDelegate.loadCount, 0);
      },
    );

    for (final days in [1, 2]) {
      test(
        'should evict only refreshed empty days in a $days-day range',
        () async {
          final filter = ResumoTotalDiarioVendasFilter(
            dataVendaInicio: DateTime(2026, 6),
            dataVendaFim: DateTime(2026, 6, days),
          );
          ResumoTotalDiarioVendasRow row(int day, int qty) =>
              ResumoTotalDiarioVendasRow(
                codEmpresa: 1,
                codFilial: 1,
                dataVenda: DateTime(2026, 6, day),
                qtdVendas: qty,
                valorTotalDiarioVenda: qty.toDouble(),
              );
          fakeDelegate.rows = [for (var i = 1; i <= days; i++) row(i, 99)];
          await cachingRepo.load(userId: 'u1', agentId: 'a1', filter: filter);

          fakeDelegate.rows = [if (days == 2) row(2, 7)];
          final refreshed = await cachingRepo.load(
            userId: 'u1',
            agentId: 'a1',
            filter: filter,
            cachePolicy: AgentQueryLoadPolicy.forceRefresh,
          );
          expect(refreshed.getOrThrow().map((r) => r.qtdVendas), [
            if (days == 2) 7,
          ]);

          fakeDelegate.rows = [row(1, 3)];
          final next = await cachingRepo.load(
            userId: 'u1',
            agentId: 'a1',
            filter: filter,
          );
          expect(next.getOrThrow().map((r) => r.qtdVendas), [
            3,
            if (days == 2) 7,
          ]);
          expect(fakeDelegate.loadCount, 3);
        },
      );
    }

    test('forceRefresh calls delegate even when store has data', () async {
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 1, 23, 59, 59, 999, 999),
      );
      final row = ResumoTotalDiarioVendasRow(
        codEmpresa: 1,
        codFilial: 1,
        dataVenda: DateTime(2026, 6),
        qtdVendas: 1,
        valorTotalDiarioVenda: 5,
      );
      fakeDelegate.rows = [row];
      final storageKey = strategy.storageKey(
        userId: 'u1',
        agentId: 'a1',
        bucketId: '2026-06-01',
        rangeFilter: filter,
      );
      await cachingRepo.factsStore.writePayload(
        storageKey: storageKey,
        payload: strategy.encodePayload([
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 6),
            qtdVendas: 99,
            valorTotalDiarioVenda: 99,
          ),
        ]),
        schemaVersion: strategy.schemaVersion,
      );

      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
        cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      );

      expect(result.getOrNull(), [row]);
      expect(fakeDelegate.loadCount, greaterThan(0));
    });

    test('networkOnly never reads store and always calls delegate', () async {
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 1, 23, 59, 59, 999, 999),
      );
      final storageKey = strategy.storageKey(
        userId: 'u1',
        agentId: 'a1',
        bucketId: '2026-06-01',
        rangeFilter: filter,
      );
      await cachingRepo.factsStore.writePayload(
        storageKey: storageKey,
        payload: strategy.encodePayload([
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 6),
            qtdVendas: 99,
            valorTotalDiarioVenda: 99,
          ),
        ]),
        schemaVersion: strategy.schemaVersion,
      );
      fakeDelegate.rows = [
        ResumoTotalDiarioVendasRow(
          codEmpresa: 1,
          codFilial: 1,
          dataVenda: DateTime(2026, 6),
          qtdVendas: 1,
          valorTotalDiarioVenda: 1,
        ),
      ];

      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
        cachePolicy: AgentQueryLoadPolicy.networkOnly,
      );

      expect(result.getOrNull()?.single.qtdVendas, 1);
      expect(fakeDelegate.loadCount, greaterThan(0));
    });

    ResumoTotalDiarioVendasRow dailyRow(int day) => ResumoTotalDiarioVendasRow(
      codEmpresa: 1,
      codFilial: 1,
      dataVenda: DateTime(2026, 6, day),
      qtdVendas: day,
      valorTotalDiarioVenda: 10,
    );

    test('returns fresh SQL data even if writing the refresh fails and retries on the next read', () async {
      final memory = MemoryAppCacheStore();
      final repo = CachingResumoTotalDiarioVendasRepositoryImpl(
        delegate: fakeDelegate,
        factsStore: HiveAgentQueryFactsStore(memory),
        clock: () => clock,
      );
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6),
      );
      Future<int> load(AgentQueryLoadPolicy policy) async {
        final result = await repo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
          cachePolicy: policy,
        );
        return result.getOrThrow().length;
      }

      fakeDelegate.rows = [dailyRow(1)];
      expect(await load(AgentQueryLoadPolicy.defaultLoad), 1);
      memory.failedWriteKey = memory.writes.first;
      fakeDelegate.rows = [dailyRow(1), dailyRow(1)];
      expect(await load(AgentQueryLoadPolicy.forceRefresh), 2);
      memory.failedWriteKey = null;
      expect(await load(AgentQueryLoadPolicy.defaultLoad), 2);
      expect(await load(AgentQueryLoadPolicy.defaultLoad), 2);
      expect(fakeDelegate.loadCount, 3);
    });

    test('replaces a well-formed cached fact for the wrong day', () async {
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6),
      );
      await cachingRepo.factsStore.writePayload(
        storageKey: strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-06-01',
          rangeFilter: filter,
        ),
        payload: strategy.encodePayload([dailyRow(2)]),
        schemaVersion: strategy.schemaVersion,
      );
      fakeDelegate.rows = [dailyRow(1)];
      for (var i = 0; i < 2; i++) {
        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );
        expect(result.getOrThrow().single.dataVenda, DateTime(2026, 6));
      }
      expect(fakeDelegate.loadCount, 1);
    });

    for (final lastDay in [1, 2]) {
      test(
        'rejects rows outside a $lastDay-day SQL range without replacing valid facts',
        () async {
          final filter = ResumoTotalDiarioVendasFilter(
            dataVendaInicio: DateTime(2026, 6),
            dataVendaFim: DateTime(2026, 6, lastDay),
          );
          fakeDelegate.rows = [for (var i = 1; i <= lastDay; i++) dailyRow(i)];
          Future<AppResult<List<ResumoTotalDiarioVendasRow>>> load(
            AgentQueryLoadPolicy policy,
          ) => cachingRepo.load(
            userId: 'u1',
            agentId: 'a1',
            filter: filter,
            cachePolicy: policy,
          );
          final baseline = (await load(AgentQueryLoadPolicy.defaultLoad))
              .getOrThrow();
          fakeDelegate.rows = [dailyRow(3)];
          final refresh = await load(AgentQueryLoadPolicy.forceRefresh);
          expect(refresh.exceptionOrNull(), isA<UnknownFailure>());
          final after = (await load(AgentQueryLoadPolicy.defaultLoad))
              .getOrThrow();
          expect(
            after.map((row) => row.dataVenda),
            baseline.map((row) => row.dataVenda),
          );
          expect(fakeDelegate.loadCount, 2);
        },
      );
    }

    for (final invalid in ['{}', '[]', 'null', '[null]']) {
      test(
        'should replace invalid cached facts when the payload is $invalid',
        () async {
          final filter = ResumoTotalDiarioVendasFilter(
            dataVendaInicio: DateTime(2026, 6),
            dataVendaFim: DateTime(2026, 6),
          );
          await cachingRepo.factsStore.writePayload(
            storageKey: strategy.storageKey(
              userId: 'u1',
              agentId: 'a1',
              bucketId: '2026-06-01',
              rangeFilter: filter,
            ),
            payload: utf8.encode(invalid),
            schemaVersion: strategy.schemaVersion,
          );
          fakeDelegate.rows = [
            ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: DateTime(2026, 6),
              qtdVendas: 7,
              valorTotalDiarioVenda: 70,
            ),
          ];
          for (var attempt = 0; attempt < 2; attempt++) {
            final loaded = await cachingRepo.load(
              userId: 'u1',
              agentId: 'a1',
              filter: filter,
            );
            expect(loaded.getOrThrow().single.qtdVendas, 7);
          }
          expect(fakeDelegate.loadCount, 1);
        },
      );
    }

    for (final keepMiddle in [false, true]) {
      test(
        'should coalesce damaged days around valid cache hits (keep middle: $keepMiddle)',
        () async {
          final delegate = _RangeAwareDelegate();
          final repository = CachingResumoTotalDiarioVendasRepositoryImpl(
            delegate: delegate,
            factsStore: cachingRepo.factsStore,
            clock: () => clock,
          );
          final filter = ResumoTotalDiarioVendasFilter(
            dataVendaInicio: DateTime(2026, 5),
            dataVendaFim: DateTime(2026, 5, 10),
          );
          final fifth = strategy.encodePayload([
            ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: DateTime(2026, 5, 5),
              qtdVendas: 99,
              valorTotalDiarioVenda: 99,
            ),
          ]);
          await repository.factsStore.writePayloads([
            for (var day = 1; day <= 10; day++)
              (
                storageKey: strategy.storageKey(
                  userId: 'u1',
                  agentId: 'a1',
                  bucketId: '2026-05-${day.toString().padLeft(2, '0')}',
                  rangeFilter: filter,
                ),
                payload: day == 3 || (keepMiddle && day == 5)
                    ? fifth
                    : utf8.encode('{}'),
                schemaVersion: strategy.schemaVersion,
              ),
          ]);

          for (var attempt = 0; attempt < 2; attempt++) {
            final result = await repository.load(
              userId: 'u1',
              agentId: 'a1',
              filter: filter,
            );
            expect(result.getOrThrow().map((row) => row.qtdVendas), [
              for (var day = 1; day <= 10; day++)
                if (keepMiddle && day == 5) 99 else day,
            ]);
          }
          expect(delegate.ranges, keepMiddle ? [(1, 4), (6, 10)] : [(1, 10)]);
        },
      );
    }

    test('should evict an invalid fact even when reloading fails', () async {
      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6),
      );
      final key = strategy.storageKey(
        userId: 'u1',
        agentId: 'a1',
        bucketId: '2026-06-01',
        rangeFilter: filter,
      );
      final facts = cachingRepo.factsStore;
      await facts.writePayload(
        storageKey: key,
        payload: utf8.encode('{}'),
        schemaVersion: strategy.schemaVersion,
      );
      final repository = CachingResumoTotalDiarioVendasRepositoryImpl(
        delegate: _AlwaysFailingDelegate(),
        factsStore: facts,
        clock: () => clock,
      );
      final result = await repository.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
      );

      expect(result.exceptionOrNull()?.message, 'range-failed');
      expect(await facts.readPayload(storageKey: key), isNull);
    });

    test(
      'corrupt stored payload is treated as miss and reloads network',
      () async {
        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6),
          dataVendaFim: DateTime(2026, 6, 1, 23, 59, 59, 999, 999),
        );
        final storageKey = strategy.storageKey(
          userId: 'u1',
          agentId: 'a1',
          bucketId: '2026-06-01',
          rangeFilter: filter,
        );
        await cachingRepo.factsStore.writePayload(
          storageKey: storageKey,
          payload: <int>[1, 2, 3, 4],
          schemaVersion: strategy.schemaVersion,
        );
        fakeDelegate.rows = [
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 6),
            qtdVendas: 7,
            valorTotalDiarioVenda: 70,
          ),
        ];

        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );

        expect(result.getOrNull()?.single.qtdVendas, 7);
        expect(fakeDelegate.loadCount, greaterThan(0));
        final cached = await cachingRepo.factsStore.readPayload(
          storageKey: storageKey,
          expectedSchemaVersion: strategy.schemaVersion,
        );
        expect(cached, isNotNull);
      },
    );

    for (final (year, month, first) in [(2019, 2, 15), (2018, 11, 3)]) {
      test(
        'coalesces and caches consecutive calendar days from $year-$month-$first',
        () async {
          final dates = [
            for (var i = 0; i < 4; i++) DateTime(year, month, first + i),
          ];
          final filter = ResumoTotalDiarioVendasFilter(
            dataVendaInicio: dates.first,
            dataVendaFim: dates.last,
          );
          fakeDelegate.rows = [
            for (final date in dates)
              ResumoTotalDiarioVendasRow(
                codEmpresa: 1,
                codFilial: 1,
                dataVenda: date,
                qtdVendas: date.day,
                valorTotalDiarioVenda: 10,
              ),
          ];
          for (var attempt = 0; attempt < 2; attempt++) {
            final result = await cachingRepo.load(
              userId: 'u1',
              agentId: 'a1',
              filter: filter,
            );
            expect(result.getOrThrow().map((row) => row.dataVenda), dates);
          }
          expect(fakeDelegate.loadCount, 1);
        },
      );
    }

    test(
      'defaultLoad without batch support coalesces open days into one range load',
      () async {
        cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
          delegate: fakeDelegate,
          factsStore: memoryAgentQueryFactsStore(),
          clock: () => clock,
          useExecuteBatchForBuckets: false,
        );

        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6, 3),
          dataVendaFim: DateTime(2026, 6, 5, 23, 59, 59, 999, 999),
        );
        fakeDelegate.rows = <ResumoTotalDiarioVendasRow>[
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 6, 3),
            qtdVendas: 3,
            valorTotalDiarioVenda: 3,
          ),
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 6, 4),
            qtdVendas: 4,
            valorTotalDiarioVenda: 4,
          ),
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 6, 5),
            qtdVendas: 5,
            valorTotalDiarioVenda: 5,
          ),
        ];

        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
        );

        expect(
          result.getOrNull()?.map((row) => row.qtdVendas).toList(),
          <int>[3, 4, 5],
        );
        expect(fakeDelegate.loadCount, 1);
      },
    );

    test(
      'forceRefresh merges rows and updates the index once for closed days',
      () async {
        final memory = MemoryAppCacheStore();
        cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
          delegate: _RangeAwareDelegate(),
          factsStore: HiveAgentQueryFactsStore(memory),
          clock: () => clock,
          useExecuteBatchForBuckets: false,
        );

        final filter = ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 6),
          dataVendaFim: DateTime(2026, 6, 3, 23, 59, 59, 999, 999),
        );

        final result = await cachingRepo.load(
          userId: 'u1',
          agentId: 'a1',
          filter: filter,
          cachePolicy: AgentQueryLoadPolicy.forceRefresh,
        );

        expect(
          result.getOrNull()?.map((row) => row.qtdVendas).toList(),
          <int>[1, 2, 3],
        );
        expect(memory.reads.single, endsWith('__lru_v1'));
        expect(
          memory.writes.where((key) => key.endsWith('__lru_v1')),
          hasLength(1),
        );
        expect(
          memory.writes.where((key) => key.contains(':dailySales:')),
          hasLength(2),
        );
      },
    );

    test('returns range coalesce failure from delegate', () async {
      cachingRepo = CachingResumoTotalDiarioVendasRepositoryImpl(
        delegate: _AlwaysFailingDelegate(),
        factsStore: memoryAgentQueryFactsStore(),
        clock: () => clock,
        useExecuteBatchForBuckets: false,
      );

      final filter = ResumoTotalDiarioVendasFilter(
        dataVendaInicio: DateTime(2026, 6),
        dataVendaFim: DateTime(2026, 6, 3, 23, 59, 59, 999, 999),
      );

      final result = await cachingRepo.load(
        userId: 'u1',
        agentId: 'a1',
        filter: filter,
        cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      );

      expect(result.isError(), isTrue);
      expect(result.exceptionOrNull()?.message, 'range-failed');
    });
  });
}

final class _FakeDelegate implements ResumoTotalDiarioVendasRepository {
  int loadCount = 0;
  Future<void> Function()? onLoad;
  List<ResumoTotalDiarioVendasRow> rows = const <ResumoTotalDiarioVendasRow>[];

  @override
  Future<AppResult<List<ResumoTotalDiarioVendasRow>>> load({
    required String userId,
    required String agentId,
    required ResumoTotalDiarioVendasFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    loadCount++;
    await onLoad?.call();
    return Success<List<ResumoTotalDiarioVendasRow>, AppFailure>(rows);
  }
}

final class _RangeAwareDelegate implements ResumoTotalDiarioVendasRepository {
  final ranges = <(int, int)>[];

  @override
  Future<AppResult<List<ResumoTotalDiarioVendasRow>>> load({
    required String userId,
    required String agentId,
    required ResumoTotalDiarioVendasFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    final start = DateTime(
      filter.dataVendaInicio.year,
      filter.dataVendaInicio.month,
      filter.dataVendaInicio.day,
    );
    final end = DateTime(
      filter.dataVendaFim.year,
      filter.dataVendaFim.month,
      filter.dataVendaFim.day,
    );
    ranges.add((start.day, end.day));
    final rows = <ResumoTotalDiarioVendasRow>[];
    for (
      var day = start;
      !day.isAfter(end);
      day = DateTime(day.year, day.month, day.day + 1)
    ) {
      rows.add(
        ResumoTotalDiarioVendasRow(
          codEmpresa: 1,
          codFilial: 1,
          dataVenda: day,
          qtdVendas: day.day,
          valorTotalDiarioVenda: day.day.toDouble(),
        ),
      );
    }
    return Success<List<ResumoTotalDiarioVendasRow>, AppFailure>(rows);
  }
}

final class _AlwaysFailingDelegate
    implements ResumoTotalDiarioVendasRepository {
  @override
  Future<AppResult<List<ResumoTotalDiarioVendasRow>>> load({
    required String userId,
    required String agentId,
    required ResumoTotalDiarioVendasFilter filter,
    String? clientToken,
    int? bridgeTimeoutMs,
    Set<String>? hubPresenceOnlineAgentIdsSnapshot,
    bool? hubConnectedFromApprovedCatalogRow,
    AgentQueriesCancelScope? cancelScope,
    AgentQueryLoadPolicy cachePolicy = AgentQueryLoadPolicy.defaultLoad,
  }) async {
    return const Failure<List<ResumoTotalDiarioVendasRow>, AppFailure>(
      ValidationFailure(message: 'range-failed'),
    );
  }
}
