import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/data/datasources/agent_queries_remote_datasource.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_batch_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_bridge_limits.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_bridge_pagination.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_batch_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockAgentQueriesRemoteDataSource extends Mock
    implements AgentQueriesRemoteDataSource {}

void main() {
  late _MockAgentQueriesRemoteDataSource remoteDataSource;
  late AgentQueriesRepositoryImpl repository;

  setUpAll(() {
    registerFallbackValue(
      const AgentSqlExecuteRequest(
        agentId: 'fallback-agent',
        sql: 'SELECT 1',
      ),
    );
    registerFallbackValue(
      const AgentSqlExecuteBatchRequest(
        agentId: 'fallback-agent',
        commands: <AgentSqlExecuteBatchCommand>[
          AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
        ],
      ),
    );
  });

  for (final batch in <bool>[false, true]) {
    test(
      'should discard a result cancelled during parsing (batch: $batch)',
      () async {
        final scope = AgentQueriesCancelScope();
        final payload = _CancelDuringReadMap(<String, dynamic>{
          'response': <String, dynamic>{
            'success': true,
            'item': <String, dynamic>{
              'success': true,
              'result': <String, dynamic>{
                if (batch)
                  'items': <Object?>[
                    <String, dynamic>{
                      'index': 0,
                      'ok': true,
                      'rows': <Object?>[
                        <String, dynamic>{'id': 1},
                      ],
                    },
                  ]
                else
                  'rows': <Object?>[
                    <String, dynamic>{'id': 1},
                  ],
              },
            },
          },
        }, scope.cancelAll);
        if (batch) {
          when(
            () =>
                remoteDataSource.postSqlExecuteBatch(any(), cancelScope: scope),
          ).thenAnswer((_) async => payload);
          final result = await repository.executeSqlBatch(
            const AgentSqlExecuteBatchRequest(
              agentId: 'agent-1',
              clientToken: 'token',
              commands: <AgentSqlExecuteBatchCommand>[
                AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
              ],
            ),
            cancelScope: scope,
          );
          expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
        } else {
          when(() => remoteDataSource.postSqlExecute(any(), cancelScope: scope))
              .thenAnswer((_) async => payload);
          final result = await repository.executeSql(
            const AgentSqlExecuteRequest(
              agentId: 'agent-1',
              clientToken: 'token',
              sql: 'SELECT 1',
            ),
            cancelScope: scope,
          );
          expect(result.exceptionOrNull(), isA<OperationCancelledFailure>());
        }
        expect(scope.isCancelled, isTrue);
      },
    );
  }

  for (final counters in <String, Map<String, dynamic>>{
    'inverted totals': {'successful_commands': 0, 'failed_commands': 1},
    'incorrect successes': {'successful_commands': 0},
    'incorrect failures': {'failed_commands': 1},
    'fractional total': {'total_commands': 1.5},
    'invalid successes': {'successful_commands': '1'},
    'null failures': {'failed_commands': null},
  }.entries) {
    test('should return a format failure for batch ${counters.key}', () async {
      when(() => remoteDataSource.postSqlExecuteBatch(any())).thenAnswer(
        (_) async => {
          'response': {
            'success': true,
            'item': {
              'success': true,
              'result': {
                ...counters.value,
                'items': [
                  {'index': 0, 'ok': true, 'rows': <Object?>[]},
                ],
              },
            },
          },
        },
      );
      final result = await repository.executeSqlBatch(
        const AgentSqlExecuteBatchRequest(
          agentId: 'agent-1',
          clientToken: 'token-1',
          commands: [AgentSqlExecuteBatchCommand(sql: 'SELECT 1')],
        ),
      );
      expect(result.exceptionOrNull(), isA<UnknownFailure>());
      expect(result.exceptionOrNull()?.cause, isA<FormatException>());
    });
  }

  for (final indexes in <String, List<num?>>{
    'duplicate': [0, 0],
    'negative': [-1, 1],
    'out of range': [0, 2],
    'missing item': [0],
    'absent index': [null, 1],
    'fractional': [0.5, 1],
    'extra item': [0, 1, 2],
  }.entries) {
    test('should reject malformed batch indexes when ${indexes.key}', () async {
      const request = AgentSqlExecuteBatchRequest(
        agentId: 'agent-1',
        clientToken: 'token-1',
        commands: [
          AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
          AgentSqlExecuteBatchCommand(sql: 'SELECT 2'),
        ],
      );
      when(() => remoteDataSource.postSqlExecuteBatch(any())).thenAnswer(
        (_) async => {
          'response': {
            'success': true,
            'item': {
              'success': true,
              'result': {
                'items': [
                  for (final index in indexes.value)
                    {
                      'index': ?index,
                      'ok': true,
                      'rows': <Object?>[],
                    },
                ],
              },
            },
          },
        },
      );
      final result = await repository.executeSqlBatch(request);
      expect(result.exceptionOrNull(), isA<UnknownFailure>());
    });
  }

  test(
    'executeSqlBatch returns per-item failures as successful result',
    () async {
      const request = AgentSqlExecuteBatchRequest(
        agentId: 'agent-1',
        clientToken: 'token-1',
        commands: <AgentSqlExecuteBatchCommand>[
          AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
          AgentSqlExecuteBatchCommand(sql: 'SELECT broken'),
        ],
      );
      when(
        () => remoteDataSource.postSqlExecuteBatch(any()),
      ).thenAnswer((_) async {
        return <String, dynamic>{
          'response': <String, dynamic>{
            'success': true,
            'item': <String, dynamic>{
              'success': true,
              'result': <String, dynamic>{
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'index': 0,
                    'ok': true,
                    'rows': <Map<String, dynamic>>[
                      <String, dynamic>{'value': 1},
                    ],
                    'row_count': 1,
                  },
                  <String, dynamic>{
                    'index': 1,
                    'ok': false,
                    'rows': <Map<String, dynamic>>[],
                    'row_count': 0,
                    'error': 'bad sql',
                  },
                ],
              },
            },
          },
        };
      });

      final result = await repository.executeSqlBatch(request);

      check(result.isSuccess()).isTrue();
      final batch = result.getOrThrow();
      check(batch).isA<AgentSqlBatchExecutionResult>();
      check(batch.items.length).equals(2);
      check(batch.items.first.rows.single['value']).equals(1);
      check(batch.items.last.ok).isFalse();
      check(batch.items.last.error).equals('bad sql');
      verify(() => remoteDataSource.postSqlExecuteBatch(request)).called(1);
    },
  );

  test(
    'executeSqlBatch maps method-not-found to explicit unsupported message',
    () async {
      const request = AgentSqlExecuteBatchRequest(
        agentId: 'agent-1',
        clientToken: 'token-1',
        commands: <AgentSqlExecuteBatchCommand>[
          AgentSqlExecuteBatchCommand(sql: 'SELECT 1'),
        ],
      );
      when(
        () => remoteDataSource.postSqlExecuteBatch(any()),
      ).thenAnswer(
        (_) async => <String, dynamic>{
          'response': <String, dynamic>{
            'success': false,
            'item': <String, dynamic>{
              'success': false,
              'error': <String, dynamic>{
                'code': -32601,
                'message': 'Method not found: sql.executeBatch',
                'data': <String, dynamic>{
                  'reason': 'method_not_found',
                  'method': 'sql.executeBatch',
                },
              },
            },
          },
        },
      );

      final result = await repository.executeSqlBatch(request);

      check(result.isError()).isTrue();
      final failure = result.exceptionOrNull();
      check(failure).isA<RpcFailure>();
      check(failure!.displayMessage).equals(
        'This agent does not support batched SQL queries yet.',
      );
      check(failure.context[AgentSqlRpcFailureUiKey.field]).isNull();
    },
  );

  setUp(() {
    remoteDataSource = _MockAgentQueriesRemoteDataSource();
    repository = AgentQueriesRepositoryImpl(remoteDataSource);
  });

  test(
    'should return validation failure when preserve mode is combined '
    'with pagination',
    () async {
      const request = AgentSqlExecuteRequest(
        agentId: 'agent-1',
        sql: 'SELECT * FROM table ORDER BY id',
        pagination: AgentSqlPagePagination(page: 1, pageSize: 20),
        executeOptions: AgentSqlExecuteOptions(
          executionMode: AgentSqlExecutionMode.preserve,
        ),
      );

      final result = await repository.executeSql(request);

      check(result.isError()).isTrue();
      check(result.exceptionOrNull()).isA<ValidationFailure>();
      check(result.exceptionOrNull()?.displayMessage).equals(
        'Os parametros da consulta do agente sao invalidos.',
      );
      verifyNever(() => remoteDataSource.postSqlExecute(any()));
    },
  );

  test(
    'should return validation failure when namedParams exceed bridge limit',
    () async {
      final request = AgentSqlExecuteRequest(
        agentId: 'agent-1',
        sql: 'SELECT 1',
        namedParams: _namedParamsAtUtf8JsonByteLength(
          AgentSqlBridgeLimits.namedParamsJsonMaxUtf8Bytes + 1,
        ),
      );

      final result = await repository.executeSql(request);

      check(result.isError()).isTrue();
      check(result.exceptionOrNull()).isA<ValidationFailure>();
      verifyNever(() => remoteDataSource.postSqlExecute(any()));
    },
  );

  test(
    'should preserve rpc error details when bridge returns item error',
    () async {
      when(
        () => remoteDataSource.postSqlExecute(any()),
      ).thenAnswer(
        (_) async => <String, dynamic>{
          'response': <String, dynamic>{
            'success': false,
            'item': <String, dynamic>{
              'success': false,
              'error': <String, dynamic>{
                'code': -32008,
                'message': 'SQL timeout',
                'data': <String, dynamic>{
                  'reason': 'timeout',
                  'category': 'transport',
                  'retryable': true,
                  'user_message': 'Tempo esgotado para consultar o agente.',
                  'technical_message': 'bridge timeout waiting rpc:response',
                  'correlation_id': 'corr-123',
                  'timestamp': '2026-04-08T21:15:00Z',
                },
              },
            },
          },
        },
      );

      final result = await repository.executeSql(
        const AgentSqlExecuteRequest(
          agentId: 'agent-1',
          sql: 'SELECT 1',
        ),
      );

      check(result.isError()).isTrue();
      final failure = result.exceptionOrNull();
      check(failure).isA<RpcFailure>();
      final rpcFailure = failure! as RpcFailure;
      check(rpcFailure.displayMessage).equals(
        'The agent took too long to respond. Please try again.',
      );
      check(rpcFailure.isTransient).isTrue();
      check(rpcFailure.rpcCode).equals(-32008);
      check(rpcFailure.reason).equals('timeout');
      check(rpcFailure.category).equals('transport');
      check(
        rpcFailure.context[AgentSqlRpcFailureUiKey.field],
      ).equals(AgentSqlRpcFailureUiKey.transportTimeout);
      check(rpcFailure.technicalMessage).equals(
        'bridge timeout waiting rpc:response',
      );
      check(rpcFailure.correlationId).equals('corr-123');
      check(
        rpcFailure.timestamp,
      ).equals(DateTime.parse('2026-04-08T21:15:00Z'));
    },
  );

  test(
    'should classify auth RPC errors and prefer bridge user_message',
    () async {
      when(
        () => remoteDataSource.postSqlExecute(any()),
      ).thenAnswer(
        (_) async => <String, dynamic>{
          'response': <String, dynamic>{
            'success': false,
            'item': <String, dynamic>{
              'success': false,
              'error': <String, dynamic>{
                'code': -32002,
                'message': 'Not authorized',
                'data': <String, dynamic>{
                  'reason': 'unauthorized',
                  'category': 'auth',
                  'retryable': false,
                  'user_message':
                      'Seu cliente nao possui permissao para consultar.',
                  'correlation_id': 'c1',
                },
              },
            },
          },
        },
      );

      final result = await repository.executeSql(
        const AgentSqlExecuteRequest(
          agentId: 'agent-1',
          sql: 'SELECT 1',
        ),
      );

      check(result.isError()).isTrue();
      final rpcFailure = result.exceptionOrNull()! as RpcFailure;
      check(rpcFailure.displayMessage).equals(
        'Seu cliente nao possui permissao para consultar.',
      );
      check(
        rpcFailure.context[AgentSqlRpcFailureUiKey.field],
      ).equals(AgentSqlRpcFailureUiKey.permissionDenied);
      check(
        rpcFailure.context[AgentSqlRpcFailureUiKey
            .preferBridgeUserMessageField],
      ).equals(true);
    },
  );

  test('should map invalid params -32602 to query validation UI key', () async {
    when(
      () => remoteDataSource.postSqlExecute(any()),
    ).thenAnswer(
      (_) async => <String, dynamic>{
        'response': <String, dynamic>{
          'success': false,
          'item': <String, dynamic>{
            'success': false,
            'error': <String, dynamic>{
              'code': -32602,
              'message': 'Pagination requires ORDER BY',
              'data': <String, dynamic>{
                'reason': 'invalid_params',
                'category': 'validation',
                'retryable': false,
              },
            },
          },
        },
      },
    );

    final result = await repository.executeSql(
      const AgentSqlExecuteRequest(agentId: 'a', sql: 'SELECT 1'),
    );

    final rpcFailure = result.exceptionOrNull()! as RpcFailure;
    check(rpcFailure.displayMessage).equals('Pagination requires ORDER BY');
    check(
      rpcFailure.context[AgentSqlRpcFailureUiKey.field],
    ).equals(AgentSqlRpcFailureUiKey.sqlValidationFailed);
  });

  test('should map missing client token to authentication UI key', () async {
    when(
      () => remoteDataSource.postSqlExecute(any()),
    ).thenAnswer(
      (_) async => <String, dynamic>{
        'response': <String, dynamic>{
          'success': false,
          'item': <String, dynamic>{
            'success': false,
            'error': <String, dynamic>{
              'code': -32001,
              'message': 'Authentication failed',
              'data': <String, dynamic>{
                'reason': 'missing_client_token',
                'category': 'auth',
                'retryable': false,
              },
            },
          },
        },
      },
    );

    final result = await repository.executeSql(
      const AgentSqlExecuteRequest(agentId: 'a', sql: 'SELECT 1'),
    );

    final rpcFailure = result.exceptionOrNull()! as RpcFailure;
    check(
      rpcFailure.context[AgentSqlRpcFailureUiKey.field],
    ).equals(AgentSqlRpcFailureUiKey.authenticationFailed);
  });

  test('should map rate limited transport errors', () async {
    when(
      () => remoteDataSource.postSqlExecute(any()),
    ).thenAnswer(
      (_) async => <String, dynamic>{
        'response': <String, dynamic>{
          'success': false,
          'item': <String, dynamic>{
            'success': false,
            'error': <String, dynamic>{
              'code': -32013,
              'message': 'Rate limited',
              'data': <String, dynamic>{
                'reason': 'rate_limited',
                'category': 'transport',
                'retryable': false,
              },
            },
          },
        },
      },
    );

    final result = await repository.executeSql(
      const AgentSqlExecuteRequest(agentId: 'a', sql: 'SELECT 1'),
    );

    final rpcFailure = result.exceptionOrNull()! as RpcFailure;
    check(
      rpcFailure.context[AgentSqlRpcFailureUiKey.field],
    ).equals(AgentSqlRpcFailureUiKey.rateLimited);
  });

  test('should map SQL validation catalog code -32101', () async {
    when(
      () => remoteDataSource.postSqlExecute(any()),
    ).thenAnswer(
      (_) async => <String, dynamic>{
        'response': <String, dynamic>{
          'success': false,
          'item': <String, dynamic>{
            'success': false,
            'error': <String, dynamic>{
              'code': -32101,
              'message': 'bad sql',
              'data': <String, dynamic>{
                'reason': 'validation',
                'retryable': false,
              },
            },
          },
        },
      },
    );

    final result = await repository.executeSql(
      const AgentSqlExecuteRequest(agentId: 'a', sql: 'SELECT 1'),
    );

    final rpcFailure = result.exceptionOrNull()! as RpcFailure;
    check(rpcFailure.displayMessage).equals('bad sql');
    check(
      rpcFailure.context[AgentSqlRpcFailureUiKey.field],
    ).equals(AgentSqlRpcFailureUiKey.sqlValidationFailed);
    check(
      rpcFailure.context[AgentSqlRpcFailureUiKey.errorDataField],
    ).isNotNull();
  });

  test('should map SQL query timeout -32107 as retryable', () async {
    when(
      () => remoteDataSource.postSqlExecute(any()),
    ).thenAnswer(
      (_) async => <String, dynamic>{
        'response': <String, dynamic>{
          'success': false,
          'item': <String, dynamic>{
            'success': false,
            'error': <String, dynamic>{
              'code': -32107,
              'message': 'timeout',
              'data': <String, dynamic>{
                'reason': 'timeout',
                'retryable': true,
              },
            },
          },
        },
      },
    );

    final result = await repository.executeSql(
      const AgentSqlExecuteRequest(agentId: 'a', sql: 'SELECT 1'),
    );

    final rpcFailure = result.exceptionOrNull()! as RpcFailure;
    check(rpcFailure.isTransient).isTrue();
    check(
      rpcFailure.context[AgentSqlRpcFailureUiKey.field],
    ).equals(AgentSqlRpcFailureUiKey.queryTimeout);
  });

  test(
    'should pass through unclassified bridge user_message without ui key',
    () async {
      when(
        () => remoteDataSource.postSqlExecute(any()),
      ).thenAnswer(
        (_) async => <String, dynamic>{
          'response': <String, dynamic>{
            'success': false,
            'item': <String, dynamic>{
              'success': false,
              'error': <String, dynamic>{
                'code': -31999,
                'message': 'Custom vendor message',
                'data': <String, dynamic>{
                  'retryable': false,
                },
              },
            },
          },
        },
      );

      final result = await repository.executeSql(
        const AgentSqlExecuteRequest(agentId: 'a', sql: 'SELECT 1'),
      );

      final rpcFailure = result.exceptionOrNull()! as RpcFailure;
      check(rpcFailure.displayMessage).equals('Custom vendor message');
      check(rpcFailure.context[AgentSqlRpcFailureUiKey.field]).isNull();
    },
  );
}

