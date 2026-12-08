import 'dart:async';

import 'package:colmeia/core/formatters/app_br_formatters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:colmeia/features/sales/presentation/localization/sales_cashback_l10n.dart';
import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/design_system/app_theme_tokens.dart';
import 'package:colmeia/shared/widgets/app_section_card.dart';
import 'package:colmeia/shared/widgets/pagination/app_table_pagination_footer.dart';
import 'package:colmeia/shared/widgets/reports/app_report_column.dart';
import 'package:colmeia/shared/widgets/reports/app_report_grid.dart';
import 'package:colmeia/shared/widgets/reports/app_report_style.dart';
import 'package:material_ui/material_ui.dart';

/// Displays only the current server page; never sorts or paginates it locally.
class SalesCashbackDetailsGrid extends StatelessWidget {
  const SalesCashbackDetailsGrid({required this.controller, super.key});
  final SalesCashbackController controller;

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final l = AppLocalizations.of(context);
    String date(Object? value) => value == null
        ? '—'
        : AppBrFormatters.shortDateFormat.format(value as DateTime);
    String money(Object? value) =>
        value == null ? '—' : AppBrFormatters.currency(value as num);
    final customers = c.customers;
    final review = c.review;
    final count = customers?.items.length ?? review?.items.length ?? 0;
    return AppSectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final style = AppReportViewerStyle(
                gridHeight: count == 0
                    ? 200
                    : (64 + count * 56 + 20).toDouble().clamp(
                        0,
                        (MediaQuery.sizeOf(context).height * .6).clamp(
                          300.0,
                          600.0,
                        ),
                      ),
                allowSorting: false,
                trustServerRowOrder: true,
                zebraRows: true,
                headerRowHeight: 64,
                dataRowHeight: 56,
              );
              if (customers != null) {
                return AppReportGrid<CashbackCustomer>(
                  key: ValueKey('customers/${c.agentId}/${c.page}'),
                  rows: customers.items,
                  style: style,
                  availableWidth: constraints.maxWidth,
                  emptyMessage: l.cashbackUiEmpty,
                  columns: [
                    AppReportColumn(
                      key: 'id',
                      label: l.cashbackGridCode,
                      valueGetter: (r) => r.customerId,
                      width: 90,
                      sortable: false,
                    ),
                    AppReportColumn(
                      key: 'name',
                      label: l.cashbackGridCustomer,
                      valueGetter: (r) => r.name,
                      width: 240,
                      sortable: false,
                    ),
                    AppReportColumn(
                      key: 'expiry',
                      label: l.cashbackUiNextExpiry,
                      valueGetter: (r) => r.nextExpiry,
                      formatter: date,
                      width: 150,
                      sortable: false,
                    ),
                    AppReportColumn(
                      key: 'nextAmount',
                      label: l.cashbackUiNextAmount,
                      valueGetter: (r) => r.nextExpiryAmount,
                      formatter: money,
                      width: 180,
                      alignment: AppReportColumnAlignment.end,
                      numeric: true,
                      sortable: false,
                    ),
                    AppReportColumn(
                      key: 'windowAmount',
                      label: l.cashbackUiWindowAmount,
                      valueGetter: (r) => r.windowAmount,
                      formatter: money,
                      width: 165,
                      alignment: AppReportColumnAlignment.end,
                      numeric: true,
                      sortable: false,
                    ),
                    AppReportColumn(
                      key: 'items',
                      label: l.cashbackUiMetricItems,
                      valueGetter: (r) => r.expiringItems,
                      width: 90,
                      alignment: AppReportColumnAlignment.end,
                      sortable: false,
                    ),
                    AppReportColumn(
                      key: 'mobile',
                      label: l.cashbackUiMobile,
                      valueGetter: (r) =>
                          r.hasMobile ? l.cashbackUiYes : l.cashbackUiNo,
                      width: 160,
                      sortable: false,
                    ),
                  ],
                );
              }
              return AppReportGrid<CashbackReviewItem>(
                key: ValueKey('review/${c.agentId}/${c.page}'),
                rows: review?.items ?? const [],
                style: style,
                availableWidth: constraints.maxWidth,
                emptyMessage: l.cashbackUiEmpty,
                columns: [
                  AppReportColumn(
                    key: 'id',
                    label: l.cashbackHubTitle,
                    valueGetter: (r) => r.cashbackId,
                    width: 110,
                    sortable: false,
                  ),
                  AppReportColumn(
                    key: 'item',
                    label: l.cashbackUiItem,
                    valueGetter: (r) => r.item,
                    width: 80,
                    sortable: false,
                  ),
                  AppReportColumn(
                    key: 'reason',
                    label: l.cashbackGridReason,
                    valueGetter: (r) => cashbackReasonLabel(r.reason, l),
                    width: 240,
                    sortable: false,
                  ),
                  AppReportColumn(
                    key: 'release',
                    label: l.cashbackUiRelease,
                    valueGetter: (r) => r.releaseDate,
                    formatter: date,
                    width: 150,
                    sortable: false,
                  ),
                  AppReportColumn(
                    key: 'expiry',
                    label: l.cashbackUiNextExpiry,
                    valueGetter: (r) => r.expiryDate,
                    formatter: date,
                    width: 150,
                    sortable: false,
                  ),
                  AppReportColumn(
                    key: 'balance',
                    label: l.cashbackUiMetricBalance,
                    valueGetter: (r) => r.balance,
                    formatter: money,
                    width: 160,
                    alignment: AppReportColumnAlignment.end,
                    numeric: true,
                    sortable: false,
                  ),
                ],
              );
            },
          ),
          SizedBox(height: context.appTokens.gapMd),
          AppTablePaginationFooter(
            currentPage: c.page,
            totalPages: c.lastPage,
            pageSize: c.pageSize,
            rangeStart: count == 0 ? 0 : (c.page - 1) * c.pageSize + 1,
            rangeEnd: count == 0 ? 0 : (c.page - 1) * c.pageSize + count,
            totalItems: c.total,
            entityLabel: l.cashbackGridRecords(c.total),
            showingLabelPrefix: l.cashbackGridShowing,
            showingLabelMiddle: l.cashbackGridOf,
            enabled: !c.loading,
            onPrevious: !c.loading && c.page > 1
                ? () => unawaited(c.setPage(c.page - 1))
                : null,
            onNext: !c.loading && c.page < c.lastPage
                ? () => unawaited(c.setPage(c.page + 1))
                : null,
            onPageSelected: (page) => unawaited(c.setPage(page)),
          ),
        ],
      ),
    );
  }
}
