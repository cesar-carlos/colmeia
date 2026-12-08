# Web guide — Colmeia

Supported application targets are Android, Windows desktop, and Web. Native
iOS development, CI builds, and App Store/TestFlight distribution are discontinued.

For the current implementation inventory, corrections and ordered backlog, see
the [Web/PWA review plan](web_pwa_review_plan.md).

## Production release 1.8.0+43 — 2026-12-08

Published source `2cf62433155e4c3cf889580a67880bc869e42bfa` (tag `v1.8.0`)
as PWA package `bfac0c7ac90a0a1c3429`. Adds Purchases with cashback and the
report/contact/pagination corrections described in the release guide.

All 57 files passed SHA-256 verification. Precache contains 52 files and
51,157,773 bytes. Archive SHA-256:
`a0d948a988a879e319f6884e517d7e0885603b051c48427a01e3e74a2f5c364f`.
Evidence under `/var/www/colmeia/` includes `release-1.8.0-source.json`, checksums,
verification logs, previous target and before/after container inventories.
The atomic symlink switch retains `e47c5c1fa21e1ae92510` (1.7.0+42) for rollback.

Public `/`, `/sales/cashback`, `/main.dart.js`, `/pwa-worker.js`, `/manifest.json`
and `/version.json` returned HTTP 200 with hashes matching the local artifact.
Version metadata confirms 1.8.0/build 43. Nginx validation passed and the service
remained active; container IDs/names were unchanged. No service restart, Nginx
reload, database migration or Plug Server change was performed.

Local checks: clean static analysis, formatting of 2,478 files, 4,148 passing
non-E2E tests and one pre-existing skip, 60 tooling tests, 31 installer tests and
eight production PWA/browser scenarios. Live SQL and visual evidence remains in
`../bridge_agent_sql_api_options.md`. Public route verification does not establish
an authenticated production business-flow test. The local Web build uses Flutter
3.50.2; CI validates the tagged source with the repository-pinned SDK.

