# Cashback implementation

**Relatórios → Cashback** opens `/sales/cashback` through [sales routes](../../lib/features/sales/presentation/routes/sales_routes.dart).
The [page](../../lib/features/sales/presentation/pages/sales_cashback_hub_page.dart)
uses [SalesCashbackController](../../lib/features/sales/presentation/controllers/sales_cashback_controller.dart).
The branch picker selects one authorized agent. The controller checks company 1
and branch 1 in that agent's catalog before querying. Multi-agent consolidation
is a separate [application operation](../../lib/features/agent_queries/application/cashback/load_cashback_across_agents.dart).

| Change | Start here | Check |
| --- | --- | --- |
| Selection, filters, session changes | [Filter panel](../../lib/features/sales/presentation/widgets/sales_cashback_filters.dart), `applyFilterDraft` and `bindUser` | [Controller tests](../../test/features/sales/presentation/controllers/sales_cashback_controller_test.dart) cover draft isolation and scope changes |
| Charts, totals, unavailable metrics | [Results](../../lib/features/sales/presentation/widgets/sales_cashback_results.dart) and [chart conventions](charts_design_system.md#cashback-reports) | Check null ratios, one-month markers and narrow layouts |
| Customers and review items | [Details grid](../../lib/features/sales/presentation/widgets/sales_cashback_details_grid.dart) and [phone semantics](cashback_contracts.md#expiring-customers) | Page changes preserve grid space. Check empty pages and reduced totals |
| Purchases | [Purchases grid](../../lib/features/sales/presentation/widgets/sales_cashback_purchases_grid.dart) and [SQL semantics](cashback_contracts.md#purchases) | [Purchase tests](../../test/features/agent_queries/data/cashback/cashback_purchases_repository_test.dart). Search and sort apply to the list only |
| Missing table, incompatible column | [Mapper](../../lib/features/agent_queries/data/cashback/cashback_failure_mapper.dart) | [Failure tests](../../test/features/agent_queries/data/cashback/cashback_failure_mapper_test.dart) separate schema, policy and network errors |
| Indicator, query, paging or DI | [Contracts](cashback_contracts.md), [data](../../lib/features/agent_queries/data/cashback/) and [wiring](../../lib/core/di/injector_cashback.dart) | [Domain](../../test/features/agent_queries/domain/cashback/) and [repository tests](../../test/features/agent_queries/data/cashback/) |

## Remaining ERP check

Expiry estimate (query 06) stays outside the selector. The [recorded sample](cashback_history.md#evidências-de-validação)
lacked a real expiry write-off. Confirm how the ERP records that movement,
including same-day debits and reversals, before treating it as a final KPI.

For authorized database validation, select the corresponding `cashback_*_repository_e2e_test.dart`
in [E2E](../../test/integration/e2e/) and use `--dart-define=E2E_CASHBACK_REQUIRE_SUCCESS=true`.
Summary, details, purchases and expiry reconciliation have separate files. Keep
live results distinct from [visual checks with fixtures](cashback_history.md#revisão-visual-da-interface-cashback-08122026).
