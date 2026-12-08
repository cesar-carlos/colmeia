import 'dart:async';

import 'package:colmeia/core/formatters/app_br_formatters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/design_system/app_theme_tokens.dart';
import 'package:colmeia/shared/widgets/app_section_card_with_heading.dart';
import 'package:colmeia/shared/widgets/forms/app_dropdown_field.dart';
import 'package:colmeia/shared/widgets/forms/app_text_field.dart';
import 'package:colmeia/shared/widgets/pagination/app_table_pagination_footer.dart';
import 'package:colmeia/shared/widgets/reports/app_report_column.dart';
import 'package:colmeia/shared/widgets/reports/app_report_grid.dart';
import 'package:colmeia/shared/widgets/reports/app_report_style.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

class SalesCashbackPurchasesGrid extends StatefulWidget {
  const SalesCashbackPurchasesGrid({required this.controller, super.key});
  final SalesCashbackController controller;
  @override
  State<SalesCashbackPurchasesGrid> createState() =>
      _SalesCashbackPurchasesGridState();
}

class _SalesCashbackPurchasesGridState
    extends State<SalesCashbackPurchasesGrid> {
  late final TextEditingController _search = TextEditingController(
    text: widget.controller.search,
  );
  late String _appliedSearch = widget.controller.search;

  @override
  void didUpdateWidget(covariant SalesCashbackPurchasesGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    final applied = widget.controller.search;
    if (applied != _appliedSearch) {
      _appliedSearch = applied;
      _search.value = TextEditingValue(
        text: applied,
        selection: TextSelection.collapsed(offset: applied.length),
      );
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final l = AppLocalizations.of(context);
    final rows = c.sales?.items ?? const <CashbackSale>[];
    final page = c.displayedPage;
    final count = rows.length;
    final layoutRows = c.total > c.pageSize ? c.pageSize : count;
    String money(Object? v) => AppBrFormatters.currency(v! as num);
    String sortLabel(CashbackSaleSort sort) => switch (sort) {
      CashbackSaleSort.date => l.cashbackPurchasesDate,
      CashbackSaleSort.saleId => l.cashbackPurchasesSale,
      CashbackSaleSort.customer => l.cashbackGridCustomer,
      CashbackSaleSort.amount => l.cashbackPurchasesAmount,
      CashbackSaleSort.cashback => l.cashbackPurchasesUsed,
    };
    return AppSectionCardWithHeading(
      title: l.cashbackPurchasesList,
      subtitle: l.cashbackPurchasesListHelp,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppTextField(
            controller: _search,
            label: l.cashbackPurchasesSearch,
            prefixIcon: Icons.search,
            enabled: !c.loading,
            maxLength: 200,
            textInputAction: TextInputAction.search,
            onFieldSubmitted: (value) => unawaited(c.setSaleSearch(value)),
            suffix: ValueListenableBuilder<TextEditingValue>(
              valueListenable: _search,
              builder: (context, value, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (value.text.isNotEmpty)
                    IconButton(
                      tooltip: l.reportClearSearchTooltip,
                      onPressed: c.loading
                          ? null
                          : () {
                              _search.clear();
                              unawaited(c.setSaleSearch(''));
                            },
                      icon: const Icon(Icons.clear),
                    ),
                  IconButton(
                    tooltip: l.cashbackUiApply,
                    onPressed: c.loading
                        ? null
                        : () => unawaited(c.setSaleSearch(_search.text)),
                    icon: const Icon(Icons.search),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: context.appTokens.gapMd),
          AppDropdownField<CashbackSaleSort>(
            label: l.cashbackPurchasesSort,
            value: c.saleSort,
            enabled: !c.loading,
            options: [
              for (final sort in CashbackSaleSort.values)
                AppDropdownOption(value: sort, label: sortLabel(sort)),
            ],
            onChanged: (sort) {
              if (sort != null) unawaited(c.setSaleSort(sort));
            },
          ),
          SizedBox(
            height: 4,
            child: c.loading ? const LinearProgressIndicator() : null,
          ),
          LayoutBuilder(
            builder: (context, box) => AppReportGrid<CashbackSale>(
              key: ValueKey('${c.agentId}/$page'),
              rows: rows,
              availableWidth: box.maxWidth,
              emptyMessage: l.cashbackUiEmpty,
              style: AppReportViewerStyle(
                gridHeight: layoutRows == 0
                    ? 200
                    : (64 + layoutRows * 56 + 20).toDouble().clamp(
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
              ),
              columns: [
                AppReportColumn(
                  key: 'sale',
                  label: l.cashbackPurchasesSale,
                  valueGetter: (r) => r.saleId,
                  width: 100,
                  sortable: false,
                ),
                AppReportColumn(
                  key: 'date',
                  label: l.cashbackPurchasesDate,
                  valueGetter: (r) =>
                      AppBrFormatters.shortDateTimeFormat.format(r.date),
                  width: 155,
                  sortable: false,
                ),
                AppReportColumn(
                  key: 'customer',
                  label: l.cashbackGridCustomer,
                  valueGetter: (r) => r.customerId == null
                      ? '—'
                      : '${r.customerId} · ${r.customerName ?? '—'}',
                  width: 240,
                  sortable: false,
                ),
                AppReportColumn(
                  key: 'amount',
                  label: l.cashbackPurchasesAmount,
                  valueGetter: (r) => r.amount,
                  formatter: money,
                  width: 155,
                  numeric: true,
                  alignment: AppReportColumnAlignment.end,
                  sortable: false,
                ),
                AppReportColumn(
                  key: 'cashback',
                  label: l.cashbackPurchasesUsed,
                  valueGetter: (r) => r.cashback,
                  formatter: money,
                  width: 150,
                  numeric: true,
                  alignment: AppReportColumnAlignment.end,
                  sortable: false,
                ),
                AppReportColumn(
                  key: 'other',
                  label: l.cashbackPurchasesOther,
                  valueGetter: (r) => r.otherPayments,
                  formatter: money,
                  width: 170,
                  numeric: true,
                  alignment: AppReportColumnAlignment.end,
                  sortable: false,
                ),
                AppReportColumn(
                  key: 'share',
                  label: l.cashbackPurchasesShare,
                  valueGetter: (r) => r.cashbackPercent == null
                      ? '—'
                      : NumberFormat.percentPattern(l.localeName)
                            .format(r.cashbackPercent! / 100),
                  width: 155,
                  alignment: AppReportColumnAlignment.end,
                  sortable: false,
                ),
                AppReportColumn(
                  key: 'difference',
                  label: l.cashbackPurchasesDifference,
                  valueGetter: (r) => r.reconciliationDifference,
                  formatter: money,
                  width: 170,
                  numeric: true,
                  alignment: AppReportColumnAlignment.end,
                  sortable: false,
                ),
              ],
            ),
          ),
          SizedBox(height: context.appTokens.gapMd),
          AppTablePaginationFooter(
            currentPage: page,
            totalPages: c.lastPage,
            pageSize: c.pageSize,
            rangeStart: count == 0 ? 0 : (page - 1) * c.pageSize + 1,
            rangeEnd: count == 0 ? 0 : (page - 1) * c.pageSize + count,
            totalItems: c.total,
            entityLabel: l.cashbackPurchasesCount,
            showingLabelPrefix: l.cashbackGridShowing,
            showingLabelMiddle: l.cashbackGridOf,
            enabled: !c.loading,
            onPrevious: !c.loading && page > 1
                ? () => unawaited(c.setPage(page - 1))
                : null,
            onNext: !c.loading && page < c.lastPage
                ? () => unawaited(c.setPage(page + 1))
                : null,
            onPageSelected: (p) => unawaited(c.setPage(p)),
          ),
        ],
      ),
    );
  }
}
