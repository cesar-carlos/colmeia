import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/logging/app_logger.dart';
import 'package:dio/dio.dart';
import 'package:result_dart/result_dart.dart';

/// Reads a cached value after a remote failure. The cause is null for
/// failures without an underlying [DioException].
typedef CacheFallbackReader<T> = Future<T?> Function(DioException? cause);

/// Returns the remote value or a usable cached value. Session and permission
/// failures always bypass the cache. A missing or unreadable fallback preserves
/// the original failure, including its retry information and caller context.
Future<AppResult<T>> withRepositoryErrorMapping<T extends Object>({
  required Future<T> Function() action,
  required String fallbackMessage,
  required String fallbackUserMessage,
  required Map<String, Object?> context,
  CacheFallbackReader<T>? cacheFallback,
}) async {
  try {
    final value = await action();
    return Success<T, AppFailure>(value);
  } on Object catch (error, stackTrace) {
    final dioCause = _resolveDioCause(error);
    if (cacheFallback != null &&
        error is! SessionFailure &&
        error is! AuthorizationFailure &&
        (dioCause == null || !isDioUnauthorizedOrForbidden(dioCause))) {
      try {
        final cached = await cacheFallback(dioCause);
        if (cached != null) {
          return Success<T, AppFailure>(cached);
        }
      } on Object catch (cacheError, cacheStack) {
        // Keep the primary failure and retry metadata. Decoder errors may
        // include private cached values, so log only the type and operation.
        AppLogger.warning(
          'Repository cache fallback failed',
          context: {
            'operation': ?context['operation'],
            'errorType': cacheError.runtimeType.toString(),
          },
          stackTrace: cacheStack,
        );
      }
    }
    return Failure<T, AppFailure>(
      mapToAppFailure(
        error,
        stackTrace: stackTrace,
        fallbackMessage: fallbackMessage,
        fallbackUserMessage: fallbackUserMessage,
        context: context,
      ),
    );
  }
}

/// Convenience overload for callers without a cache fallback path:
/// just wraps `try / catch / mapToAppFailure` in a single expression.
Future<AppResult<T>> withRepositoryErrorMappingNoCache<T extends Object>({
  required Future<T> Function() action,
  required String fallbackMessage,
  required String fallbackUserMessage,
  required Map<String, Object?> context,
}) {
  return withRepositoryErrorMapping<T>(
    action: action,
    fallbackMessage: fallbackMessage,
    fallbackUserMessage: fallbackUserMessage,
    context: context,
  );
}

DioException? _resolveDioCause(Object error) {
  if (error is DioException) {
    return error;
  }
  if (error is AppFailure) {
    final cause = error.cause;
    if (cause is DioException) {
      return cause;
    }
  }
  return null;
}
