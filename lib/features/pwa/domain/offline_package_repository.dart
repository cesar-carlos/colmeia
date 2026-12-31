import 'package:colmeia/features/pwa/domain/offline_authorization.dart';
import 'package:colmeia/features/pwa/domain/offline_package.dart';

abstract interface class OfflinePackageRepository {
  /// Confirm the staged data before activation. If [onPublished] fails,
  /// restore the previous generation while the caller holds the agent lock.
  Future<void> publish(
    OfflinePackage package, {
    void Function()? beforeCommit,
    Future<void> Function()? onPublished,
  });
  Future<OfflinePackage?> read(String user, String agent, DateTime now);
  Future<void> remove(String user, String agent);
  Future<void> clearUser(String user);
}

// This port isolates the authenticated server grant from offline orchestration.
// ignore: one_member_abstracts
abstract interface class OfflineAuthorizationGateway {
  Future<OfflineAuthorization> authorize(String agent);
}
