import 'dart:async';

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/coalescing_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_bridge_pagination.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_pagination_result.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:result_dart/result_dart.dart';

void main() {
  const baseRequest = AgentSqlExecuteRequest(
    agentId: 'agent-1',
    sql: 'SELECT 1',
    clientToken: 'token-1',
  );

  test('should keep in-flight cache writes for unrelated agents', () async {
    final barrier = Completer<void>();
    final delegate = _SequenceAgentQueriesRepository()
      ..barrier = barrier.future
      ..enqueue(_successResult(rowCount: 1))
      ..enqueue(_successResult(rowCount: 2));
    final repo = CachingAgentQueriesRepository(delegate: delegate);
    final first = baseRequest.copyWith(requestingUserId: 'user');
    final other = first.copyWith(agentId: 'other');
    final denied = repo.executeSql(first);
    final allowed = repo.executeSql(other);
    repo.invalidateAgent('user', 'agent-1');
    barrier.complete();
    expect((await denied).exceptionOrNull(), isA<AuthorizationFailure>());
    expect((await allowed).isSuccess(), isTrue);
    expect((await repo.executeSql(other)).getOrThrow().rowCount, 2);
    expect(repo.cacheSize, 1);
    expect(repo.cacheHits, 1);
  });

  test('should invalidate only cached queries for the revoked link', () async {
    final delegate = _SequenceAgentQueriesRepository()
      ..enqueue(_successResult(rowCount: 1))
      ..enqueue(_successResult(rowCount: 2))
      ..enqueue(_successResult(rowCount: 3))
      ..enqueueBatch(_successBatchResult());
    final repo = CachingAgentQueriesRepository(delegate: delegate);
    final request = baseRequest.copyWith(requestingUserId: 'user');
    final otherAgent = request.copyWith(agentId: 'other');
    final otherUser = request.copyWith(requestingUserId: 'other');
    await repo.executeSql(request);
    await repo.executeSql(otherAgent);
    await repo.executeSql(otherUser);
    await repo.executeSqlBatch(
      const AgentSqlExecuteBatchRequest(
        agentId: 'agent-1',
        requestingUserId: 'user',
        commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
      ),
    );
    expect(repo.cacheSize, 4);
    repo.invalidateAgent('user', 'agent-1');
    expect(repo.cacheSize, 2);
    expect((await repo.executeSql(otherAgent)).getOrThrow().rowCount, 2);
    expect((await repo.executeSql(otherUser)).getOrThrow().rowCount, 3);
    expect(repo.cacheHits, 2);
    delegate.enqueue(_successResult(rowCount: 4));
    expect((await repo.executeSql(request)).getOrThrow().rowCount, 4);
  });

  for (final batch in <bool>[false, true]) {
    group('ordering of overlapping SQL loads (batch: $batch)', () {
      const commands = AgentSqlExecuteBatchRequest(
        agentId: 'agent-1',
        clientToken: 'token-1',
        commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
      );
      late _SequenceAgentQueriesRepository delegate;
      late CachingAgentQueriesRepository cache;

      setUp(() {
        delegate = _SequenceAgentQueriesRepository();
        for (var i = 1; i <= 3; i++) {
          delegate
            ..enqueue(_successResult(rowCount: i))
            ..enqueueBatch(_successBatchResult(value: i));
        }
        cache = CachingAgentQueriesRepository(
          delegate: CoalescingAgentQueriesRepository(delegate: delegate),
        );
      });

      Future<int> load({
        bool refresh = false,
        AgentQueriesCancelScope? scope,
      }) async {
        if (batch) {
          final result = await cache.executeSqlBatch(
            commands.copyWith(skipTransportCache: refresh),
            cancelScope: scope,
          );
          return result.getOrThrow().items.single.rows.single['n'] as int;
        }
        final result = await cache.executeSql(
          baseRequest.copyWith(skipTransportCache: refresh),
          cancelScope: scope,
        );
        return result.getOrThrow().rowCount;
      }

      test('an older response cannot overwrite a newer one', () async {
        final barrier = Completer<void>();
        delegate.barrier = barrier.future;
        final old = load(scope: AgentQueriesCancelScope());
        delegate.barrier = null;
        expect(await load(scope: AgentQueriesCancelScope()), 2);
        barrier.complete();
        expect(await old, 1);
        expect(await load(), 2);
        expect(cache.cacheSize, 1);
      });

      test(
        'a bypass invalidates an earlier hit without caching the bypass',
        () async {
          expect(await load(), 1);
          expect(await load(refresh: true), 2);
          expect(cache.cacheSize, 0);
          expect(await load(), 3);
          expect(await load(), 3);
        },
      );

      test(
        'a bypass fences earlier misses even with no cached entry',
        () async {
          final barrier = Completer<void>();
          delegate.barrier = barrier.future;
          final old = load(scope: AgentQueriesCancelScope());
          delegate.barrier = null;
          expect(await load(refresh: true), 2);
          barrier.complete();
          expect(await old, 1);
          expect(cache.cacheSize, 0);
          expect(await load(), 3);
        },
      );

      test('a cancelled retry does not undo a successful bypass', () async {
        expect(await load(), 1);
        final barrier = Completer<void>();
        delegate.barrier = barrier.future;
        final refresh = load(refresh: true);
        final scope = AgentQueriesCancelScope();
        final retry = expectLater(
          load(refresh: true, scope: scope),
          throwsA(isA<OperationCancelledFailure>()),
        );
        scope.cancelAll();
        barrier.complete();
        expect(await refresh, 2);
        await retry;
        expect(cache.cacheSize, 0);
      });

      test('a late bypass cannot evict a newer successful read', () async {
        final barrier = Completer<void>();
        delegate.barrier = barrier.future;
        final refresh = load(refresh: true);
        delegate.barrier = null;
        final ordinary = load();
        barrier.complete();
        expect(await ordinary, 2);
        expect(await refresh, 1);
        expect(await load(), 2);
      });

      test(
        'a bypass and the next read do not rejoin a pending ordinary load',
        () async {
          final barrier = Completer<void>();
          delegate.barrier = barrier.future;
          final old = load();
          delegate.barrier = null;
          final refresh = load(refresh: true);
          expect(batch ? delegate.batchCallCount : delegate.callCount, 2);
          expect(await refresh, 2);
          final after = load();
          barrier.complete();
          expect(await old, 1);
          expect(await after, 3);
          expect(await load(), 3);
        },
      );
    });

    test(
      'should detach all waiting callers on revocation (batch: $batch)',
      () async {
        final barrier = Completer<void>();
        final delegate = _SequenceAgentQueriesRepository()
          ..barrier = barrier.future
          ..enqueue(_successResult(rowCount: 1))
          ..enqueue(_successResult(rowCount: 2))
          ..enqueueBatch(_successBatchResult())
          ..enqueueBatch(_successBatchResult());
        final pending = CoalescingAgentQueriesRepository(delegate: delegate);
        final repo = CachingAgentQueriesRepository(delegate: pending);
        final request = baseRequest.copyWith(requestingUserId: 'user');
        const commands = AgentSqlExecuteBatchRequest(
          requestingUserId: 'user',
          agentId: 'agent-1',
          commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
        );
        Future<AppFailure?> run() async => batch
            ? (await repo.executeSqlBatch(commands)).exceptionOrNull()
            : (await repo.executeSql(request)).exceptionOrNull();

        final first = run();
        final duplicate = run();
        expect(pending.coalescedCount, 1);
        pending.invalidateAgent('user', 'agent-1');
        repo.invalidateAgent('user', 'agent-1');
        final after = run();
        barrier.complete();
        expect(await first, isA<AuthorizationFailure>());
        expect(await duplicate, isA<AuthorizationFailure>());
        expect(await after, isNull);
        expect(batch ? delegate.batchCallCount : delegate.callCount, 2);
        expect(repo.cacheSize, 1);
      },
    );

    for (final cancel in <bool>[false, true]) {
      test(
        'should not cache an invalidated in-flight result (batch: $batch, cancel: $cancel)',
        () async {
          final barrier = Completer<void>();
          final delegate = _SequenceAgentQueriesRepository()
            ..barrier = barrier.future;
          final repo = CachingAgentQueriesRepository(delegate: delegate);
          final scope = AgentQueriesCancelScope();
          delegate
            ..enqueue(_successResult(rowCount: 1))
            ..enqueueBatch(_successBatchResult());
          const batchRequest = AgentSqlExecuteBatchRequest(
            agentId: 'agent-1',
            clientToken: 'token-1',
            commands: <AgentSqlExecuteBatchCommand>[
              AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
            ],
          );
          final pending = batch
              ? repo.executeSqlBatch(batchRequest, cancelScope: scope)
              : repo.executeSql(baseRequest, cancelScope: scope);
          if (cancel) {
            scope.cancelAll();
          } else {
            repo.clear();
          }
          barrier.complete();
          final result = await pending;
          if (cancel) {
            expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
          } else {
            expect(result.isSuccess(), isTrue);
          }
          expect(repo.cacheSize, 0);
          if (batch) {
            delegate.enqueueBatch(_successBatchResult());
            await repo.executeSqlBatch(batchRequest);
          } else {
            delegate.enqueue(_successResult(rowCount: 2));
            await repo.executeSql(baseRequest);
          }
          expect(repo.cacheSize, 1);
        },
      );
    }
  }

  test(
    'cancellation takes precedence over a cached successful result',
    () async {
      final delegate = _SequenceAgentQueriesRepository();
      final repo = CachingAgentQueriesRepository(delegate: delegate);
      delegate.enqueue(_successResult(rowCount: 1));
      await repo.executeSql(baseRequest);
      final scope = AgentQueriesCancelScope()..cancelAll();
      final result = await repo.executeSql(baseRequest, cancelScope: scope);
      expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
      expect(repo.cacheHits, 0);
      expect(delegate.callCount, 1);
    },
  );
  test('should cache identical successful requests inside ttl', () async {
    final delegate = _SequenceAgentQueriesRepository();
    final caching = CachingAgentQueriesRepository(delegate: delegate);
    delegate.enqueue(_successResult(rowCount: 1));

    final first = await caching.executeSql(baseRequest);
    final second = await caching.executeSql(baseRequest);

    check(first.getOrNull()?.rowCount).equals(1);
    check(second.getOrNull()?.rowCount).equals(1);
    check(delegate.callCount).equals(1);
    check(caching.cacheHits).equals(1);
    check(caching.cacheMisses).equals(1);
  });

  group('immutable SQL results', () {
    const batch = AgentSqlExecuteBatchRequest(
      agentId: 'agent-1',
      commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
    );

    test(
      'single SQL snapshots nested rows once and preserves pagination',
      () async {
        final detail = <String, dynamic>{'id': 9};
        final values = <dynamic>[detail, null];
        final rows = <Map<String, dynamic>>[
          {'value': 1, 'values': values},
        ];
        const page = AgentSqlPaginationResult(
          returnedRows: 1,
          nextCursor: 'next',
        );
        final delegate = _SequenceAgentQueriesRepository()
          ..enqueue(
            Success(
              AgentSqlExecutionResult(
                rows: rows,
                rowCount: 1,
                affectedRows: 2,
                executionId: 'run',
                pagination: page,
              ),
            ),
          );
        final cache = CachingAgentQueriesRepository(delegate: delegate);
        final first = (await cache.executeSql(baseRequest)).getOrThrow();
        detail['id'] = -1;
        values.clear();
        rows.single['value'] = -1;
        rows.clear();
        final hit = (await cache.executeSql(baseRequest)).getOrThrow();
        expect(hit, same(first));
        expect(hit.rows, [
          {
            'value': 1,
            'values': [
              {'id': 9},
              null,
            ],
          },
        ]);
        expect(hit.executionId, 'run');
        expect(hit.affectedRows, 2);
        expect(hit.pagination, same(page));
        expect(hit.rows.clear, throwsUnsupportedError);
        expect(() => first.rows.single['value'] = 5, throwsUnsupportedError);
        final nested = hit.rows.single['values'] as List;
        expect(nested.clear, throwsUnsupportedError);
        expect(() => (nested.first as Map)['id'] = 5, throwsUnsupportedError);
        expect(delegate.callCount, 1);
      },
    );

    test(
      'batch isolates items, rows, column metadata and diagnostic payloads',
      () async {
        final column = <String, dynamic>{
          'name': 'id',
          'flags': ['key'],
        };
        final diagnostic = <String, dynamic>{
          'extra': {'code': 0},
        };
        final row = <String, dynamic>{'id': 7};
        final items = [
          AgentSqlBatchExecutionItem(
            index: 0,
            ok: true,
            rows: [row],
            rowCount: 1,
            affectedRows: 1,
            columnMetadata: [column],
            errorPayload: diagnostic,
            error: 'info',
          ),
        ];
        final delegate = _SequenceAgentQueriesRepository()
          ..enqueueBatch(
            Success(
              AgentSqlBatchExecutionResult(
                items: items,
                totalCommands: 1,
                successfulCommands: 1,
                failedCommands: 0,
                executionId: 'batch-run',
              ),
            ),
          );
        final cache = CachingAgentQueriesRepository(delegate: delegate);
        final first = (await cache.executeSqlBatch(batch)).getOrThrow();
        row.clear();
        (column['flags'] as List).clear();
        column.clear();
        diagnostic.clear();
        items.clear();
        final hit = (await cache.executeSqlBatch(batch)).getOrThrow();
        expect(hit, same(first));
        expect(hit.executionId, 'batch-run');
        expect(hit.items.clear, throwsUnsupportedError);
        final item = hit.indexByCommand(expectedCount: 1)[0]!;
        expect(item.affectedRows, 1);
        expect(item.error, 'info');
        expect(item.rows.single, {'id': 7});
        expect(item.rows.clear, throwsUnsupportedError);
        expect(item.rows.single.clear, throwsUnsupportedError);
        expect(item.columnMetadata.single, {
          'name': 'id',
          'flags': ['key'],
        });
        expect(item.columnMetadata.clear, throwsUnsupportedError);
        expect(item.columnMetadata.single.clear, throwsUnsupportedError);
        expect(
          (item.columnMetadata.single['flags'] as List).clear,
          throwsUnsupportedError,
        );
        expect(item.errorPayload, {
          'extra': {'code': 0},
        });
        expect(
          (item.errorPayload!['extra'] as Map).clear,
          throwsUnsupportedError,
        );
        expect(delegate.batchCallCount, 1);
      },
    );

    for (final batchMode in [false, true]) {
      test(
        'coalesced misses and hits share one immutable response (batch: $batchMode)',
        () async {
          final barrier = Completer<void>();
          final delegate = _SequenceAgentQueriesRepository()
            ..barrier = barrier.future
            ..enqueue(_successResult(rowCount: 1))
            ..enqueueBatch(_successBatchResult());
          final cache = CachingAgentQueriesRepository(
            delegate: CoalescingAgentQueriesRepository(delegate: delegate),
          );
          Future<Map<String, dynamic>> read() async => batchMode
              ? (await cache.executeSqlBatch(batch))
                    .getOrThrow()
                    .items
                    .single
                    .rows
                    .single
              : (await cache.executeSql(baseRequest)).getOrThrow().rows.single;
          final first = read();
          final second = read();
          barrier.complete();
          final row = await first;
          expect(row.clear, throwsUnsupportedError);
          expect(await second, same(row));
          expect(await read(), same(row));
          expect(delegate.callCount + delegate.batchCallCount, 1);
          expect(cache.cacheHits + cache.batchCacheHits, 1);
        },
      );
    }

    test(
      'a shared transport failure reaches all callers without caching',
      () async {
        const failure = NetworkFailure(message: 'offline');
        final delegate = _SequenceAgentQueriesRepository()
          ..enqueue(const Failure(failure))
          ..enqueue(_successResult(rowCount: 1));
        final cache = CachingAgentQueriesRepository(
          delegate: CoalescingAgentQueriesRepository(delegate: delegate),
        );
        final results = await Future.wait([
          cache.executeSql(baseRequest),
          cache.executeSql(baseRequest),
        ]);
        expect(
          results.map((result) => result.exceptionOrNull()),
          everyElement(same(failure)),
        );
        expect(cache.cacheSize, 0);
        expect((await cache.executeSql(baseRequest)).getOrThrow().rowCount, 1);
        expect(delegate.callCount, 2);
      },
    );

    test(
      'unshared bypasses and disabled cache pass the original through',
      () async {
        final result = _successResult(rowCount: 1);
        final delegate = _SequenceAgentQueriesRepository()
          ..enqueue(result)
          ..enqueue(result);
        final cache = CachingAgentQueriesRepository(delegate: delegate);
        final disabled = CachingAgentQueriesRepository(
          delegate: delegate,
          maxCacheSize: 0,
        );
        expect(
          await cache.executeSql(
            baseRequest.copyWith(skipTransportCache: true),
          ),
          same(result),
        );
        expect(await disabled.executeSql(baseRequest), same(result));
        expect(cache.cacheSize, 0);
        expect(disabled.cacheSize, 0);
      },
    );
  });

  test('should not cache empty successful responses', () async {
    final delegate = _SequenceAgentQueriesRepository();
    final caching = CachingAgentQueriesRepository(delegate: delegate);
    delegate
      ..enqueue(_successResult(rowCount: 0))
      ..enqueue(_successResult(rowCount: 2));

    final first = await caching.executeSql(baseRequest);
    final second = await caching.executeSql(baseRequest);

    check(first.getOrNull()?.rowCount).equals(0);
    check(second.getOrNull()?.rowCount).equals(2);
    check(delegate.callCount).equals(2);
    check(caching.cacheHits).equals(0);
    check(caching.cacheMisses).equals(2);
    check(caching.cacheSize).equals(1);
  });

  for (final (name, reported, received, maxRows, returnedRows) in [
    ('overstated count', 2, 1, null, null),
    ('understated count', 1, 2, null, null),
    ('reached limit', 2, 2, 2, null),
    ('exceeded limit', 3, 3, 2, null),
    ('inconsistent page', 1, 1, 2, 2),
  ]) {
    test(
      'should retry incomplete unary SQL and cache the recovery for $name',
      () async {
        final request = baseRequest.copyWith(
          executeOptions: AgentSqlExecuteOptions(maxRows: maxRows),
          pagination: returnedRows == null
              ? null
              : const AgentSqlPagePagination(page: 1, pageSize: 2),
        );
        final incomplete = AgentSqlExecutionResult(
          rows: List.filled(received, {'value': -1}),
          rowCount: reported,
          pagination: returnedRows == null
              ? null
              : AgentSqlPaginationResult(returnedRows: returnedRows),
        );
        final delegate = _SequenceAgentQueriesRepository()
          ..enqueue(Success(incomplete))
          ..enqueue(_successResult(rowCount: 1));
        final caching = CachingAgentQueriesRepository(delegate: delegate);

        final first = await caching.executeSql(request);
        expect(first.getOrThrow(), same(incomplete));
        expect(caching.cacheSize, 0);
        final retry = await caching.executeSql(request);
        final cached = await caching.executeSql(request);
        expect(retry.getOrThrow().rows.single['value'], 1);
        expect(cached.getOrThrow(), same(retry.getOrThrow()));
        expect(delegate.callCount, 2);
        expect(caching.cacheHits, 1);
      },
    );
  }

  test(
    'should cache a full page when pagination explicitly requests it',
    () async {
      final request = baseRequest.copyWith(
        executeOptions: const AgentSqlExecuteOptions(maxRows: 2),
        pagination: const AgentSqlPagePagination(page: 1, pageSize: 2),
      );
      final delegate = _SequenceAgentQueriesRepository()
        ..enqueue(
          const Success(
            AgentSqlExecutionResult(
              rows: [
                {'id': 1},
                {'id': 2},
              ],
              rowCount: 2,
              pagination: AgentSqlPaginationResult(
                returnedRows: 2,
                hasNextPage: true,
              ),
            ),
          ),
        );
      final caching = CachingAgentQueriesRepository(delegate: delegate);
      await caching.executeSql(request);
      final cached = await caching.executeSql(request);
      expect(cached.getOrThrow().rows, hasLength(2));
      expect(delegate.callCount, 1);
    },
  );

  test('should keep paginated requests in separate cache entries', () async {
    final delegate = _SequenceAgentQueriesRepository();
    final caching = CachingAgentQueriesRepository(delegate: delegate);
    delegate
      ..enqueue(_successResult(rowCount: 1))
      ..enqueue(_successResult(rowCount: 2));

    final pageOne = await caching.executeSql(
      const AgentSqlExecuteRequest(
        agentId: 'agent-1',
        sql: 'SELECT 1',
        pagination: AgentSqlPagePagination(page: 1, pageSize: 10),
      ),
    );
    final pageTwo = await caching.executeSql(
      const AgentSqlExecuteRequest(
        agentId: 'agent-1',
        sql: 'SELECT 1',
        pagination: AgentSqlPagePagination(page: 2, pageSize: 10),
      ),
    );

    check(pageOne.getOrNull()?.rowCount).equals(1);
    check(pageTwo.getOrNull()?.rowCount).equals(2);
    check(delegate.callCount).equals(2);
    check(caching.cacheSize).equals(2);
  });

  test('should keep execute options in separate cache entries', () async {
    final delegate = _SequenceAgentQueriesRepository();
    final caching = CachingAgentQueriesRepository(delegate: delegate);
    delegate
      ..enqueue(_successResult(rowCount: 5))
      ..enqueue(_successResult(rowCount: 10));

    final bounded = await caching.executeSql(
      const AgentSqlExecuteRequest(
        agentId: 'agent-1',
        sql: 'SELECT 1',
        executeOptions: AgentSqlExecuteOptions(maxRows: 6),
      ),
    );
    final unbounded = await caching.executeSql(
      const AgentSqlExecuteRequest(agentId: 'agent-1', sql: 'SELECT 1'),
    );

    check(bounded.getOrNull()?.rowCount).equals(5);
    check(unbounded.getOrNull()?.rowCount).equals(10);
    check(delegate.callCount).equals(2);
    check(caching.cacheSize).equals(2);
  });

  test('should start ttl when the successful response is cached', () async {
    final delegate = _SequenceAgentQueriesRepository(
      delay: const Duration(milliseconds: 80),
    );
    final caching = CachingAgentQueriesRepository(
      delegate: delegate,
      cacheTtl: const Duration(milliseconds: 50),
    );
    delegate.enqueue(_successResult(rowCount: 7));

    final first = await caching.executeSql(baseRequest);
    final second = await caching.executeSql(baseRequest);

    check(first.getOrNull()?.rowCount).equals(7);
    check(second.getOrNull()?.rowCount).equals(7);
    check(delegate.callCount).equals(1);
    check(caching.cacheHits).equals(1);
  });

  test(
    'should evict oldest entry when configured max size is exceeded',
    () async {
      final delegate = _SequenceAgentQueriesRepository();
      final caching = CachingAgentQueriesRepository(
        delegate: delegate,
        maxCacheSize: 2,
      );
      delegate
        ..enqueue(_successResult(rowCount: 1))
        ..enqueue(_successResult(rowCount: 2))
        ..enqueue(_successResult(rowCount: 3))
        ..enqueue(_successResult(rowCount: 4));

      await caching.executeSql(_request('SELECT 1'));
      await caching.executeSql(_request('SELECT 2'));
      await caching.executeSql(_request('SELECT 3'));
      final evictedReload = await caching.executeSql(_request('SELECT 1'));

      check(evictedReload.getOrNull()?.rowCount).equals(4);
      check(delegate.callCount).equals(4);
      check(caching.cacheSize).equals(2);
    },
  );

  for (final hotBatch in [false, true]) {
    test(
      'should retain the most recently used entry when full (batch: $hotBatch)',
      () async {
        final delegate = _SequenceAgentQueriesRepository()
          ..enqueue(_successResult(rowCount: 1))
          ..enqueue(_successResult(rowCount: 2))
          ..enqueue(_successResult(rowCount: 3))
          ..enqueueBatch(_successBatchResult())
          ..enqueueBatch(_successBatchResult());
        final caching = CachingAgentQueriesRepository(
          delegate: delegate,
          maxCacheSize: 2,
        );
        const batch = AgentSqlExecuteBatchRequest(
          agentId: 'agent-1',
          commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
        );
        Future<void> access({required bool isBatch}) async {
          if (isBatch) {
            await caching.executeSqlBatch(batch);
          } else {
            await caching.executeSql(baseRequest);
          }
        }

        await access(isBatch: hotBatch);
        await access(isBatch: !hotBatch);
        await access(isBatch: hotBatch);
        await caching.executeSql(_request('SELECT 2'));
        await access(isBatch: hotBatch);
        check(delegate.callCount).equals(2);
        check(delegate.batchCallCount).equals(1);
        check(caching.cacheSize).equals(2);
        await access(isBatch: !hotBatch);
        check(delegate.callCount).equals(hotBatch ? 3 : 2);
        check(delegate.batchCallCount).equals(hotBatch ? 1 : 2);
      },
    );
  }

  test(
    'should expire hot results from the write time and preserve catalog TTL',
    () async {
      var time = DateTime.utc(2026);
      final delegate = _SequenceAgentQueriesRepository()
        ..enqueue(_successResult(rowCount: 1))
        ..enqueue(_successResult(rowCount: 2))
        ..enqueue(const Failure(NetworkFailure(message: 'offline')));
      final caching = CachingAgentQueriesRepository(
        delegate: delegate,
        clock: () => time,
      );
      final catalog = _request('SELECT * FROM filial');
      await caching.executeSql(baseRequest);
      await caching.executeSql(catalog);
      time = time.add(const Duration(seconds: 4));
      await caching.executeSql(baseRequest);
      time = time.add(const Duration(seconds: 2));
      check((await caching.executeSql(baseRequest)).isError()).isTrue();
      check(caching.cacheSize).equals(1);
      check((await caching.executeSql(catalog)).getOrThrow().rowCount)
          .equals(2);
      check(delegate.callCount).equals(3);
    },
  );

  test(
    'should keep a single LRU entry for concurrent misses on the same key',
    () async {
      final barrier = Completer<void>();
      final delegate = _SequenceAgentQueriesRepository()
        ..barrier = barrier.future
        ..enqueue(_successResult(rowCount: 1))
        ..enqueue(_successResult(rowCount: 2))
        ..enqueue(_successResult(rowCount: 3))
        ..enqueue(_successResult(rowCount: 4));
      final caching = CachingAgentQueriesRepository(
        delegate: delegate,
        maxCacheSize: 1,
      );
      final pending = [
        caching.executeSql(baseRequest),
        caching.executeSql(baseRequest),
      ];
      barrier.complete();
      await Future.wait(pending);
      await caching.executeSql(_request('SELECT 2'));
      await caching.executeSql(_request('SELECT 3'));
      check(caching.cacheSize).equals(1);
      check(
        (await caching.executeSql(_request('SELECT 3'))).getOrThrow().rowCount,
      ).equals(4);
      check(delegate.callCount).equals(4);
    },
  );

  test('should cache identical successful batch requests inside ttl', () async {
    final delegate = _SequenceAgentQueriesRepository();
    final caching = CachingAgentQueriesRepository(delegate: delegate);
    delegate.enqueueBatch(_successBatchResult());

    const batchRequest = AgentSqlExecuteBatchRequest(
      agentId: 'agent-1',
      commands: <AgentSqlExecuteBatchCommand>[
        AgentSqlExecuteBatchCommand(sql: 'SELECT 1', executionOrder: 0),
      ],
      clientToken: 'token-1',
    );

    final first = await caching.executeSqlBatch(batchRequest);
    final second = await caching.executeSqlBatch(batchRequest);

    check(first.getOrNull()?.successfulCommands).equals(1);
    check(second.getOrNull()?.successfulCommands).equals(1);
    check(delegate.batchCallCount).equals(1);
    check(caching.batchCacheHits).equals(1);
    check(caching.batchCacheMisses).equals(1);
  });

  group('only complete batches enter the transport cache', () {
    const request = AgentSqlExecuteBatchRequest(
      agentId: 'agent-1',
      commands: [
        AgentSqlExecuteBatchCommand(sql: 'SELECT 1', executionOrder: 0),
        AgentSqlExecuteBatchCommand(sql: 'SELECT 2', executionOrder: 1),
      ],
    );
    const first = AgentSqlBatchExecutionItem(
      index: 0,
      ok: true,
      rows: [],
      rowCount: 0,
    );
    const second = AgentSqlBatchExecutionItem(
      index: 1,
      ok: true,
      rows: [],
      rowCount: 0,
    );
    const failed = AgentSqlBatchExecutionItem(
      index: 1,
      ok: false,
      rows: [],
      rowCount: 0,
      error: 'timeout',
    );
    const truncated = AgentSqlBatchExecutionItem(
      index: 1,
      ok: true,
      rows: [],
      rowCount: 1,
    );
    AgentSqlBatchExecutionResult batch(
      List<AgentSqlBatchExecutionItem> items, {
      int failures = 0,
    }) => AgentSqlBatchExecutionResult(
      items: items,
      totalCommands: 2,
      successfulCommands: 2 - failures,
      failedCommands: failures,
    );
    final cases = {
      'partial failure': batch([first, failed], failures: 1),
      'unreported item failure': batch([first, failed]),
      'inconsistent counters': batch([first, second], failures: 1),
      'missing slot': batch([first]),
      'duplicate slot': batch([first, first]),
      'row count mismatch': batch([first, truncated]),
    };
    for (final entry in cases.entries) {
      test('retries ${entry.key} and caches the recovery', () async {
        final recovered = batch([second, first]);
        final delegate = _SequenceAgentQueriesRepository()
          ..enqueueBatch(Success(entry.value))
          ..enqueueBatch(Success(recovered));
        final caching = CachingAgentQueriesRepository(delegate: delegate);
        expect(
          (await caching.executeSqlBatch(request)).getOrThrow(),
          same(entry.value),
        );
        expect(caching.cacheSize, 0);
        final retry = (await caching.executeSqlBatch(request)).getOrThrow();
        expect(retry.items.map((item) => item.index), [1, 0]);
        expect(
          (await caching.executeSqlBatch(request)).getOrThrow(),
          same(retry),
        );
        expect(delegate.batchCallCount, 2);
        expect(caching.batchCacheHits, 1);
      });
    }
  });

  test('should not cache failed batch responses', () async {
    final delegate = _SequenceAgentQueriesRepository();
    final caching = CachingAgentQueriesRepository(delegate: delegate);
    delegate
      ..enqueueBatch(
        const Failure<AgentSqlBatchExecutionResult, AppFailure>(
          UnknownFailure(message: 'batch failed'),
        ),
      )
      ..enqueueBatch(_successBatchResult());

    const batchRequest = AgentSqlExecuteBatchRequest(
      agentId: 'agent-1',
      commands: <AgentSqlExecuteBatchCommand>[
        AgentSqlExecuteBatchCommand(sql: 'SELECT 1', executionOrder: 0),
      ],
    );

    final first = await caching.executeSqlBatch(batchRequest);
    final second = await caching.executeSqlBatch(batchRequest);

    check(first.isError()).isTrue();
    check(second.isSuccess()).isTrue();
    check(delegate.batchCallCount).equals(2);
    check(caching.batchCacheMisses).equals(2);
    check(caching.batchCacheHits).equals(0);
  });

  test(
    'evicts oldest across sql and batch when combined size exceeds max',
    () async {
      final delegate = _SequenceAgentQueriesRepository();
      final caching = CachingAgentQueriesRepository(
        delegate: delegate,
        maxCacheSize: 2,
      );
      delegate
        ..enqueue(_successResult(rowCount: 1))
        ..enqueueBatch(_successBatchResult())
        ..enqueue(_successResult(rowCount: 2))
        ..enqueue(_successResult(rowCount: 3));

      await caching.executeSql(_request('SELECT a'));
      await caching.executeSqlBatch(
        const AgentSqlExecuteBatchRequest(
          agentId: 'agent-1',
          commands: <AgentSqlExecuteBatchCommand>[
            AgentSqlExecuteBatchCommand(sql: 'BATCH', executionOrder: 0),
          ],
        ),
      );
      check(caching.cacheSize).equals(2);

      await caching.executeSql(_request('SELECT b'));
      check(caching.cacheSize).equals(2);
      check(delegate.callCount).equals(2);
      check(delegate.batchCallCount).equals(1);

      final reloadedA = await caching.executeSql(_request('SELECT a'));
      check(reloadedA.getOrNull()?.rowCount).equals(3);
      check(delegate.callCount).equals(3);
    },
  );
}

