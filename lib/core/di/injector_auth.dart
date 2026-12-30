import 'package:colmeia/core/cache/app_cache_store.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/core/pwa/pwa_platform.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_facts_store.dart';
import 'package:colmeia/features/auth/application/auth_login_preferences_service.dart';
import 'package:colmeia/features/auth/application/auth_registration_preferences_service.dart';
import 'package:colmeia/features/auth/application/usecases/change_password_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/login_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/logout_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/read_current_user_profile_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/read_password_recovery_status_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/read_registration_status_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/register_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/request_password_recovery_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/reset_password_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/restore_session_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/retry_client_registration_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/update_current_user_profile_use_case.dart';
import 'package:colmeia/features/auth/application/usecases/upload_client_thumbnail_use_case.dart';
import 'package:colmeia/features/auth/data/datasources/auth_local_datasource.dart';
import 'package:colmeia/features/auth/data/datasources/auth_remote_datasource.dart';
import 'package:colmeia/features/auth/data/repositories/auth_repository_impl.dart';
import 'package:colmeia/features/auth/data/repositories/client_registration_repository_impl.dart';
import 'package:colmeia/features/auth/domain/repositories/auth_repository.dart';
import 'package:colmeia/features/auth/domain/repositories/client_registration_repository.dart';
import 'package:colmeia/features/auth/presentation/controllers/auth_controller.dart';
import 'package:colmeia/features/pwa/application/pwa_package_service.dart';
import 'package:colmeia/features/pwa/domain/push_subscriptions.dart';
import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';

void registerInjectorAuth(GetIt getIt) {
  getIt
    ..registerLazySingleton<AuthLoginPreferencesService>(
      () => AuthLoginPreferencesService(getIt<SharedPreferences>()),
    )
    ..registerLazySingleton<AuthRegistrationPreferencesService>(
      () => AuthRegistrationPreferencesService(getIt<SharedPreferences>()),
    )
    ..registerLazySingleton<ClientRegistrationRepository>(
      () => ClientRegistrationRepositoryImpl(
        remoteDataSource: getIt<AuthRemoteDataSource>(),
      ),
    )
    ..registerLazySingleton<AuthRepository>(
      () => AuthRepositoryImpl(
        localDataSource: getIt<AuthLocalDataSource>(),
        remoteDataSource: getIt<AuthRemoteDataSource>(),
        appCacheStore: getIt<AppCacheStore>(),
        sessionEvents: getIt<AuthSessionEvents>(),
        offlineSessionAllowed: (user) async => getIt<PwaPlatform>().online
            ? null
            : getIt<PwaPackageService>().canRestoreOffline(user),
        beforeCacheClear: () async {
          // Session decoding can fail before the user-specific cleanup runs.
          try {
            getIt<PwaPackageService>().invalidateSession();
            getIt<PwaPlatform>().broadcastLogout();
          } finally {
            if (getIt.isRegistered<AgentQueryFactsStore>()) {
              await getIt<AgentQueryFactsStore>().invalidatePendingWrites();
            }
          }
        },
        beforeLocalLogout: (user) async {
          await Future.wait<void>([
            getIt<PwaPackageService>().clearUser(user),
            if (getIt<PwaPlatform>().supported)
              getIt<PushSubscriptions>().disable(user).catchError((Object _) {
                AppLogger.warning('PWA push removal pending reconciliation');
              }),
          ]);
        },
      ),
    )
    ..registerLazySingleton<LoginUseCase>(
      () => LoginUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<RestoreSessionUseCase>(
      () => RestoreSessionUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<RegisterUseCase>(
      () => RegisterUseCase(getIt<ClientRegistrationRepository>()),
    )
    ..registerLazySingleton<ReadRegistrationStatusUseCase>(
      () =>
          ReadRegistrationStatusUseCase(getIt<ClientRegistrationRepository>()),
    )
    ..registerLazySingleton<RetryClientRegistrationUseCase>(
      () =>
          RetryClientRegistrationUseCase(getIt<ClientRegistrationRepository>()),
    )
    ..registerLazySingleton<ReadCurrentUserProfileUseCase>(
      () => ReadCurrentUserProfileUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<UpdateCurrentUserProfileUseCase>(
      () => UpdateCurrentUserProfileUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<UploadClientThumbnailUseCase>(
      () => UploadClientThumbnailUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<ChangePasswordUseCase>(
      () => ChangePasswordUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<RequestPasswordRecoveryUseCase>(
      () => RequestPasswordRecoveryUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<ReadPasswordRecoveryStatusUseCase>(
      () => ReadPasswordRecoveryStatusUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<ResetPasswordUseCase>(
      () => ResetPasswordUseCase(getIt<AuthRepository>()),
    )
    ..registerLazySingleton<LogoutUseCase>(
      () => LogoutUseCase(getIt<AuthRepository>()),
    )
    // Process lifetime — [ColmeiaBootstrap] must not dispose via Provider.
    ..registerLazySingleton<AuthController>(
      () => AuthController(
        loginUseCase: getIt<LoginUseCase>(),
        logoutUseCase: getIt<LogoutUseCase>(),
        restoreSessionUseCase: getIt<RestoreSessionUseCase>(),
        authSessionEvents: getIt<AuthSessionEvents>(),
        registrationPreferencesService:
            getIt<AuthRegistrationPreferencesService>(),
      ),
      dispose: (controller) => controller.dispose(),
    );
}