Map<String, Object?> _namedParamsAtUtf8JsonByteLength(int targetBytes) {
  if (targetBytes <= 0) {
    throw ArgumentError.value(targetBytes);
  }

  var low = 0;
  var high = targetBytes;
  while (low < high) {
    final mid = (low + high + 1) ~/ 2;
    final size = utf8
        .encode(jsonEncode(<String, Object?>{'p': 'a' * mid}))
        .length;
    if (size <= targetBytes) {
      low = mid;
    } else {
      high = mid - 1;
    }
  }

  final buffer = StringBuffer('a' * low);
  var size = utf8
      .encode(jsonEncode(<String, Object?>{'p': buffer.toString()}))
      .length;
  while (size < targetBytes) {
    buffer.write('a');
    size = utf8
        .encode(jsonEncode(<String, Object?>{'p': buffer.toString()}))
        .length;
  }
  var value = buffer.toString();
  while (size > targetBytes) {
    value = value.substring(0, value.length - 1);
    size = utf8.encode(jsonEncode(<String, Object?>{'p': value})).length;
  }
  return <String, Object?>{'p': value};
}

class _CancelDuringReadMap extends MapBase<String, dynamic> {
  _CancelDuringReadMap(this._values, this._cancel);
  final Map<String, dynamic> _values;
  final void Function() _cancel;
  bool _scheduled = false;
  @override
  dynamic operator [](Object? key) {
    if (!_scheduled) {
      _scheduled = true;
      scheduleMicrotask(_cancel);
    }
    return _values[key];
  }

  @override
  void operator []=(String key, dynamic value) => _values[key] = value;
  @override
  Iterable<String> get keys => _values.keys;
  @override
  dynamic remove(Object? key) => _values.remove(key);
  @override
  void clear() => _values.clear();
}
