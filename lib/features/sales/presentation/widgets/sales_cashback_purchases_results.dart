import 'package:colmeia/core/formatters/app_br_formatters.dart';
import 'package:colmeia/core/layout/app_breakpoints.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_cashback_purchases_grid.dart';
import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/design_system/app_theme_tokens.dart';
import 'package:colmeia/shared/widgets/app_section_card_with_heading.dart';
import 'package:colmeia/shared/widgets/charts/app_chart_models.dart';
import 'package:colmeia/shared/widgets/charts/app_step_line_chart.dart';
import 'package:colmeia/shared/widgets/metrics/app_metric_stat_card.dart';
import 'package:colmeia/shared/widgets/metrics/app_responsive_metric_stat_grid.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

class SalesCashbackPurchasesResults extends StatelessWidget {
  const SalesCashbackPurchasesResults({required this.controller, super.key});
  final SalesCashbackController controller;
  @override
  Widget build(BuildContext context) {
    final data = controller.purchasesSummary;
    if (data == null) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final t = data.totals;
    final gap = SizedBox(height: context.appTokens.gapMd);
    final decimal = NumberFormat.decimalPatternDigits(
      locale: l.localeName,
      decimalDigits: 2,
    );
    final integer = NumberFormat.decimalPattern(l.localeName);
    final monthFormat = AppBreakpoints.isMobile(context)
        ? DateFormat('MM/yy', l.localeName)
        : DateFormat.yMMM(l.localeName);
    String money(num? n) => n == null ? '—' : AppBrFormatters.currency(n);
    String number(num? n) => n == null ? '—' : decimal.format(n);
    Widget card(String label, String value, IconData icon) =>
        AppMetricStatCard(leading: Icon(icon), label: label, value: value);
    AppStepLineEntry series(
      String label,
      num? Function(CashbackPurchaseTotals) value,
      Color color,
    ) => AppStepLineEntry(
      label: label,
      color: color,
      points: [
        for (final m in data.months)
          if (value(m.totals) != null)
            AppChartPoint(
              label: monthFormat.format(DateTime(m.year, m.month)),
              value: value(m.totals)!,
            ),
      ],
    );
    final color = Theme.of(context).colorScheme.onPrimaryContainer;
    Widget chart(
      String title,
      String label,
      num? Function(CashbackPurchaseTotals) value, {
      bool moneyAxis = true,
    }) => AppStepLineChart(
      title: title,
      style: AppStepLineChartStyle(
        showMarkers: true,
        yAxisFormat: moneyAxis
            ? AppBrFormatters.compactCurrencyFormatForLocale(l.localeName)
            : integer,
      ),
      entries: [series(label, value, color)],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${l.cashbackUiReference}: ${AppBrFormatters.shortDateFormat.format(data.metadata.referenceDate)} · ${l.cashbackUiCollected}: ${AppBrFormatters.shortDateTimeFormat.format(data.metadata.collectedAt)}',
        ),
        if (data.includesPartialDay) Text(l.cashbackPurchasesPartial),
        gap,
        AppResponsiveMetricStatGrid(
          narrowColumns: 1,
          children: [
            card(
              l.cashbackPurchasesAmount,
              money(t.amount),
              Icons.point_of_sale_outlined,
            ),
            card(
              l.cashbackPurchasesCount,
              integer.format(t.sales),
              Icons.receipt_long_outlined,
            ),
            card(
              l.cashbackPurchasesTicket,
              money(t.averageTicket),
              Icons.shopping_bag_outlined,
            ),
            card(
              l.cashbackPurchasesCustomers,
              integer.format(t.customers),
              Icons.groups_outlined,
            ),
            card(
              l.cashbackPurchasesUsed,
              money(t.cashback),
              Icons.redeem_outlined,
            ),
            card(
              l.cashbackPurchasesOther,
              money(t.otherPayments),
              Icons.payments_outlined,
            ),
          ],
        ),
        gap,
        Text(l.cashbackPurchasesHelp),
        gap,
        Text(l.cashbackPurchasesPaymentsHelp),
        if (t.unreconciledSales > 0) ...[
          gap,
          Text(
            l.cashbackPurchasesMismatch,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
        gap,
        AppSectionCardWithHeading(
          title: l.cashbackPurchasesAdditional,
          child: AppResponsiveMetricStatGrid(
            narrowColumns: 1,
            children: [
              card(
                l.cashbackPurchasesUnidentified,
                integer.format(t.unidentifiedSales),
                Icons.person_off_outlined,
              ),
              card(
                l.cashbackPurchasesPerCustomer,
                number(t.purchasesPerCustomer),
                Icons.repeat_outlined,
              ),
              card(
                l.cashbackPurchasesSpend,
                money(t.averageCustomerSpend),
                Icons.account_balance_wallet_outlined,
              ),
              card(
                l.cashbackPurchasesShare,
                t.cashbackPercent == null
                    ? '—'
                    : '${number(t.cashbackPercent)}%',
                Icons.percent,
              ),
            ],
          ),
        ),
        gap,
        if (data.months.isNotEmpty) ...[
          chart(
            l.cashbackPurchasesSalesChart,
            l.cashbackPurchasesAmount,
            (t) => t.amount,
          ),
          gap,
          chart(
            l.cashbackPurchasesCountChart,
            l.cashbackPurchasesCount,
            (t) => t.sales,
            moneyAxis: false,
          ),
          gap,
          chart(
            l.cashbackPurchasesTicketChart,
            l.cashbackPurchasesTicket,
            (t) => t.averageTicket,
          ),
          gap,
          AppStepLineChart(
            title: l.cashbackPurchasesPaymentsChart,
            style: AppStepLineChartStyle(
              showMarkers: true,
              yAxisFormat: AppBrFormatters.compactCurrencyFormatForLocale(
                l.localeName,
              ),
            ),
            entries: [
              series(l.cashbackPurchasesUsed, (t) => t.cashback, color),
              series(
                l.cashbackPurchasesOther,
                (t) => t.otherPayments,
                Theme.of(context).colorScheme.onTertiaryContainer,
              ),
            ],
          ),
          gap,
        ],
        SalesCashbackPurchasesGrid(
          key: ValueKey(
            '${controller.agentId}/${controller.start}/${controller.end}',
          ),
          controller: controller,
        ),
      ],
    );
  }
}
