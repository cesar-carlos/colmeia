# PWA implementation

| Change | Entry point | Focused checks |
| --- | --- | --- |
| Update prompt, reload, install | [Status host](../../lib/features/pwa/presentation/pwa_status_host.dart), [client](../../web/pwa-client.js), [worker](../../web/pwa-worker.js) | [Browser suite](../../tool/pwa-tests/) on [packaged output](web_guide.md#run-and-build) |
| Offline permission or clock skew | [Authorization gateway](../../lib/features/pwa/data/pwa_authorization_gateway.dart), [grant](../../lib/features/pwa/domain/offline_authorization.dart) | [Gateway](../../test/features/pwa/pwa_authorization_gateway_test.dart), [session](../../test/features/pwa/auth_offline_test.dart) |
| Incomplete download or missing report | [Package service](../../lib/features/pwa/application/pwa_package_service.dart), [dataset loader](../../lib/features/pwa/data/pwa_dataset_loader.dart), [store](../../lib/features/pwa/data/offline_package_store.dart) | [Publication](../../test/features/pwa/offline_package_test.dart), [projection](../../test/features/pwa/offline_report_projection_test.dart) |
| Notification consent, subscription, logout | [Push client](../../lib/features/pwa/data/pwa_push_client.dart), [platform adapter](../../lib/core/pwa/pwa_platform_web.dart) and [routes](web_guide.md#web-push) | [Push client tests](../../test/features/pwa/pwa_push_client_test.dart) |

## Boundaries and follow-up

- Selected packages cover 30 days including a partial current day. The user and
  agent grant expires within 24 hours. For automatic refresh or consolidated
  facts see [cache ownership](../cache_repo/README.md#change-map).
- Test a disconnected browser separately from an unreachable hub. See the
  [connectivity limitation](web_guide.md#connectivity-limitation).
- [Open acceptance checks](web_guide.md#recorded-validation-and-acceptance-gaps)
  track live package publication, installed-browser use and Push delivery.
  [Historical deployments](web_history.md) identify the builds tested.
