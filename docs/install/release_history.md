# Native release records

Use the [release guide](release_guide.md) for the build and publication process.
The [Web deployment records](web_history.md) track hosting separately.

## Version 1.8.0+43 — 2026-12-08

Adds Purchases with cashback: revenue, average ticket, monthly charts and a
server-paginated sales list, using the existing authorized branch selector.
Customer expiry queries now inspect Cliente.Telefone and display Phone filled in.
Cashback pagination preserves scroll position, metric icons are differentiated,
and missing optional schemas receive actionable messages. Gross redemption and
customer item-count displays were removed; net redemption is labelled Resgate.
The overview summary now distributes its three remaining metrics evenly.

Real repository tests verified purchases and customer pagination. Visual checks
covered light/dark desktop/mobile using fixtures; these are separate from live SQL
evidence. ERP expiration estimates remain excluded from the UI. See the
[Agent SQL contracts](../Features/cashback_contracts.md)
and [Web deployment history](web_history.md) for validation details and deployment evidence.

Release preparation passed static analysis, 4,148 non-E2E tests (one pre-existing
skip), formatting (2,478 files), 60 tooling tests, 31
installer tests, the production Web build and all eight PWA browser/worker tests.
The build uses local Flutter 3.50.2; tagged CI uses the repository-pinned SDK.

## Version 1.7.0+42 — 2026-12-08

Adds Cashback reports with authorized branch selection, summary indicators,
monthly charts, cohort utilization percentage and server-paginated customer and
review grids. Filters use the existing report sheet and preserve the visual
identity in light/dark themes and mobile/desktop layouts. Missing optional tables
are distinguished from incompatible schemas and temporary query failures.

The expiry-balance estimate remains excluded from the UI pending validation of
ERP expiration-writeoff semantics. Cashback does not extend offline packages or
the automatic refresh scheduler in this release.

Validation before release: 55 Cashback unit tests, 10 existing grid/pagination
tests, live summary and detail SQL tests, and four visual theme/size combinations.
Release validation additionally passed the complete local non-E2E suite: 4,133
tests passed and one skipped; static analysis had no issues. The 60 tooling tests,
31 installer tests and eight production-build PWA tests also passed.

Live customer pagination returned 20 + 17 records (37 total), an empty third page,
and stable results on return; review pagination returned one record and an empty
second page. Visual checks used fixtures; database checks used the real repository
and authorized agent. See the Cashback section of
`../bridge_agent_sql_api_options.md` for scope and limitations.

## Version 1.6.18+41 — 2026-11-28

Corrects false offline indicators by publishing the resolved catalog presence
to dashboard filters and treating stale, malformed or incomplete cached presence
as unknown. Persisted and in-memory presence expire conservatively, including
invalid timestamps and clock rollback. Invalidation fences pending resolutions.

Protocol readiness and open circuit breakers are transient failures, not evidence
of disconnection. Presence listeners reject obsolete attachments and revisions;
controllers reject late results after newer events or logout. Polling backoff is
cancelled on session restart. Scheduler dispatch reloads work after session changes.

Regression tests cover ordering, cache integrity, session isolation and restart.
Local validation passed 807 focused regression tests, 60 release-tool tests,
the production Web build, all eight PWA worker/browser scenarios and static
analysis. These suites overlap prior focused checks and are not live SQL E2E.
Interactive authenticated production presence has not been independently verified;
no debug app was available. Publication does not change the hub or its databases.
Release validation and deployment evidence are recorded in the Web guide.

## Version 1.6.17+40 — 2026-11-23

Corrects duplicated scrollbars in the product-margin report: embedded reports
use a Column instead of a disabled ListView; the page suppresses automatic
desktop scrollbars while preserving its explicit scrollbar and the grid's own
scrolling. Other standalone report layouts retain their ListView.

Payment-method summaries now allocate change once for mixed payments, validate
calendar-date ranges consistently, and reject potentially incomplete aggregates.
SQL caps match the existing transport limits (5,000 summary groups; 10,000 daily
rows). Monthly/weekday parcel facts use schema 2 to invalidate old allocations.
Details and caveats are in [Agent SQL options](../Features/payment_methods.md).

Local evidence: 189 query/repository/cache tests, 66 overview data tests, 69
report/product-margin tests and five SQL arithmetic tests passed (some suites
overlap). Static analysis passed. Live E2E remains unproven: the daily query
returned HTTP 503 after 120 seconds; the numeric fixture returned `Not authorized`,
including via relay. No interactive debug app was available for visual validation.
These limitations are retained in the release; they are not counted as successful
live-data acceptance. Native artifacts remain gated by exact-commit CI.

## Version 1.6.16+39 — 2026-11-21

Product margin now scrolls as a page with a taller table instead of compressing
rows below the header. The replacement-cost selector is directly visible, with
All, With cost (default) and Without cost options. Existing query filtering,
pagination reset and theme components are preserved. The report viewer's embedded
layout is opt-in; other reports retain their existing scroll behavior.

Local validation: 25 existing controller, grid sizing and dropdown tests passed;
Flutter analysis reported no issues. Interactive visual validation was not performed
because no debug app was available. Release CI validates the tagged commit before
publishing native installers.

## Release validation — 2026-11-21

The intermediate tags `v1.6.12`, `v1.6.13` and `v1.6.14` did not publish native installers.
Linux CI caught export tests treating an in-memory XFile as a path-backed file,
then expecting a name that the native implementation explicitly ignores. Empty
cleanup paths could resolve to the checkout directory. The code now restricts
cleanup to UUID directories under the application's temporary export root;
regressions cover empty/relative paths and preservation of unrelated files.
The Web deployment is recorded in the [Web deployment history](web_history.md).

## CI baseline for v1.6.15

The previous single Linux test job took about ten minutes on completed runs;
Android debug took roughly six minutes and Web about five. Flutter SDK and pub
caches already existed, but Gradle, npm and Playwright browser caches did not.

Measured on the successful [v1.6.15 CI run](https://github.com/cesar-carlos/colmeia/actions/runs/44931350895): all four shards passed, with 4,030 tests passing and one skipped. Including runner setup, shard durations were 2m40s, 4m07s, 4m24s and 4m38s. The previous single-job runs took approximately 10–12 minutes. Android debug completed in 4m14s (previous run: 6m44s), Web in 4m10s and Android release smoke in 6m24s. Analyze plus all dependent jobs completed in 7m53s. These are observed runs, not a controlled benchmark; runner load and cache warmth vary.

The local workflow tooling has 86 passing Python tests. Actionlint 1.7.12 accepts the changed workflows after excluding its outdated diagnostic for the existing `concurrency.queue: max` key, which is supported by GitHub. Documentation UTF-8 is validated in preflight and before CI builds. No lint warning for changed workflow logic was suppressed.