AgentSqlExecuteRequest _request(String sql) {
  return AgentSqlExecuteRequest(
    agentId: 'agent-1',
    sql: sql,
    clientToken: 'token-1',
  );
}

AppResult<AgentSqlExecutionResult> _successResult({required int rowCount}) {
  final rows = List<Map<String, dynamic>>.generate(
    rowCount,
    (_) => {'value': rowCount},
  );
  return Success<AgentSqlExecutionResult, AppFailure>(
    AgentSqlExecutionResult(
      rows: rows,
      rowCount: rowCount,
    ),
  );
}

final class _SequenceAgentQueriesRepository implements AgentQueriesRepository {
  _SequenceAgentQueriesRepository({this.delay = Duration.zero});

  final Duration delay;
  Future<void>? barrier;
  final List<AppResult<AgentSqlExecutionResult>> _results =
      <AppResult<AgentSqlExecutionResult>>[];
  final List<AppResult<AgentSqlBatchExecutionResult>> _batchResults =
      <AppResult<AgentSqlBatchExecutionResult>>[];

  int callCount = 0;
  int batchCallCount = 0;

  void enqueue(AppResult<AgentSqlExecutionResult> result) {
    _results.add(result);
  }

  void enqueueBatch(AppResult<AgentSqlBatchExecutionResult> result) {
    _batchResults.add(result);
  }

  @override
  Future<AppResult<AgentSqlExecutionResult>> executeSql(
    AgentSqlExecuteRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    callCount++;
    final result = _results.removeAt(0);
    final pending = barrier;
    if (pending != null) await pending;
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    return result;
  }

  @override
  Future<AppResult<AgentSqlBatchExecutionResult>> executeSqlBatch(
    AgentSqlExecuteBatchRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    batchCallCount++;
    final result = _batchResults.removeAt(0);
    final pending = barrier;
    if (pending != null) await pending;
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    return result;
  }
}

AppResult<AgentSqlBatchExecutionResult> _successBatchResult({int value = 1}) {
  return Success<AgentSqlBatchExecutionResult, AppFailure>(
    AgentSqlBatchExecutionResult(
      items: <AgentSqlBatchExecutionItem>[
        AgentSqlBatchExecutionItem(
          index: 0,
          ok: true,
          rows: <Map<String, dynamic>>[
            <String, dynamic>{'n': value},
          ],
          rowCount: 1,
        ),
      ],
      totalCommands: 1,
      successfulCommands: 1,
      failedCommands: 0,
    ),
  );
}
