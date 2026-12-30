import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/features/user_context/data/datasources/user_context_local_datasource.dart';
import 'package:colmeia/features/user_context/data/datasources/user_context_remote_datasource.dart';
import 'package:colmeia/features/user_context/domain/entities/current_user_context.dart';
import 'package:colmeia/features/user_context/domain/repositories/user_context_repository.dart';
import 'package:dio/dio.dart';
import 'package:result_dart/result_dart.dart';

class UserContextRepositoryImpl implements UserContextRepository {
  UserContextRepositoryImpl({
    required this._localDataSource,
    required this._remoteDataSource,
    this.offlineContextLoader,
  });

  final Future<CurrentUserContext?> Function(String user)? offlineContextLoader;

  final UserContextLocalDataSource _localDataSource;
  final UserContextRemoteDataSource _remoteDataSource;

  @override
  Future<AppResult<CurrentUserContext>> loadUserContext({
    required String userId,
  }) async {
    if (userId.trim().isEmpty) {
      return const Failure(
        ValidationFailure(
          message: 'User id is empty',
          userMessage: 'Identificador do usuário inválido.',
        ),
      );
    }
    try {
      final context =
          await offlineContextLoader?.call(userId) ??
          await _loadRemoteContext(userId);
      if (!context.isValidFor(userId)) {
        return const Failure(
          AuthorizationFailure(
            message: 'User context does not match the requested user or store access',
            userMessage:
                'Não foi possível confirmar o acesso do usuário à loja.',
          ),
        );
      }
      return Success(context);
    } on DioException catch (error, stackTrace) {
      final statusCode = error.response?.statusCode;
      return Failure<CurrentUserContext, AppFailure>(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to load user context',
          fallbackUserMessage: switch (statusCode) {
            401 =>
              'Sua sessao expirou. Entre novamente para carregar seu contexto.',
            403 =>
              'Sua conta nao possui acesso ao contexto solicitado no momento.',
            404 => 'Nao foi possivel encontrar os dados da sua conta.',
            _ => 'Nao foi possivel carregar permissoes e lojas do usuario.',
          },
          context: <String, Object?>{
            'operation': 'loadUserContext',
            'userId': userId,
            'statusCode': statusCode,
          },
        ),
      );
    } on Object catch (error, stackTrace) {
      AppLogger.error(
        'Unable to load user context',
        context: <String, Object?>{
          'operation': 'loadUserContext',
          'userId': userId,
        },
        error: error,
        stackTrace: stackTrace,
      );
      return Failure<CurrentUserContext, AppFailure>(
        mapToAppFailure(
          error,
          stackTrace: stackTrace,
          fallbackMessage: 'Unable to load user context',
          fallbackUserMessage:
              'Nao foi possivel carregar permissoes e lojas do usuario.',
          context: <String, Object?>{
            'operation': 'loadUserContext',
            'userId': userId,
          },
        ),
      );
    }
  }

  Future<CurrentUserContext> _loadRemoteContext(String userId) async {
    final persisted = await _localDataSource.readActiveStoreId(userId);
    final model = await _remoteDataSource.loadUserContext(userId: userId);
    return model.toEntity(persistedActiveStoreId: persisted);
  }

  @override
  Future<void> persistActiveStoreId({
    required String userId,
    required String storeId,
  }) async {
    try {
      await _localDataSource.saveActiveStoreId(
        userId: userId,
        storeId: storeId,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.error(
        'Failed to persist active store id',
        context: <String, Object?>{
          'operation': 'persistActiveStoreId',
          'userId': userId,
          'storeId': storeId,
        },
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  @override
  Future<void> clearPersistedActiveStoreId({
    required String userId,
  }) async {
    try {
      await _localDataSource.clearActiveStoreId(userId);
    } on Object catch (error, stackTrace) {
      AppLogger.error(
        'Failed to clear persisted active store id',
        context: <String, Object?>{
          'operation': 'clearPersistedActiveStoreId',
          'userId': userId,
        },
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