Release runs: [Flutter CI](https://github.com/cesar-carlos/colmeia/actions/runs/48164163173)
and [native release](https://github.com/cesar-carlos/colmeia/actions/runs/48164202119).
Both workflows completed successfully. Windows EXE, signed Android APK/AAB and
their SHA-256 files are published in v1.8.0; the Windows appcast was updated.
Deployment documentation and subsequent appcast changes do not alter the Web
artifact identified above.

## Production release 1.7.0+42 — 2026-12-08

Published source `01406b9887d179787e7dde3b495aac11c28a5193` (tag `v1.7.0`)
as PWA package `e47c5c1fa21e1ae92510`. This release adds the Cashback report hub,
standard branch/filter selection, utilization indicator, charts and server-paginated
customer/review grids. The expiry-balance estimate remains excluded from the UI
pending ERP expiration-writeoff validation; no offline-package or scheduler scope
was added.

The production build uses the Colmeia same-origin API, local renderer and custom
worker. All 57 uploaded files passed SHA-256 verification; precache contains 52
files / 51,097,583 bytes. Archive SHA-256:
`0e127a71d6c37190dce9ddc9ded30b8dc19f3f190e9313d2b74b3125eeaddf42`.
Server evidence under `/var/www/colmeia/` includes `release-1.7.0-source.json`,
`release-1.7.0.sha256`, `release-1.7.0-verified.log`, the previous target and
before/after container inventories. The atomic symlink switch retains package
`574e233ec319636f528d` (1.6.18+41) for rollback.

Public `/`, `/sales/cashback`, `/main.dart.js`, `/pwa-worker.js`, `/manifest.json`
and `/version.json` returned HTTP 200 and hashes matching the local package.
Version metadata confirms 1.7.0/build 42. Nginx remained active, configuration
validation passed and running container IDs/names were unchanged. No Nginx reload,
service restart, database migration or Plug Server change was performed.

Local release checks: clean static analysis, 4,133 passing non-E2E tests (one
pre-existing fullscreen-navigation skip), 60 tooling tests, 31 installer tests and
eight production PWA/browser scenarios. Live Cashback repository and pagination
evidence is documented in `../bridge_agent_sql_api_options.md`; public route
checks are shell-delivery checks, not a new authenticated business-flow test.
The Web artifact was built locally with Flutter 3.50.2; CI validates the tagged
source using repository-pinned Flutter 3.47.0.

CI and native release evidence:
[Flutter CI](https://github.com/cesar-carlos/colmeia/actions/runs/48149142727),
[tagged release](https://github.com/cesar-carlos/colmeia/actions/runs/48149226339).
Later deployment-documentation/appcast commits do not change this Web artifact.

## Run and build

Use the Flutter version in `tool/flutter_ci_version.txt` (or the repository
`FLUTTER_CI_VERSION` override), then run:

```bash
flutter pub get
flutter run -d chrome
flutter build web --release --no-web-resources-cdn
python tool/package_pwa.py
```

The supported production build is the default JavaScript target. WebAssembly
is not part of the validated target; the current Socket.IO dependency emits a
Wasm compatibility warning during Flutter's optional dry run.

The production output is `build/web/`. Flutter CI builds this target and uploads
it as the `colmeia-web` workflow artifact. Hosting deployment is separate from
Windows/Android GitHub Releases and is not automatic.

For a subdirectory deployment, build with its base path, including both slashes:

```bash
flutter build web --release --no-web-resources-cdn --base-href /colmeia/
python tool/package_pwa.py
```

## Hosting and API configuration

- Serve the entire `build/web/` directory over HTTPS (localhost is suitable for
  development). Secure browser storage requires a secure context.
- The app uses path-based routes. Configure the server to serve `index.html`
  for application routes such as `/login`, while serving existing assets normally.
  Apply the same fallback under the chosen base path for subdirectory deployments.
- Configure `API_BASE_URL` using the existing environment/dart-define mechanism.
  An HTTPS application must connect to HTTPS APIs and secure WebSockets.
- Allow the Web origin in the API/Socket server configuration. REST preflight
  requests must allow the authentication and content headers used by the app.
  Browser restrictions cannot be bypassed by Flutter code.
- Treat bundled environment assets and dart-defines as public. Never include
  backend credentials, private signing keys, or local E2E secrets in a Web build.
- Deploy assets together and avoid long-lived caching of `index.html` and bootstrap
  files so releases do not leave users loading stale application code.

## Local component review — 2026-11-17

The responsive component corrections are included in production version
`1.6.15+38`. The
[responsiveness review](web_pwa_review_plan.md#shared-component-responsiveness-review-2026-11-17)
records the component changes and their visual validation limits.

## Production version 1.6.18+41 — 2026-11-28

Published source `5dc8f1a5` (tag `v1.6.18`) as PWA package
`574e233ec319636f528d`. Fixes presence reconciliation, stale/incomplete caches,
event ordering, listener cleanup, session fencing and polling cancellation.
The exact-commit [Flutter CI](https://github.com/cesar-carlos/colmeia/actions/runs/46161853086)
passed analysis, all four test shards, Web and Android smoke builds before activation.
Local validation passed 807 focused regressions, 60 release-tool tests and eight
production PWA worker/browser checks. Native assets are delivered by the
[tagged release](https://github.com/cesar-carlos/colmeia/actions/runs/46161864189).

All 57 deployed files passed SHA-256 verification. The precache contains 52 files
and 51,016,851 bytes. Evidence under `/var/www/colmeia/` includes
`release-1.6.18.sha256`, `release-1.6.18-verified.log`,
`release-1.6.18-previous.txt` and before/after container inventories.
The atomic switch preserves `/var/www/colmeia/releases/b838c78d40ac0f3d8330`
(1.6.17+40) for rollback. Nginx stayed active and container IDs/names were unchanged;
no service restart, Nginx reload or database migration was required.

Public version metadata confirmed 1.6.18/build 41 and the package ID above.
`/`, `/dashboard`, `/main.dart.js`, `/pwa-worker.js` and `/api/v1/health` returned
HTTP 200. These checks do not establish authenticated visual or live SQL acceptance;
the previously documented E2E limitations remain. The hub was not modified.

## Production version 1.6.17+40 — 2026-11-23

Published source `dfbf7055` (tag `v1.6.17`) as PWA package
`b838c78d40ac0f3d8330`. Includes payment-method change allocation, aggregate
completeness checks and the product-margin duplicate-scrollbar correction.
The exact-commit [Flutter CI](https://github.com/cesar-carlos/colmeia/actions/runs/45241622123)
passed all four test shards, analysis, Web and both Android smoke builds before
activation. Local production-browser/worker checks passed all eight scenarios.

All 57 deployed files were verified with SHA-256. Cache installation contains
52 files / 51,014,830 bytes. Evidence under `/var/www/colmeia/`:
`release-1.6.17.sha256`, `release-1.6.17-verified.log`,
`release-1.6.17-previous.txt`, and the before/after container inventories.
The atomic symlink switch preserved rollback to
`/var/www/colmeia/releases/e727c4076b3864bb19af` (1.6.16+39).

Public `version.json` confirmed 1.6.17/build 40 and `pwa-release.json` confirmed
the package above. `/`, `/dashboard`, `/main.dart.js`, `/pwa-worker.js` and
`/api/v1/health` returned HTTP 200. Nginx remained active; container IDs/names
were unchanged. No Nginx reload, service restart or database migration was used.

Live SQL acceptance remains limited by the HTTP 503 agent timeout and the
numeric fixture's `Not authorized` rejection documented in the
[release guide](release_guide.md#version-161740--2026-11-23).
HTTP checks do not prove authenticated report results or visual behavior.
Existing PWA clients must accept the available update to load the new code.

## Production version 1.6.16+39 — 2026-11-21

Published source `593d86c2` (tag `v1.6.16`) as PWA package
`e727c4076b3864bb19af`. This includes the visible replacement-cost selector and
taller, vertically scrolling product-margin page, plus the prior local.env fix.
The release contains 52 precached files; all 57 deployed files passed SHA-256
verification before the atomic switch of `/var/www/colmeia/current`.

The previous package `8fc19c1f6a5537494aec` remains available for rollback.
Evidence: `/var/www/colmeia/release-1.6.16.sha256`,
`release-1.6.16-verified.log` and `release-1.6.16-previous.txt`.
The public `version.json` confirms version 1.6.16, build 39; `pwa-release.json`
confirms the package identity. No Nginx reload or service restart was performed.
Local analysis and eight PWA tests passed, including root/subdirectory offline
navigation and interrupted updates. The 25 report/controller/dropdown tests had
also passed. These checks do not constitute authenticated visual acceptance of
the report in production.

## Post-deployment log review and Web hotfix — 2026-11-21

At 17:57 UTC, the current PWA package became `8fc19c1f6a5537494aec`
(52 files, 51,012,790 bytes), retaining application version `1.6.15+38`.
The tagged deployment described below is the baseline; this Web hotfix adds the
correction in `lib/core/config/app_dotenv_loader.dart`. It checks the
asset manifest before loading optional `local.env`, avoiding a request for a file
that production intentionally does not bundle. It does not publish new native
installers or a new GitHub release. The source and regression tests are versioned
together with this deployment record.

The initial post-release window starting at 17:49 UTC contained 76 Colmeia
requests: 73 HTTP 200, two HTTP 304 and one HTTP 404 for the absent optional env
file. There were no API requests, rate-limit rejections or 5xx in that window.
The Nginx error log was empty. Hub records were info-level cumulative metrics,
with no increase in timeout/circuit rejection counters; they were not new timeout
events. Earlier daily HTTP 499 responses predated this release and indicate the
client closed the request, not proof of a new server failure.

Four configuration tests, static analysis and eight PWA browser/worker tests
passed. Fresh Chromium against production confirmed no request for `local.env`,
no HTTP error responses, no JavaScript page errors and successful offline boot.
This anonymous smoke does not validate authenticated panels, package downloads or
Push. Sentry DSN remains empty in this Web build, so client-side errors are not
centrally collected by Sentry; Nginx logs alone cannot establish UI error absence.

Archive SHA-256:
`6e6bfdb4390e5904ffe630f274402105bd399b2e7fa3c8ad40411a9730e88353`.
Server evidence is under `/var/www/colmeia/`: `postdeploy-env.sha256`,
`postdeploy-env-verified.log` and `postdeploy-env.patch`. All file hashes matched
before atomic activation. Previous package `e6819d3db9646192b45a` remains available
for rollback. Nginx configuration and other services were not changed/restarted.

## Server cleanup — 2026-11-21

At 18:00 UTC, cleanup removed six obsolete extracted packages and five redundant
upload archives from `/var/www/colmeia`, freeing 388,182,016 bytes (about 370 MiB).
The directory decreased from about 468 MiB to 98 MiB.

Retained packages:

- Active: `8fc19c1f6a5537494aec`, served through `current`.
- Immediate rollback: `e6819d3db9646192b45a`, the tagged `1.6.15+38` build.

Removed packages: `4ef1f35cb04f16cabb5e`, `02bbbcfcca4443378706`,
`041f33e1fe0ad9c9022d`, `c3241ce5fdc51a131aab`, `fc2638f77822c3980641`
and `c13d53bfaab6261f8f92`. Upload archives for 1.6.12–1.6.15 and the env hotfix
were deleted after verifying the retained extracted files against their manifests.
The archive hashes above remain historical evidence, not available archive files.

The cleanup validated absolute paths and checked that no target was the active
package or rollback. Checksums, source patch and deployment verification logs were
preserved. The shared Nginx backup and small historical audit records under
`/root/colmeia-*` were retained because they include other applications' settings
or deployment evidence. No logs, databases or container volumes were deleted.

The exact removed paths and disk usage are recorded in
`/var/www/colmeia/cleanup-20261121.json`. Afterwards Nginx validation passed, the
public PWA manifest still identified the active package, and running container IDs
were unchanged. No service restart or Nginx reload was performed.

## Tagged production baseline — 2026-11-21

Version `1.6.15+38`, tag `v1.6.15`, source commit
`24325ae503ec1212b9aff728b780887cf0e8a1e6` was originally published as PWA release
`e6819d3db9646192b45a` (52 static files, 51,011,361 bytes). It includes the
responsive pagination and theme corrections, replacement-cost product filters,
REST materialized-result timeout correction, and localization/browser scheduler
test corrections, plus guarded cleanup of temporary export files. No Plug Server changes were required.

The production build uses the same-origin API and local CanvasKit. Eight PWA
worker/browser tests passed, including offline routes and interrupted updates at
`/` and `/colmeia/`. A fresh Chromium session against production confirmed version
`1.6.15+38`, service-worker cache installation and offline navigation to `/agents`,
with no JavaScript page errors. This smoke test did not authenticate a user or
establish full offline-package or Push-delivery acceptance.

The uploaded archive SHA-256 is
`b2fcb2e50a52040e4a45ac70f9a93f213879209793239718131dbd7435ae2b8d`.
All uploaded file hashes were verified before atomically switching `current`.
Evidence: `/var/www/colmeia/release-1.6.15.sha256` and
`/var/www/colmeia/release-1.6.15-verified.log`. Previous release
`041f33e1fe0ad9c9022d` was retained at deployment time and later removed by the
cleanup below. No Nginx configuration change
or service restart was needed; configuration validation passed, Colmeia and Plug
Server roots returned HTTP 200, and all running container IDs remained unchanged.
Later documentation/appcast commits do not change this application artifact.

## Production deployment — 2026-11-09

The Web application is published at
`https://colmeia.se7esistemassinop.com.br` on `62.72.11.49`.
The initial deployed source was commit `04920d4e`, packaged as
`4ef1f35cb04f16cabb5e` (51 static files). The PWA follow-up below records the
earlier release; the synchronization entry above identifies the current release.
Reproduce the production build configuration with:

```bash
flutter build web --release --no-web-resources-cdn --no-wasm-dry-run \
  --dart-define=API_BASE_URL=https://colmeia.se7esistemassinop.com.br/api/v1 \
  --dart-define=USE_FAKE_BACKEND=false
python tool/package_pwa.py
```

Operational locations on the host:

- Releases: `/var/www/colmeia/releases/<release-id>`; Nginx serves the
  `/var/www/colmeia/current` symlink. Upload and verify a complete release before
  switching this symlink atomically; retain previous releases for rollback.
- Virtual host: `/etc/nginx/sites-available/colmeia.se7esistemassinop.com.br`.
- Pre-deployment Nginx backup: `/root/colmeia-deploy-20261109/nginx`.
- Dedicated logs: `/var/log/nginx/colmeia-access.log` and
  `/var/log/nginx/colmeia-error.log`.
- Certificate: `/etc/letsencrypt/live/colmeia.se7esistemassinop.com.br/`.
  Certbot uses `/var/www/certbot` for webroot renewal and the existing timer;
  `renewal-hooks/deploy/colmeia-nginx-reload` validates and reloads Nginx after
  this certificate renews. Contact: `cesar_carlos@msn.com`.

The dedicated virtual host redirects HTTP to HTTPS, serves static files with
revalidation, returns 404 for missing assets, and falls back to `index.html`
for application routes. `/api/` and `/socket.io` use the existing local
`plug_server_upstream`, with no proxy cache and no-store response headers.
The proxy rejects foreign or opaque Origin values before removing Origin for
the internal request, and forwards the real client IP. Authentication remains
the backend's responsibility. The initial deployment did not change backend
environments, containers or other sites; the subsequent shared Nginx changes
are recorded below. Browser requests use the Colmeia origin;
direct cross-origin calls to the hub are not enabled by this deployment.

Deployment validation: static analysis passed; 45 tooling tests and eight
worker/browser tests passed. Chrome rendered the live login at desktop/mobile
widths without JavaScript exceptions, installed the release cache and reopened
the login offline. The protected agent and Push-key routes returned 401 without
credentials; the live WebSocket handshake succeeded. Existing sites retained
their baseline HTTP statuses, and existing containers retained their IDs.
Authenticated dashboards, complete offline packages and Push delivery still
require acceptance with an authorized account. These checks do not establish
full PWA business-flow acceptance.

### Authenticated production acceptance — 2026-11-09

Validation used the configured E2E account in an isolated Chrome profile and
the deployed Colmeia origin. Login succeeded, the authenticated agent catalog
loaded, and the overview and sales pages opened. The strict
`offline package overview returns complete bounded live data` E2E case passed
against the production proxy for the configured agent and the last 30 days.
This checks complete query results, not correctness of business totals against
an independent ledger or every report/filter combination.
The daily-sales UI was exercised through its branch selector and Apply actions;
the configured branch and November 2026 filter completed and displayed the
explicit no-sales-data state with an update timestamp. This validates the empty
result path, not charts populated with production sales.

Two acceptance blockers were reproduced:

- Offline authorization returned HTTP 200 with the correct user/agent scope
  and a 24-hour duration, but `issuedAt` was approximately 400 ms ahead of the
  client clock at receipt. `OfflineAuthorization.permits` rejects future-issued
  grants immediately. The real download button displayed the online-validation
  message, and the strict complete-package E2E failed before downloading data.
  Package publication, offline data export and full offline session restoration
  therefore remain unproven. Do not extend the absolute expiry to work around
  clock skew.
- The authenticated Push-key endpoint returned `enabled: false` with no public
  key. The real activation button displayed a generic connection error even
  though the request succeeded; this message should distinguish disabled server
  configuration. No browser subscription was created and no delivery was tested.
  Enabling server VAPID configuration is a separate operational change; no
  production access approval/revocation was performed to manufacture an event.

The complete-package test froze its clock before subsequent live authorization
requests. The corrected test uses the live clock until the
explicit expiration assertion, avoiding that artificial source of future-issued
grants; the real clock-skew failure above remained. Scoped static analysis passed.

Overview chart navigation labels saying “carregando” also describe lazy sections
that have not been opened. Those labels alone do not prove an active or stuck
request. Existing containers and the seven other sites retained their baseline
identities/statuses during these checks; no service was restarted or reconfigured.

### PWA client follow-up — 2026-11-09

The authorization gateway now waits for a future issuance timestamp only when
the difference is at most five seconds. It does not modify the grant, relax
`permits`, or extend expiration; larger differences remain invalid. This addresses
the small clock skew reproduced above without granting an extra offline window.
Push activation now distinguishes disabled server configuration, malformed key
responses and denied browser permission. Invalid/disabled configuration does not
request browser permission. These corrections do not enable VAPID or establish
live package/Push acceptance. Deployment evidence is recorded below.

The corrections were published from commit `4eddd745` as release
`c3241ce5fdc51a131aab` (51 files, 50,106,008 bytes). The archive SHA-256 is
`8c15004bb60802ba87299b2192b2c4fb382d8103f757cbdf3f48d9723151fc6b`.
All packaged file hashes were verified before atomically switching
`/var/www/colmeia/current`. The previous release remains available at
`/var/www/colmeia/releases/4ef1f35cb04f16cabb5e`; rollback is an atomic symlink
switch to that directory, not an overwrite of live files. Deployment evidence,
the previous target and container identities are stored under
`/root/colmeia-pwa-deploy-20261109-130223/`.

The 32 PWA tests passed again before publication. Earlier review validation
passed 45 tooling tests, six worker tests and both production-build browser
scenarios (root/subdirectory); focused analysis was clean. On the published
release, isolated Chrome login succeeded and Push activation displayed the
specific server-not-configured message. The nine domains retained their HTTP
baselines, TLS and both WebSocket handshakes passed, and container IDs were
unchanged. No application or Nginx restart was needed for the static release.
Full live package preparation and actual Push delivery remain acceptance gaps.
Existing PWA tabs should accept the application's update prompt to activate the
new worker when tracked work is idle.

### Avatar CORS correction — 2026-11-09

The profile returned a valid thumbnail URL on the Plug Server origin, but that
image response lacked CORS headers. Flutter Web could therefore fall back to
initials despite the image returning HTTP 200. The Plug Server Nginx virtual host
now has a dedicated `/uploads/client-thumbnails/` location, aliased to
`/var/lib/plug_server/uploads/client-thumbnails/`, with
`Access-Control-Allow-Origin: https://colmeia.se7esistemassinop.com.br`.
This applies only to already-public avatars; API authentication and other upload
routes are unchanged. The location preserves seven-day expiration and adds HSTS
and nosniff. No credentials or wildcard origin allowance was introduced.

After `nginx -t` and a graceful reload, Chrome on the Colmeia origin successfully
fetched and decoded the configured account's 256-by-256 WebP avatar. Existing
cached responses may require a hard reload. The original virtual host is backed
up under `/root/avatar-cors-20261109-125906/`.

### Shared Nginx and firewall review — 2026-11-09

These changes apply to the shared production host, not to the Flutter artifact.
Nginx configuration was backed up, checked with `nginx -t`, and gracefully
reloaded. Applications, Docker containers and the Plug Server environment were
not restarted or changed.

**Nginx corrections**

- Aligned TLS listeners on HTTP/2 and removed redundant `text/html` from
  `gzip_types`; configuration validation now completes without the prior warnings.
- Added `$upstream_connection`: ordinary HTTP requests omit the Connection header
  so the existing Plug Server and Evolution upstream keepalive pools can be used;
  WebSocket requests retain `Connection: upgrade`.
- Reduced Evolution's connection-establishment timeout from 86,400 to 15 seconds.
  Its long-running read/send timeouts remain unchanged.
- Restored security headers lost through location-level `add_header` inheritance
  in Colmeia, MCP and Plug Server static locations. Colmeia API responses avoid
  duplicate security headers and retain `Referrer-Policy: no-referrer`.
- Swagger CSS/JS filenames are not versioned: they now require revalidation
  instead of 30-day immutable caching. Uploads retain their seven-day expiration
  without a duplicate Cache-Control header.
- Active access logs use the JSON `safe_main` format, defined before its first
  use in `nginx.conf`. Fields include host, source IP, method, path, status,
  response size, request/upstream duration, upstream status, request ID and
  rate-limit outcome. Query strings, Referer, cookies and authorization headers
  are omitted. Paths and IP addresses remain operational data; this is not
  full anonymization or client-side error collection. Existing error logs and
  historical access entries were not rewritten or sanitized.

**Request limits**

`/etc/nginx/conf.d/01-plug-rate-limit.conf` defines shared per-source-IP zones.
`/etc/nginx/snippets/plug_edge_limits.conf` applies them to the HTTPS servers for
both `plug-server.se7esistemassinop.com.br` and
`colmeia.se7esistemassinop.com.br`. Switching between those origins does not
create a fresh bucket.

| Zone | Matched URI paths | Sustained rate | Excess burst |
| --- | --- | --- | --- |
| `plug_api` | Paths beginning `/api/` or `/auth/` | 150 requests/second | 300 |
| `plug_login` | `/auth/login` or `/client-auth/login`, optionally prefixed by `/api/v1` | 60 requests/minute | 60 |
| `plug_sensitive` | Same auth prefixes, ending in `/register` or `/password-recovery/request` | 90 requests/minute | 30 |

Auth patterns also accept a trailing slash. Matching is path-based, regardless
of HTTP method. Applicable limits accumulate; the general API limit also covers
the normal versioned login and registration routes. Bursts use `nodelay`: requests
within burst capacity are served immediately and excess requests return HTTP 429.
No edge Retry-After header was added. Rejections use notice-level error logging;
access logs expose `$limit_req_status`.

Socket.IO handshakes and established WebSockets are excluded from these URI
limits. Token refresh is subject to the general API limit, not the narrower login
limit. This is edge protection, not per-account brute-force protection or a
replacement for backend business-operation limits. Several backend limits remain
disabled in the existing environment. The observed recent peak was 54 API
requests/IP/second; this short sample does not establish all NAT/reconnection
peaks. Monitor 429 outcomes before tightening thresholds.

**Network exposure**

| TCP port | Service | External IPv4 check before → after | Local access |
| --- | --- | --- | --- |
| 3000 | Chatwoot | Reachable → blocked | Preserved for Nginx |
| 5433 | Docker-published Plug MCP PostgreSQL | Reachable → blocked | Preserved |
| 8081 | Docker-published Evolution | Reachable → blocked | Preserved for Nginx |

UFW's first rule denies incoming TCP traffic on `eth0` to these three ports for
IPv4 and IPv6. Existing broader allow rules remain below it. Docker forwarding
can bypass UFW INPUT rules, so IPv4/IPv6 `DOCKER-USER` also drops new incoming
connections on `eth0` whose original destination port is 5433 or 8081. Matching
uses conntrack's original destination port, before Docker port translation.
Established connections, loopback and traffic originating on container bridges
are not targeted. No containers were recreated or port bindings changed.

Persistence is provided by:

- `/usr/local/sbin/se7e-edge-firewall` (idempotent Docker rules).
- `/etc/systemd/system/se7e-edge-firewall.service` (enabled, after Docker/UFW).
- `/etc/systemd/system/docker.service.d/50-se7e-edge-firewall.conf`
  (`ExecStartPost` reapplies the rules on Docker startup).

SSH 22, HTTP 80, HTTPS 443 and existing RustDesk rules were preserved. External
TCP probes succeeded for 22/80/443 and RustDesk 21116/21117. Ports
3010/4000/5432/6379/7433 were already unreachable from the test client and remained
so. Old UFW allowances for 3036/5432/6379 were not removed; services must not be
rebound publicly without another exposure review. IPv6 rules were inspected,
but external IPv6 reachability and reboot persistence were not exercised.

**Evidence and recovery**

All nine configured domains retained their previous root status: Chatwoot,
dev-chat, Colmeia, Evolution QR, n8n, Plug Server and support returned 200;
Evolution and MCP retained their existing root 404 responses. TLS validation
passed. Plug Server and Colmeia WebSocket handshakes returned 101, the protected
Colmeia agent route returned 401 without credentials, and a missing asset returned
404. Container IDs were unchanged. These checks do not establish every service's
authenticated workflow or continuous zero downtime.

An isolated Nginx process using the deployed rate-limit definitions handled 85
test requests: 61 returned 200 and 24 returned 429. No burst was sent to a business
backend. A synthetic query/Referer marker was absent from the new access-log
entries. Firewall rollback was armed during the change and cancelled after
external and application checks succeeded.

- Pre-Nginx-review backup: `/root/nginx-audit-20261109-123926/` contains the
  previous `nginx/` tree and before/after HTTP evidence.
- Pre-rate-limit/firewall backup: `/root/edge-hardening-20261109-124402/` contains
  `nginx/`, `ufw/`, IPv4/IPv6 rule snapshots and container identities.
- The latter directory's `rollback.sh` reverses only this firewall change and
  removes its persistence files; it does not restore Nginx. Running it reopens
  the previously exposed ports. Use it only for a confirmed connectivity regression.
- To revert the rate limits, restore the backed-up `nginx.conf`,
  `conf.d/01-plug-rate-limit.conf` and the Colmeia/Plug Server site files, then
  remove the newly added `snippets/plug_edge_limits.conf`. Review differences
  first so newer changes are not overwritten. Run `nginx -t` before
  `systemctl reload nginx`, then repeat domain, API and WebSocket checks.

The backups and active configuration live on the server; this repository records
the operational state, not an automated provisioning or restore system.
Reference behavior: [Nginx rate limiting](https://nginx.org/en/docs/http/ngx_http_limit_req_module.html),
[header inheritance](https://nginx.org/en/docs/http/ngx_http_headers_module.html),
and [Docker firewall rules](https://docs.docker.com/engine/network/firewall-iptables/).

## Browser behavior

- Browser data can be evicted or cleared by the user. HTTPS is required for
  secure storage. PWA logout is broadcast to other tabs and package downloads use browser Web Locks. See [storage architecture](../cache_repo/architecture.md#platform-storage)
  for persistence, session errors, and legacy-data migration.
- Socket payloads retain gzip and signature validation compatibility. Browser
  gzip/JSON processing runs on the main thread; persistent Dart isolates are
  enabled only in native builds.
- Report/chart exports use in-memory files and the browser share/download flow.
  Browser support and user-gesture requirements can affect sharing. Local file
  opening and Windows automatic updates are native-only features.
- Native address geocoding and the optional HERE provider remain disabled on Web.
  Map resolution can use coordinates and the existing local geographic data.
- Touch, keyboard, mouse, and portrait/landscape browser layouts are supported.
  Browser platform detection may still identify the host operating system; those
  Flutter enum values do not imply a maintained native iOS/macOS/Linux runner.

## Validation before publishing

Run `flutter analyze`, relevant unit tests, and the release build plus
`tool/package_pwa.py` from [Run and build](#run-and-build).
Serve the production output with the route fallback and verify login, session
restoration, API and Socket requests, dashboards, map data, exports, and a direct
route reload against the intended backend and origin.

Storage-specific checks and the test-only browser entry point are documented in
[cache testing](../cache_repo/testing.md#platform-storage-regressions).

## PWA lifecycle

`web/pwa-worker.js` is the shared static-cache and Push worker. The Flutter-generated worker is not registered. `tool/package_pwa.py` must run after every release build; it injects the release identity and hashes every precached file. Do not edit the output after packaging. CanvasKit and fonts are bundled locally. Only static files are cached; API, Socket, credentials and authenticated responses never enter the shell cache.

The initial installation verifies all file hashes before becoming usable offline. A failed update leaves the previous generation intact. The UI offers an explicit update action; all open application tabs must acknowledge that their tracked work is idle. Existing documents keep their release's assets until they reload. SPA fallback applies only to navigation inside the application's scope, not missing assets or API routes.

Serve `pwa-worker.js`, `index.html`, `flutter_bootstrap.js`, `pwa-client.js`, and `manifest.json` with `Cache-Control: no-cache` (or `no-store`). File URLs are not content-addressed, so do not mark them immutable. Publish the complete directory atomically. The worker verifies release hashes even when an intermediary serves stale files. Set JavaScript and WASM MIME types correctly. Never rewrite a missing `.js`, `.wasm`, font or image to `index.html`. Use `Service-Worker-Allowed` only if hosting the worker outside its intended scope; the normal build requires no wider scope.

## Offline packages

Open **Perfil → Disponível offline**, select an approved store/agent, and download its package. The page reports authorization, download, revalidation and saving stages, serialized package size, and browser storage estimates when available. Cancellation, unavailable storage and incomplete agent data have distinct messages. Preparation uses existing overview and branch-sales queries for a bounded 30-day period. It includes the current day as partial, context, summary/payment/user/day/month/profitability snapshots and branch totals. Derived weekday-user values are included only in this explicit snapshot, not in normal historical fact consolidation.

The local report selector supports search, ordering, pagination and CSV export over downloaded rows. Other query combinations must show “Requer conexão”; absence of a dataset is not an empty business result. The overview adapter requires the exact prepared period and agent. The package does not make every arbitrary report parameter or report drilldown available offline.

Packages are isolated by user and agent in IndexedDB through `AppCacheStore`. A complete payload is published with one transactional key write and read back to confirm persistence, including when the generic cache adapter treats write errors as misses. Interrupted downloads retain the previously published payload. A server permission grant is checked before loading and again before publication, and limits local access to 24 hours. Expired grants block reads; expired access tokens do not authenticate remote requests. Network failure during session refresh retains persisted credentials. Confirmed authorization rejection and logout remove private data and cancel pending package work.

Synchronization runs only while the application is open. New selected-package schedules default to two hours; reconnect/focus resumes overdue work. Existing configured intervals are preserved and can be edited under **Atualização de dados**. Agent unavailability is reported as a failed download, not as absence of internet. An explicit storage-persistence request is optional; denial, quota exhaustion and browser eviction are surfaced without silently pruning user-selected packages. Revalidate online to recover expired access or rebuild evicted data. No new queue of remote business mutations is introduced.

## Web Push

### Production activation — 2026-11-09

The existing Plug Server image now uses `PWA_PUSH_ENABLED=true` and a stable
VAPID pair generated exclusively on the server. Contact:
`mailto:cesar_carlos@msn.com`. Private material is stored in
`/root/plug_server/.env` with mode 0600, never in client assets or this repository.
Preserve the pair across deployments; rotation requires browser re-subscription.

Migration `20261026130000_pwa_push` was already applied. Only the hub was
recreated, using its existing image with `--no-deps --no-build --pull never`.
Hub clients reconnect during this operation. The hub returned healthy, other
container IDs were unchanged, and Nginx was not reloaded. Colmeia, Plug Server
and n8n HTTPS roots returned 200. Backup and evidence are restricted to root at
`/root/pwa-vapid-20261109-134628/`.

Authenticated login and Push-key retrieval succeeded; the latter reports
enabled. Real delivery remains unproven: isolated automated Chrome rejected
provider registration with `Registration failed - permission denied`, despite
the test context granting notification permission. Earlier UI attempts did not
complete server subscription registration. Test sessions were logged out and
no agent approval or revocation was changed. Validate subscription, delivery
with the application tab closed, notification click and logout cleanup on a
supported interactive browser before declaring full Push acceptance.

The server implementation and VAPID configuration are documented in `plug_server/docs/pwa.md`. The client uses the following additive authenticated routes (including the
`/api/v1` prefix):

| Method | Route | Purpose |
| --- | --- | --- |
| POST | `/api/v1/client/me/pwa/offline-authorization` | Issue a scoped offline grant |
| GET | `/api/v1/client/me/pwa/push-key` | Read enabled state and public VAPID key |
| PUT | `/api/v1/client/me/pwa/subscriptions/:installationId` | Register/update this installation |
| DELETE | `/api/v1/client/me/pwa/subscriptions/:installationId` | Remove this installation |

Apply the server migration and configure VAPID before enabling notifications. Only the public key reaches the browser. Access decisions and delivery records commit in one server transaction; a queue-write failure rolls back the decision, and committed deliveries are recovered after restart.

Notification permission is requested by the explicit **Ativar notificações** action. Refusal or unsupported browser behavior does not block the app. Notifications contain generic access-change text and open `/agents` through the normal auth guards. Disabling notifications or logout revokes local consent, unsubscribes the browser, and retains a user-scoped pending server-removal marker when the network is unavailable. Reconciliation uses the authenticated identity on the next online access.

## Automated validation and remaining acceptance

```bash
python -m unittest discover -s tool/tests -p '*_test.py'
flutter test test/features/pwa test/core/network/auth_interceptor_test.dart
cd tool/pwa-tests
npm ci
npx playwright install chromium
npm test
```

The browser suite uses the production output, verifies offline reloads at root/subpath, missing-file errors, multi-tab update coordination and preservation after failed installation. Set `PWA_CHROME_PATH` to an installed Chrome executable to avoid a browser download. CI runs these checks before uploading the publishable Web artifact.

Optional real-provider smoke: set `PWA_SERVER_ROOT` to the server checkout (with dependencies installed), then run `node tool/pwa-tests/push-smoke.mjs`. The script uses temporary keys and a temporary browser profile and never writes subscription secrets. A sender mock or a successful queue test does not establish real Push delivery.

### Recorded validation and acceptance gaps

The results below were recorded on **2026-10-28**. They were not rerun during
the documentation review on **2026-11-08** and do not establish current production
availability.

| Check | Recorded result |
| --- | --- |
| Static analysis | Clean |
| Focused PWA/auth tests | 33 passed |
| Tooling tests | 45 passed |
| Production-browser scenarios | Both passed |
| Builds | Web release, Android debug and Windows debug succeeded |
| Server tests | 2,306 passed, 25 skipped; lint and type checking passed |
| Isolated PostgreSQL integration | Five tests passed, covering queue rollback, ownership, deduplication and access transactions |
| Strict 30-day overview query | Passed against the configured live hub/agent |
| Full package via live authorization | Hub returned `Route not found` |
| Real-provider Push subscription | Automated Chrome returned `permission denied`; delivery unproven |

Complete package preparation through deployed server routes, installed-browser
reopening, Android device installation and closed-app notification delivery remain
acceptance work. No production domain was published and no shared database
migration was applied by that validation. Android toolchain details belong in the
[Android guide](../android_guide.md#sdk-37-build-compatibility).

### Connectivity limitation

The Web platform currently derives connectivity from `navigator.onLine`.
`canRestoreOffline` and the overview adapter select their offline path when that
flag is false. An unreachable hub while the browser still reports online is not
an automatic offline fallback. Include that case in acceptance checks; retaining
credentials after transient failures alone does not prove successful offline
session restoration.

### Operational signals

Local scheduled report refresh is available under **Configurações > Atualização de
dados**, also on Android and Windows. See the [cache architecture](../cache_repo/architecture.md#local-scheduled-refresh)
for scheduling, agent isolation, snapshot publication and authorization boundaries.
It requires the application to be executing; installing a PWA does not enable an
always-running background scheduler. No change to `plug_server` is required.

The browser integration harness exercises the real coordinator, IndexedDB, Web
Locks and settings page with deterministic query responses:

```bash
flutter build web --release --no-web-resources-cdn --no-wasm-dry-run --target test/integration/cache_refresh_browser.dart --output build/cache_refresh_browser
node --test tool/pwa-tests/cache-refresh.test.mjs
```

Use `PWA_CHROME_PATH` when running an installed Chrome instead of Playwright's
bundled Chromium. The harness tests two-tab deduplication, an offline agent alongside
an online agent, recovery, persisted restart and overdue foreground refresh. It
captures 390 px and 1440 px layouts under `build/cache_refresh_browser/evidence`.
It also holds both global capacity slots from separate tabs and verifies that jobs
remain deferred until a slot is released. Schedule metadata is stored separately
from result generations, with automatic migration of supported older records and
individual quarantine of incompatible entries.
These deterministic browser checks complement, rather than replace, live SQL E2E
tests and the deployed offline-authorization acceptance described below.

Strict live scheduler acceptance uses the existing authenticated hub catalog and
product-sales repository, publishes a snapshot and checks recovery after an injected
client-side presence loss:

```bash
flutter test test/integration/e2e/cache_refresh_scheduler_e2e_test.dart
```

The configured agent is never stopped. Missing E2E credentials are reported as a
skip; runtime permission, query or publication failures fail this test rather than
being counted as successful refreshes. This proves the flow for the configured live
agent, not a production outage across multiple independent servers.

The worker emits `pwa.cache.installed` with release, static-file count and duration,
and `pwa.cache.install_failed` on incomplete releases. Package work records
`pwa.package.synchronization` through `AppLogger` with publication outcome and duration.
The server records `pwa_push_delivery`, access-transaction failures and worker failures.
These signals exclude tokens, subscription endpoints, user identity and financial rows.
Route them through the existing observability integration; browser console events are
local diagnostics unless the deployment explicitly collects them.

For strict live query acceptance, configure the existing E2E credentials and run:

```bash
flutter test test/integration/e2e/overview_repository_e2e_test.dart --plain-name "offline package overview returns complete bounded live data"
```

This test fails on missing credentials or incomplete datasets. Unlike the broader
transport-resilience tests, it does not accept expected RPC/network failures as
proof of usable offline data. It still does not exercise publication through the
new permission endpoint or browser Push delivery.

Full live package acceptance (requires the new server routes to be deployed):

```bash
flutter test test/integration/e2e/overview_repository_e2e_test.dart --plain-name "complete package uses live authorization" --dart-define=PWA_LIVE_ACCEPTANCE=true
```

This opt-in test uses real HTTP authorization and SQL queries, publishes the package,
blocks subsequent HTTP calls, checks every local projection, user isolation and
absolute expiration. Its local cache and browser platform are test adapters; it
complements rather than replaces installed-browser acceptance. On 2026-10-28 the
configured live hub returned `Route not found` for the authorization endpoint.
Deploying the server or hosting the application is a separate operational step.
