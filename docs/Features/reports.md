# Overview and sales reports

## Find the screen

| User action | Implementation | Focused checks |
| --- | --- | --- |
| Open Visão geral (`/dashboard`) | [Home](../../lib/features/overview/presentation/pages/overview_home_page.dart) → [controller](../../lib/features/overview/presentation/controllers/overview_controller.dart) → [repository](../../lib/features/overview/data/repositories/overview_repository_impl.dart) | [Controller](../../test/features/overview/presentation/controllers/overview_controller_test.dart), [repository](../../test/features/overview/data/repositories/overview_repository_impl_test.dart) |
| Open Relatórios (`/sales`) | [Menu](../../lib/features/sales/presentation/pages/sales_hub_page.dart) → [card IDs](../../lib/features/sales/domain/sales_card_descriptor.dart) → [route builders](../../lib/features/sales/presentation/routes/sales_routes.dart) | [IDs](../../test/features/sales/domain/sales_card_descriptor_test.dart), [localized labels](../../test/features/sales/presentation/localization/sales_card_descriptor_l10n_test.dart) |

Search the selected `cardId` in `sales_routes.dart` to find its page and injected
dependencies. Rankings, margins, daily totals, monthly P&L, trends and incoming
invoices share this route family. Invoice item details use `/sales/notas-entrada/:compraId`.
[Cashback](cashback.md) has its own controller and contract.

## Filters, grids and export

- Start with the [filter trigger](../../lib/features/sales/presentation/widgets/sales_card_filter_trigger.dart)
  and [its tests](../../test/features/sales/presentation/widgets/sales_card_filter_trigger_test.dart).
  Trace applied values in the matching [controller](../../lib/features/sales/presentation/controllers/).
- Inspect [grid](../../lib/shared/widgets/reports/app_report_grid.dart),
  [row source](../../lib/shared/widgets/reports/app_report_grid_source.dart) or
  [footer](../../lib/shared/widgets/pagination/app_table_pagination_footer.dart) as appropriate.
  Check [report tests](../../test/shared/widgets/reports/) and [pagination](../../test/shared/widgets/pagination/app_table_pagination_footer_test.dart).
  Determine whether the caller supplies a single server page before changing sorting or totals.
- Export starts in the [handler](../../lib/shared/widgets/reports/app_report_export_handler.dart).
  Verify the selected filters and sharing path in [export tests](../../test/shared/widgets/reports/export/).
- For incorrect values follow [payment allocation](payment_methods.md), [SQL](socket/README.md#query-path)
  or [cached facts](../cache_repo/README.md#change-map) only after identifying the source.

## Map and charts

**Acompanhar vendas** (`/sales-monitoring`) uses the [live map controller](../../lib/features/sales/presentation/controllers/sales_live_map_controller.dart)
and [shared map](../../lib/shared/widgets/charts/app_brazil_store_sales_map_chart.dart).
Check [reload behavior](../../test/features/sales/presentation/controllers/sales_live_map_controller_test.dart)
and [map data](../../test/shared/widgets/charts/app_brazil_store_sales_map_chart_data_test.dart).
For visual or performance changes use the [map checklist](../sales_live_map_validation_checklist.md).
For other engines use the [chart inventory](charts_design_system.md#inventory).
