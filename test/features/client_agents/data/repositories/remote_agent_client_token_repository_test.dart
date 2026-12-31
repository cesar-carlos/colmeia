import 'dart:async';
import 'dart:convert';

import 'package:checks/checks.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/client_agents/data/datasources/client_agents_remote_datasource.dart';
import 'package:colmeia/features/client_agents/data/models/client_agent_token_request_dto.dart';
import 'package:colmeia/features/client_agents/data/models/client_agent_token_response_dto.dart';
import 'package:colmeia/features/client_agents/data/repositories/remote_agent_client_token_repository.dart';
import 'package:colmeia/features/client_agents/data/storage/local_agent_client_token_store.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class _MockClientAgentsRemoteDataSource extends Mock
    implements ClientAgentTokenRemoteDataSource {}

class _MockFlutterSecureStorage extends Mock implements FlutterSecureStorage {}

String _storedTokenEnvelope(
  String token, {
  required DateTime savedAt,
}) {
  return jsonEncode(<String, Object?>{
    'token': token,
    'savedAt': savedAt.toUtc().toIso8601String(),
  });
}

void main() {
  late _MockClientAgentsRemoteDataSource remote;
  late _MockFlutterSecureStorage secure;
  late LocalAgentClientTokenStore localStore;
  late RemoteAgentClientTokenRepository repository;

  const userId = 'user-1';
  const agentId = '11111111-1111-1111-8111-111111111111';

  setUpAll(() {
    registerFallbackValue(
      const ClientAgentTokenRequestDto(clientToken: null),
    );
  });

  setUp(() {
    remote = _MockClientAgentsRemoteDataSource();
    secure = _MockFlutterSecureStorage();
    localStore = LocalAgentClientTokenStore(secure);
    repository = RemoteAgentClientTokenRepository(
      remoteDataSource: remote,
      localStore: localStore,
    );

    when(
      () => secure.write(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(() => secure.delete(key: any(named: 'key'))).thenAnswer((_) async {});
    when(
      () => secure.read(key: any(named: 'key')),
    ).thenAnswer((_) async => null);
  });

  group('token read policy', () {
    final request = RequestOptions(path: '/token');
    DioException http(int status) => DioException(
      requestOptions: request,
      response: Response<dynamic>(requestOptions: request, statusCode: status),
      type: DioExceptionType.badResponse,
    );
    void failWith(Object error) {
      when(() => secure.read(key: any(named: 'key'))).thenAnswer(
        (_) async => _storedTokenEnvelope(
          'old',
          savedAt: DateTime.now().toUtc().subtract(const Duration(minutes: 2)),
        ),
      );
      when(() => remote.fetchClientAgentToken(agentId: agentId))
          .thenThrow(error);
    }

    for (final bulk in [false, true]) {
      final method = bulk ? 'readMany' : 'getToken';
      Future<String?> read() async {
        if (bulk) {
          final tokens = await repository.readMany(
            userId: userId,
            agentIds: [agentId],
          );
          return tokens[agentId];
        }
        final result = await repository.getToken(
          userId: userId,
          agentId: agentId,
        );
        return result.getOrNull()?.token;
      }

      for (final status in [401, 403, 404]) {
        test(
          '$method should remove the cached token on HTTP $status',
          () async {
            failWith(http(status));
            if (bulk) {
              expect(await read(), isNull);
            } else {
              final result = await repository.getToken(
                userId: userId,
                agentId: agentId,
              );
              final failure = result.exceptionOrNull();
              expect(failure, isNotNull);
              expect(failure!.context['httpStatusCode'], status);
              if (status == 401) expect(failure, isA<SessionFailure>());
              if (status == 403 || status == 404) {
                expect(failure, isA<AuthorizationFailure>());
              }
              verifyNever(() => secure.read(key: any(named: 'key')));
            }
            verify(
              () => secure.delete(
                key: 'colmeia.agent_client_token.v1|$userId|$agentId',
              ),
            ).called(1);
          },
        );
      }
      for (final (reason, error) in <(String, Object)>[
        ('invalid request', http(400)),
        (
          'invalid certificate',
          DioException(
            requestOptions: request,
            type: DioExceptionType.badCertificate,
          ),
        ),
        (
          'cancelled',
          DioException(requestOptions: request, type: DioExceptionType.cancel),
        ),
        ('unexpected response', const FormatException('invalid token payload')),
      ]) {
        test('$method should not fall back on $reason', () async {
          failWith(error);
          expect(await read(), isNull);
          verifyNever(() => secure.delete(key: any(named: 'key')));
        });
      }
      test('$method should retain offline fallback on HTTP 503', () async {
        failWith(http(503));
        expect(await read(), 'old');
        verifyNever(() => secure.delete(key: any(named: 'key')));
        verifyNever(
          () => secure.write(
            key: any(named: 'key'),
            value: any(named: 'value'),
          ),
        );
      });
      test(
        '$method should not expose rejected tokens when deletion fails',
        () async {
          failWith(http(404));
          when(() => secure.delete(key: any(named: 'key')))
              .thenThrow(StateError('storage unavailable'));
          expect(await read(), isNull);
          failWith(http(503));
          expect(await read(), isNull);

          // A successful write restores this key. Other agents are unaffected.
          expect(
            await localStore.read(userId: userId, agentId: 'other'),
            'old',
          );
          await localStore.write(
            userId: userId,
            agentId: agentId,
            clientToken: 'new',
          );
          when(() => secure.read(key: any(named: 'key')))
              .thenAnswer((_) async => 'new');
          expect(await read(), 'new');
        },
      );
    }
  });

  group('token response identity', () {
    void respondWith(Map<String, dynamic> payload) {
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: options,
              data: payload,
              statusCode: 200,
            ),
          ),
        ),
      );
      repository = RemoteAgentClientTokenRepository(
        remoteDataSource: ApiClientAgentsRemoteDataSource(dio),
        localStore: localStore,
      );
    }

    for (final (reason, payload) in <(String, Map<String, dynamic>)>[
      ('missing agent', {'clientToken': 'foreign'}),
      ('blank agent', {'agentId': '', 'clientToken': 'foreign'}),
      ('missing token', {'agentId': agentId}),
      ('malformed token', {'agentId': agentId, 'clientToken': 1}),
    ]) {
      test('should reject HTTP reads and updates with a $reason', () async {
        respondWith(payload);
        final read = await repository.getToken(
          userId: userId,
          agentId: agentId,
        );
        final saved = await repository.saveToken(
          userId: userId,
          agentId: agentId,
          clientToken: 'new',
        );
        expect(read.exceptionOrNull()?.cause, isA<FormatException>());
        expect(saved.exceptionOrNull()?.cause, isA<FormatException>());
        verifyZeroInteractions(secure);
      });
    }

    test(
      'should accept an explicit null HTTP token for the requested agent',
      () async {
        respondWith({'agentId': agentId, 'clientToken': null});
        final result = await repository.getToken(
          userId: userId,
          agentId: agentId,
        );
        expect(result.getOrThrow().token, isNull);
        verify(
          () => secure.delete(
            key: 'colmeia.agent_client_token.v1|$userId|$agentId',
          ),
        ).called(1);
      },
    );

    const foreign = ClientAgentTokenResponseDto(
      agentId: 'another-agent',
      clientToken: 'foreign',
    );

    test(
      'should reject a mismatched GET without using or changing local data',
      () async {
        when(() => remote.fetchClientAgentToken(agentId: agentId))
            .thenAnswer((_) async => foreign);
        final result = await repository.getToken(
          userId: userId,
          agentId: agentId,
        );
        expect(result.exceptionOrNull(), isA<AuthorizationFailure>());
        verifyZeroInteractions(secure);
      },
    );

    test(
      'should skip a mismatched hydration without falling back to stale data',
      () async {
        when(() => secure.read(key: any(named: 'key'))).thenAnswer(
          (_) async =>
              _storedTokenEnvelope('stale', savedAt: DateTime.utc(2020)),
        );
        when(() => remote.fetchClientAgentToken(agentId: agentId))
            .thenAnswer((_) async => foreign);
        when(() => remote.fetchClientAgentToken(agentId: 'ok')).thenAnswer(
          (_) async => const ClientAgentTokenResponseDto(
            agentId: 'ok',
            clientToken: 'valid',
          ),
        );
        final tokens = await repository.readMany(
          userId: userId,
          agentIds: [agentId, 'ok'],
        );
        expect(tokens, {'ok': 'valid'});
        verifyNever(
          () => secure.write(
            key: 'colmeia.agent_client_token.v1|$userId|$agentId',
            value: any(named: 'value'),
          ),
        );
        verifyNever(() => secure.delete(key: any(named: 'key')));
      },
    );

    for (final remove in [false, true]) {
      test(
        'should reject a mismatched PUT before local mutation (remove: $remove)',
        () async {
          when(
            () => remote.putClientAgentToken(
              agentId: agentId,
              request: any(named: 'request'),
            ),
          ).thenAnswer((_) async => foreign);
          final failure = remove
              ? (await repository.removeToken(
                  userId: userId,
                  agentId: agentId,
                )).exceptionOrNull()
              : (await repository.saveToken(
                  userId: userId,
                  agentId: agentId,
                  clientToken: 'new',
                )).exceptionOrNull();
          expect(failure, isA<AuthorizationFailure>());
          verifyZeroInteractions(secure);
        },
      );
    }
  });

  group('overlapping token operations', () {
    late Completer<void> started;
    late Completer<ClientAgentTokenResponseDto> pending;
    late Map<String, String> stored;
    const key = 'colmeia.agent_client_token.v1|$userId|$agentId';
    const old = ClientAgentTokenResponseDto(
      agentId: agentId,
      clientToken: 'old',
    );

    setUp(() {
      started = Completer<void>();
      pending = Completer<ClientAgentTokenResponseDto>();
      stored = {};
      when(() => secure.read(key: any(named: 'key')))
          .thenAnswer((call) async => stored[call.namedArguments[#key]]);
      when(
        () => secure.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((call) async {
        stored[call.namedArguments[#key] as String] =
            call.namedArguments[#value] as String;
      });
      when(() => secure.delete(key: any(named: 'key')))
          .thenAnswer((call) async {
            stored.remove(call.namedArguments[#key]);
          });
      when(() => remote.fetchClientAgentToken(agentId: agentId))
          .thenAnswer((_) {
            started.complete();
            return pending.future;
          });
      when(
        () => remote.putClientAgentToken(
          agentId: agentId,
          request: any(named: 'request'),
        ),
      ).thenAnswer((call) async {
        final request =
            call.namedArguments[#request] as ClientAgentTokenRequestDto;
        return ClientAgentTokenResponseDto(
          agentId: agentId,
          clientToken: request.clientToken,
        );
      });
    });

    Future<void> remove() async {
      final result = await repository.removeToken(
        userId: userId,
        agentId: agentId,
      );
      expect(result.isSuccess(), isTrue);
    }

    Future<void> save() async {
      final result = await repository.saveToken(
        userId: userId,
        agentId: agentId,
        clientToken: 'new',
      );
      expect(result.isSuccess(), isTrue);
    }

    for (final bulk in [false, true]) {
      final method = bulk ? 'readMany' : 'getToken';
      Future<String?> read() async {
        if (bulk) {
          return (await repository.readMany(
            userId: ' $userId ',
            agentIds: [' $agentId '],
          ))[agentId];
        }
        return (await repository.getToken(
          userId: ' $userId ',
          agentId: ' $agentId ',
        )).getOrNull()?.token;
      }

      test('$method should discard a late GET after removal', () async {
        final reading = read();
        await started.future;
        await remove();
        pending.complete(old);
        expect(await reading, isNull);
        expect(stored, isEmpty);
      });

      for (final late in ['token', 'empty', 'denied']) {
        test(
          '$method should not replace a newer GET with a late $late response',
          () async {
            final reading = read();
            await started.future;
            when(() => remote.fetchClientAgentToken(agentId: agentId))
                .thenAnswer(
                  (_) async => const ClientAgentTokenResponseDto(
                    agentId: agentId,
                    clientToken: 'current',
                  ),
                );
            final newer = await repository.getToken(
              userId: userId,
              agentId: agentId,
            );
            expect(newer.getOrThrow().token, 'current');
            if (late == 'denied') {
              final request = RequestOptions(path: '/token');
              pending.completeError(
                DioException(
                  requestOptions: request,
                  type: DioExceptionType.badResponse,
                  response: Response<void>(
                    requestOptions: request,
                    statusCode: 403,
                  ),
                ),
              );
            } else {
              pending.complete(
                late == 'token'
                    ? old
                    : const ClientAgentTokenResponseDto(
                        agentId: agentId,
                        clientToken: null,
                      ),
              );
            }
            expect(await reading, isNull);
            expect(
              await localStore.read(userId: userId, agentId: agentId),
              'current',
            );
            expect(
              await repository.readMany(userId: userId, agentIds: [agentId]),
              {agentId: 'current'},
            );
            verify(() => remote.fetchClientAgentToken(agentId: agentId))
                .called(2);
          },
        );
      }

      for (final rejected in [false, true]) {
        test(
          '$method should preserve a later save when an old GET completes (403: $rejected)',
          () async {
            final reading = read();
            await started.future;
            await save();
            if (rejected) {
              final request = RequestOptions(path: '/token');
              pending.completeError(
                DioException(
                  requestOptions: request,
                  type: DioExceptionType.badResponse,
                  response: Response<void>(
                    requestOptions: request,
                    statusCode: 403,
                  ),
                ),
              );
            } else {
              pending.complete(old);
            }
            expect(await reading, isNot('old'));
            final current = await repository.readMany(
              userId: userId,
              agentIds: [agentId],
            );
            expect(current[agentId], 'new');
            verify(() => remote.fetchClientAgentToken(agentId: agentId))
                .called(1);
          },
        );
      }
    }

    test(
      'should ignore a warm token while secure deletion is pending',
      () async {
        stored[key] = _storedTokenEnvelope('old', savedAt: DateTime.now());
        final deleting = Completer<void>();
        final release = Completer<void>();
        when(() => secure.delete(key: key)).thenAnswer((_) async {
          deleting.complete();
          await release.future;
          stored.remove(key);
        });
        final removing = remove();
        await deleting.future;
        final during = await repository.readMany(
          userId: userId,
          agentIds: [agentId],
        );
        release.complete();
        await removing;
        expect(during, isEmpty);
        expect(stored, isEmpty);
      },
    );

    test(
      'should reject a late token after a newer GET confirms removal',
      () async {
        final reading = repository.readMany(
          userId: userId,
          agentIds: [agentId],
        );
        await started.future;
        when(() => remote.fetchClientAgentToken(agentId: agentId)).thenAnswer(
          (_) async => const ClientAgentTokenResponseDto(
            agentId: agentId,
            clientToken: null,
          ),
        );
        final empty = await repository.getToken(
          userId: userId,
          agentId: agentId,
        );
        expect(empty.getOrThrow().token, isNull);
        pending.complete(old);
        expect(await reading, isEmpty);
        expect(stored, isEmpty);
      },
    );

    test(
      'should discard a warm read taken during a remote token update',
      () async {
        stored[key] = _storedTokenEnvelope('cached', savedAt: DateTime.now());
        final updating = repository.getToken(userId: userId, agentId: agentId);
        await started.future;
        final captured = Completer<void>();
        final release = Completer<void>();
        when(() => secure.read(key: key)).thenAnswer((_) async {
          final value = stored[key];
          captured.complete();
          await release.future;
          return value;
        });
        final cached = repository.readMany(userId: userId, agentIds: [agentId]);
        await captured.future;
        pending.complete(
          const ClientAgentTokenResponseDto(
            agentId: agentId,
            clientToken: 'current',
          ),
        );
        expect((await updating).getOrThrow().token, 'current');
        release.complete();
        expect(await cached, isEmpty);
      },
    );

    test(
      'should keep a valid GET when a later request only failed transiently',
      () async {
        final reading = repository.getToken(userId: userId, agentId: agentId);
        await started.future;
        when(() => remote.fetchClientAgentToken(agentId: agentId)).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/token'),
            type: DioExceptionType.connectionError,
          ),
        );
        expect(
          (await repository.getToken(
            userId: userId,
            agentId: agentId,
          )).isError(),
          isTrue,
        );
        pending.complete(old);
        expect((await reading).getOrThrow().token, 'old');
        expect(await localStore.read(userId: userId, agentId: agentId), 'old');
      },
    );

    test(
      'a late batch cannot replace another batch for the same link',
      () async {
        Future<Map<String, String>> batch() =>
            repository.readMany(userId: userId, agentIds: [agentId]);
        final first = batch();
        await started.future;
        when(() => remote.fetchClientAgentToken(agentId: agentId)).thenAnswer(
          (_) async => const ClientAgentTokenResponseDto(
            agentId: agentId,
            clientToken: 'current',
          ),
        );
        expect(await batch(), {agentId: 'current'});
        pending.complete(old);
        expect(await first, isEmpty);
        expect(
          await localStore.read(userId: userId, agentId: agentId),
          'current',
        );
        expect(await batch(), {agentId: 'current'});
        verify(() => remote.fetchClientAgentToken(agentId: agentId)).called(2);
      },
    );

    test(
      'should protect a newer batch hydration against a late single GET',
      () async {
        final reading = repository.getToken(userId: userId, agentId: agentId);
        await started.future;
        when(() => remote.fetchClientAgentToken(agentId: agentId)).thenAnswer(
          (_) async => const ClientAgentTokenResponseDto(
            agentId: agentId,
            clientToken: 'current',
          ),
        );
        expect(await repository.readMany(userId: userId, agentIds: [agentId]), {
          agentId: 'current',
        });
        pending.complete(old);
        expect(
          (await reading).exceptionOrNull(),
          isA<OperationCancelledFailure>(),
        );
        expect(
          await localStore.read(userId: userId, agentId: agentId),
          'current',
        );
      },
    );

    test('should exclude a stale offline fallback after removal', () async {
      stored[key] = _storedTokenEnvelope('old', savedAt: DateTime.utc(2020));
      final reading = repository.readMany(userId: userId, agentIds: [agentId]);
      await started.future;
      await remove();
      pending.completeError(
        DioException(
          requestOptions: RequestOptions(path: '/token'),
          type: DioExceptionType.connectionError,
        ),
      );
      expect(await reading, isEmpty);
    });

    test(
      'should recheck warm entries while another agent is loading',
      () async {
        await localStore.write(
          userId: userId,
          agentId: agentId,
          clientToken: 'old',
        );
        when(() => remote.fetchClientAgentToken(agentId: 'other'))
            .thenAnswer((_) {
              started.complete();
              return pending.future;
            });
        final reading = repository.readMany(
          userId: userId,
          agentIds: [agentId, 'other'],
        );
        await started.future;
        await remove();
        pending.complete(
          const ClientAgentTokenResponseDto(
            agentId: 'other',
            clientToken: 'keep',
          ),
        );
        expect(await reading, {'other': 'keep'});
      },
    );

    test('should keep reads for another user independent', () async {
      final reading = repository.readMany(userId: 'other', agentIds: [agentId]);
      await started.future;
      await remove();
      pending.complete(old);
      expect(await reading, {agentId: 'old'});
      expect(stored.containsKey(key), isFalse);
    });
  });

  group('getToken', () {
    test('returns server token and writes to local cache', () async {
      when(
        () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
      ).thenAnswer(
        (_) async => const ClientAgentTokenResponseDto(
          agentId: agentId,
          clientToken: 'tok',
        ),
      );

      final result = await repository.getToken(
        userId: userId,
        agentId: agentId,
      );

      check(result.isSuccess()).isTrue();
      check(result.getOrNull()?.token).equals('tok');
      final captured =
          verify(
                () => secure.write(
                  key: any(named: 'key', that: contains(agentId)),
                  value: captureAny(named: 'value'),
                ),
              ).captured.single
              as String;
      check(captured.contains('"token":"tok"')).isTrue();
      check(captured.contains('"savedAt":"')).isTrue();
    });

    test('clears local cache when server returns null token', () async {
      when(
        () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
      ).thenAnswer(
        (_) async => const ClientAgentTokenResponseDto(
          agentId: agentId,
          clientToken: null,
        ),
      );

      final result = await repository.getToken(
        userId: userId,
        agentId: agentId,
      );

      check(result.getOrNull()?.token).isNull();
      check(result.getOrNull()?.hasToken).equals(false);
      verify(
        () => secure.delete(
          key: any(named: 'key', that: contains(agentId)),
        ),
      ).called(1);
    });

    test(
      'returns AuthorizationFailure on 403 (no fallback to cache)',
      () async {
        when(
          () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
        ).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/x'),
            response: Response<dynamic>(
              requestOptions: RequestOptions(path: '/x'),
              statusCode: 403,
            ),
            type: DioExceptionType.badResponse,
          ),
        );

        final result = await repository.getToken(
          userId: userId,
          agentId: agentId,
        );

        check(result.exceptionOrNull()).isA<AuthorizationFailure>();
        verifyNever(() => secure.read(key: any(named: 'key')));
      },
    );

    test('falls back to local cache on transient network failure', () async {
      when(
        () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
      ).thenThrow(
        DioException(
          requestOptions: RequestOptions(path: '/x'),
          type: DioExceptionType.connectionTimeout,
        ),
      );
      when(
        () => secure.read(key: any(named: 'key')),
      ).thenAnswer((_) async => 'cached-tok');

      final result = await repository.getToken(
        userId: userId,
        agentId: agentId,
      );

      check(result.isSuccess()).isTrue();
      check(result.getOrNull()?.token).equals('cached-tok');
    });

    test(
      'returns NetworkFailure when network fails and cache is empty',
      () async {
        when(
          () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
        ).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/x'),
            type: DioExceptionType.connectionError,
          ),
        );

        final result = await repository.getToken(
          userId: userId,
          agentId: agentId,
        );

        check(result.isError()).isTrue();
        check(result.exceptionOrNull()).isA<NetworkFailure>();
      },
    );

    test('rejects empty agentId locally', () async {
      final result = await repository.getToken(userId: userId, agentId: '   ');
      check(result.exceptionOrNull()).isA<ValidationFailure>();
      verifyNever(
        () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
      );
    });
  });

  group('saveToken', () {
    test('saves to server and mirrors into local cache', () async {
      when(
        () => remote.putClientAgentToken(
          agentId: any(named: 'agentId'),
          request: any(named: 'request'),
        ),
      ).thenAnswer(
        (_) async => const ClientAgentTokenResponseDto(
          agentId: agentId,
          clientToken: 'tok',
        ),
      );

      final result = await repository.saveToken(
        userId: userId,
        agentId: agentId,
        clientToken: '  tok  ',
      );

      check(result.getOrNull()?.token).equals('tok');
      final captured =
          verify(
                () => secure.write(
                  key: any(named: 'key', that: contains(agentId)),
                  value: captureAny(named: 'value'),
                ),
              ).captured.single
              as String;
      check(captured.contains('"token":"tok"')).isTrue();
    });

    test('rejects token over the server cap before any HTTP call', () async {
      final long = 'a' * (ClientAgentTokenRequestDto.maxTokenLength + 1);
      final result = await repository.saveToken(
        userId: userId,
        agentId: agentId,
        clientToken: long,
      );

      check(result.exceptionOrNull()).isA<ValidationFailure>();
      verifyNever(
        () => remote.putClientAgentToken(
          agentId: any(named: 'agentId'),
          request: any(named: 'request'),
        ),
      );
      verifyNever(
        () => secure.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      );
    });

    test('returns mapped failure on 403 (no local mirroring)', () async {
      when(
        () => remote.putClientAgentToken(
          agentId: any(named: 'agentId'),
          request: any(named: 'request'),
        ),
      ).thenThrow(
        DioException(
          requestOptions: RequestOptions(path: '/x'),
          response: Response<dynamic>(
            requestOptions: RequestOptions(path: '/x'),
            statusCode: 403,
          ),
          type: DioExceptionType.badResponse,
        ),
      );

      final result = await repository.saveToken(
        userId: userId,
        agentId: agentId,
        clientToken: 'tok',
      );

      check(result.exceptionOrNull()).isA<AuthorizationFailure>();
      verifyNever(
        () => secure.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      );
    });
  });

  group('removeToken', () {
    test('clears server and local cache', () async {
      when(
        () => remote.putClientAgentToken(
          agentId: any(named: 'agentId'),
          request: any(named: 'request'),
        ),
      ).thenAnswer(
        (_) async => const ClientAgentTokenResponseDto(
          agentId: agentId,
          clientToken: null,
        ),
      );

      final result = await repository.removeToken(
        userId: userId,
        agentId: agentId,
      );

      check(result.isSuccess()).isTrue();
      verify(
        () => secure.delete(
          key: any(named: 'key', that: contains(agentId)),
        ),
      ).called(1);
    });

    test('does not delete local cache when server PUT fails', () async {
      when(
        () => remote.putClientAgentToken(
          agentId: any(named: 'agentId'),
          request: any(named: 'request'),
        ),
      ).thenThrow(
        DioException(
          requestOptions: RequestOptions(path: '/x'),
          type: DioExceptionType.connectionError,
        ),
      );

      final result = await repository.removeToken(
        userId: userId,
        agentId: agentId,
      );

      check(result.exceptionOrNull()).isA<NetworkFailure>();
      verifyNever(() => secure.delete(key: any(named: 'key')));
    });
  });

  group('readMany (AgentClientTokenReader bridge)', () {
    test(
      'returns local tokens without remote hydration when cache is warm',
      () async {
        when(
          () => secure.read(key: any(named: 'key')),
        ).thenAnswer(
          (_) async => _storedTokenEnvelope(
            'tok',
            savedAt: DateTime.now().toUtc(),
          ),
        );

        final map = await repository.readMany(
          userId: userId,
          agentIds: <String>[agentId],
        );

        check(map.length).equals(1);
        check(map[agentId]).equals('tok');
        verifyNever(
          () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
        );
      },
    );

    test(
      'hydrates missing local tokens from server and mirrors cache',
      () async {
        const secondAgentId = '22222222-2222-2222-8222-222222222222';
        when(
          () => secure.read(key: any(named: 'key')),
        ).thenAnswer((_) async => null);
        when(
          () => remote.fetchClientAgentToken(agentId: any(named: 'agentId')),
        ).thenAnswer((invocation) async {
          final id = invocation.namedArguments[#agentId] as String;
          return ClientAgentTokenResponseDto(
            agentId: id,
            clientToken: 'tok-$id',
          );
        });

        final map = await repository.readMany(
          userId: userId,
          agentIds: const <String>[agentId, secondAgentId],
        );

        check(map.length).equals(2);
        check(map[agentId]).equals('tok-$agentId');
        check(map[secondAgentId]).equals('tok-$secondAgentId');
        verify(
          () => remote.fetchClientAgentToken(agentId: agentId),
        ).called(1);
        verify(
          () => remote.fetchClientAgentToken(agentId: secondAgentId),
        ).called(1);
        verify(
          () => secure.write(
            key: any(named: 'key', that: contains(agentId)),
            value: any(named: 'value'),
          ),
        ).called(1);
        verify(
          () => secure.write(
            key: any(named: 'key', that: contains(secondAgentId)),
            value: any(named: 'value'),
          ),
        ).called(1);
      },
    );

    test('revalidates stale local token and updates the cache', () async {
      when(
        () => secure.read(key: any(named: 'key')),
      ).thenAnswer(
        (_) async => _storedTokenEnvelope(
          'stale-token',
          savedAt: DateTime.now().toUtc().subtract(const Duration(minutes: 2)),
        ),
      );
      when(
        () => remote.fetchClientAgentToken(agentId: agentId),
      ).thenAnswer(
        (_) async => const ClientAgentTokenResponseDto(
          agentId: agentId,
          clientToken: 'fresh-token',
        ),
      );

      final map = await repository.readMany(
        userId: userId,
        agentIds: const <String>[agentId],
      );

      check(map[agentId]).equals('fresh-token');
      verify(() => remote.fetchClientAgentToken(agentId: agentId)).called(1);
    });

    test(
      'authoritative 403 hydration clears local token and excludes it',
      () async {
        when(
          () => secure.read(key: any(named: 'key')),
        ).thenAnswer(
          (_) async => _storedTokenEnvelope(
            'stale-token',
            savedAt: DateTime.now().toUtc().subtract(
              const Duration(minutes: 2),
            ),
          ),
        );
        when(
          () => remote.fetchClientAgentToken(agentId: agentId),
        ).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/x'),
            response: Response<dynamic>(
              requestOptions: RequestOptions(path: '/x'),
              statusCode: 403,
            ),
            type: DioExceptionType.badResponse,
          ),
        );

        final map = await repository.readMany(
          userId: userId,
          agentIds: const <String>[agentId],
        );

        check(map.containsKey(agentId)).isFalse();
        verify(
          () => secure.delete(
            key: any(named: 'key', that: contains(agentId)),
          ),
        ).called(1);
      },
    );

    test(
      'keeps a stale local token when revalidation fails transiently',
      () async {
        when(
          () => secure.read(key: any(named: 'key')),
        ).thenAnswer(
          (_) async => _storedTokenEnvelope(
            'stale-token',
            savedAt: DateTime.now().toUtc().subtract(
              const Duration(minutes: 2),
            ),
          ),
        );
        when(
          () => remote.fetchClientAgentToken(agentId: agentId),
        ).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/x'),
            type: DioExceptionType.connectionError,
          ),
        );

        final map = await repository.readMany(
          userId: userId,
          agentIds: const <String>[agentId],
        );

        check(map[agentId]).equals('stale-token');
        verifyNever(
          () => secure.delete(
            key: any(named: 'key', that: contains(agentId)),
          ),
        );
      },
    );

    test(
      'keeps readMany resilient when hydration fails for one agent',
      () async {
        const secondAgentId = '22222222-2222-2222-8222-222222222222';
        when(
          () => secure.read(key: any(named: 'key')),
        ).thenAnswer((_) async => null);
        when(() => remote.fetchClientAgentToken(agentId: agentId)).thenAnswer(
          (_) async => const ClientAgentTokenResponseDto(
            agentId: agentId,
            clientToken: 'tok',
          ),
        );
        when(
          () => remote.fetchClientAgentToken(agentId: secondAgentId),
        ).thenThrow(
          DioException(
            requestOptions: RequestOptions(path: '/x'),
            type: DioExceptionType.connectionError,
          ),
        );

        final map = await repository.readMany(
          userId: userId,
          agentIds: const <String>[agentId, secondAgentId],
        );

        check(map.length).equals(1);
        check(map[agentId]).equals('tok');
        check(map.containsKey(secondAgentId)).isFalse();
      },
    );
  });
}
