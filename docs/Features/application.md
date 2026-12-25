# Application, access and shared UI

## Navigation

| Change | Entry point | Focused checks |
| --- | --- | --- |
| Startup or ownership | [Bootstrap](../../lib/app/bootstrap.dart) and [registration order](../../lib/core/di/injector.dart), then the matching `injector_*.dart` | [DI graph](../../test/core/di/injector_graph_test.dart), [order](../../test/core/di/injector_registration_order_test.dart) |
| Destination, shell tab, deep link | [AppRoute](../../lib/app/router/app_routes.dart), [router](../../lib/app/router/app_router.dart), feature `presentation/routes/` | [Route metadata](../../test/app/router/app_routes_test.dart), [shell](../../test/app/router/shell_section_navigation_test.dart) |
| Old bookmarks, registration or reset links | [Legacy redirect](../../lib/app/router/app_legacy_route_redirect.dart), then [auth redirect](../../lib/features/auth/presentation/routes/auth_redirect.dart) | [Legacy paths](../../test/app/router/legacy_reports_path_test.dart), [guards](../../test/features/auth/presentation/routes/auth_redirect_test.dart) |

`/reports` is a retired path. For the active **Relatórios** tab use [sales](reports.md).

## Identity and scope

| Symptom | Trace first | Focused checks |
| --- | --- | --- |
| Login, restore, refresh or logout | [Auth controller](../../lib/features/auth/presentation/controllers/auth_controller.dart) and [HTTP interceptor](../../lib/core/network/auth_interceptor.dart) | [Controller](../../test/features/auth/presentation/controllers/auth_controller_test.dart), [refresh](../../test/core/network/auth_interceptor_test.dart) |
| Profile edit or wrong active store | [Account settings](../../lib/features/settings/presentation/controllers/client_account_settings_controller.dart) or [user context](../../lib/features/user_context/presentation/controllers/current_user_context_controller.dart) | [Context](../../test/features/user_context/presentation/controllers/current_user_context_controller_test.dart) |
| Agent access or request | [Client agents](../../lib/features/client_agents/presentation/controllers/client_agents_controller.dart) | [Submission](../../test/features/client_agents/presentation/controllers/client_agents_controller_submit_test.dart) |
| Agent metadata | [Metadata repository](../../lib/features/agent_meta/data/repositories/agent_meta_repository_impl.dart) | [Mapping](../../test/features/agent_meta/data/repositories/agent_meta_repository_impl_test.dart) |

Check the authenticated identity and allowed scope before tracing SQL. For online
status use [presence](socket/README.md#transport). For offline restoration use
[PWA authorization](../install/pwa.md).

## Presentation

- Labels and translations start in [ARB files](../../lib/l10n/) and [l10n.yaml](../../l10n.yaml).
  Check [Portuguese synchronization](../../tool/sync_pt_locale_arb.dart) before regeneration.
- For colors, start in [design tokens](../../lib/shared/design_system/) and
  [theme](../../lib/app/theme/). For input, inspect [shared forms](../../lib/shared/forms/)
  and the consuming widget. Check the corresponding [shared tests](../../test/shared/)
  and affected feature tests.
- For report-specific failure copy use the [query presentation path](socket/README.md#query-path).
