import 'package:colmeia/features/user_context/data/models/user_access_scope_model.dart';
import 'package:colmeia/features/user_context/data/models/user_profile_model.dart';
import 'package:colmeia/features/user_context/domain/entities/access/dashboard_access_grant.dart';
import 'package:colmeia/features/user_context/domain/entities/access/store_scope.dart';
import 'package:colmeia/features/user_context/domain/entities/current_user_context.dart';
import 'package:colmeia/features/user_context/domain/entities/current_user_scope.dart';
import 'package:colmeia/features/user_context/domain/entities/user_permission.dart';

class CurrentUserContextModel {
  const CurrentUserContextModel({
    required this.profile,
    required this.access,
    required this.activeStoreId,
  });

  factory CurrentUserContextModel.fromJson(Map<String, dynamic> json) {
    return CurrentUserContextModel(
      profile: UserProfileModel.fromJson(json),
      access: UserAccessScopeModel.fromJson(json),
      activeStoreId: json['activeStoreId'] as String,
    );
  }

  final UserProfileModel profile;
  final UserAccessScopeModel access;
  final String activeStoreId;

  String get userId => profile.id;
  String get name => profile.name;
  String get roleLabel => profile.roleLabel;
  String get corporateEmail => profile.corporateEmail;
  String get phone => profile.phone;
  List<StoreScope> get allowedStores => access.allowedStores;
  Set<UserPermission> get permissions => access.permissions;
  List<DashboardAccessGrant> get dashboardGrants => access.dashboardGrants;

  Map<String, Object?> toJson() => {
    'userId': profile.id,
    'name': profile.name,
    'roleLabel': profile.roleLabel,
    'corporateEmail': profile.corporateEmail,
    'phone': profile.phone,
    'firstName': profile.firstName,
    'lastName': profile.lastName,
    'thumbnailUrl': profile.thumbnailUrl,
    'activeStoreId': activeStoreId,
    'allowedStores': [
      for (final store in access.allowedStores)
        {'id': store.id, 'name': store.name},
    ],
    'permissions': access.permissions.map((value) => value.name).toList(),
    'dashboardGrants': [
      for (final grant in access.dashboardGrants)
        {
          'dashboardId': grant.dashboardId,
          'allowedFilterKeys': grant.allowedFilterKeys.toList(),
          'allowedActions': grant.allowedActions.toList(),
        },
    ],
  };

  CurrentUserContext toEntity({String? persistedActiveStoreId}) {
    final scope = CurrentUserScope(
      profile: profile.toEntity(),
      access: access.toEntity(),
    );
    return CurrentUserContext(
      scope: scope,
      activeStoreId:
          persistedActiveStoreId != null &&
              persistedActiveStoreId.trim().isNotEmpty &&
              scope.canAccessStore(persistedActiveStoreId)
          ? persistedActiveStoreId
          : activeStoreId,
    );
  }
}
