import 'package:colmeia/core/formatters/app_br_formatters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:colmeia/features/sales/presentation/localization/sales_cashback_l10n.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_cashback_details_grid.dart';
import 'package:colmeia/features/sales/presentation/widgets/sales_cashback_purchases_results.dart';
import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/design_system/app_colors.dart';
import 'package:colmeia/shared/design_system/app_theme_tokens.dart';
import 'package:colmeia/shared/widgets/app_section_card_with_heading.dart';
import 'package:colmeia/shared/widgets/charts/app_chart_models.dart';
import 'package:colmeia/shared/widgets/charts/app_step_line_chart.dart';
import 'package:colmeia/shared/widgets/metrics/app_metric_stat_card.dart';
import 'package:colmeia/shared/widgets/metrics/app_responsive_metric_stat_grid.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

class SalesCashbackResults extends StatelessWidget {
  const SalesCashbackResults({required this.controller, super.key});
  final SalesCashbackController controller;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    if (c.indicator == CashbackIndicator.purchases) {
      return SalesCashbackPurchasesResults(controller: c);
    }
    final l = AppLocalizations.of(context);
    final gap = SizedBox(height: context.appTokens.gapMd);
    final number = NumberFormat.decimalPatternDigits(
      locale: l.localeName,
      decimalDigits: 2,
    );
    final wholeNumber = NumberFormat.decimalPattern(l.localeName);
    String value(num? n, {bool money = false, bool integer = false}) =>
        n == null
        ? '—'
        : money
        ? AppBrFormatters.currency(n)
        : integer
        ? wholeNumber.format(n)
        : number.format(n);
    String date(DateTime? d) =>
        d == null ? '—' : AppBrFormatters.shortDateFormat.format(d);
    final metadata = c.metadata;
    if (metadata == null) return const SizedBox.shrink();
    final totals =
        c.summary?.rows
            .where((r) => r.grouping == CashbackGrouping.total)
            .toList() ??
        [];
    final monthly =
        (c.summary?.rows
                  .where(
                    (r) =>
                        r.grouping == CashbackGrouping.month &&
                        r.year != null &&
                        r.month != null,
                  )
                  .toList() ??
              [])
          ..sort(
            (a, b) => DateTime(
              a.year!,
              a.month!,
            ).compareTo(DateTime(b.year!, b.month!)),
          );
    final chartMetrics = c.indicator == CashbackIndicator.flow
        ? [CashbackMetric.generated, CashbackMetric.redeemedNet]
        : c.indicator == CashbackIndicator.cohort
        ? [
            CashbackMetric.observedCustomers,
            CashbackMetric.participatingCustomers,
          ]
        : <CashbackMetric>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '${l.cashbackUiReference}: ${date(metadata.referenceDate)} · ${l.cashbackUiCollected}: ${AppBrFormatters.shortDateTimeFormat.format(metadata.collectedAt)}',
        ),
        gap,
        for (final row in totals) ...[
          if (row.category != null)
            Padding(
              padding: EdgeInsets.only(bottom: context.appTokens.gapSm),
              child: Text(
                _category(row.category!, l),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          AppResponsiveMetricStatGrid(
            narrowColumns: 1,
            children: [
              if (c.indicator == CashbackIndicator.cohort)
                AppMetricStatCard(
                  leading: const Icon(Icons.percent),
                  label: l.cashbackUiRate,
                  emphasis: AppMetricStatCardEmphasis.accent,
                  value: row.redemptionPercent == null
                      ? '—'
                      : (NumberFormat.percentPattern(l.localeName)
                              ..minimumFractionDigits = 2
                              ..maximumFractionDigits = 2)
                            .format(row.redemptionPercent! / 100),
                  trendWidget: Text(
                    l.cashbackUiCohortWindow(
                      metadata.effectiveParameters['days'] as int? ?? c.days,
                    ),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  tooltipMessage: l.cashbackUiCohortCalculation,
                ),
              for (final metric in row.metrics.entries.where(
                (entry) => entry.key != CashbackMetric.redeemedGross,
              ))
                AppMetricStatCard(
                  leading: Icon(_metricIcon(metric.key)),
                  label: cashbackMetricLabel(metric.key, l),
                  value: value(
                    metric.value,
                    integer:
                        CashbackCatalog.unit(metric.key) ==
                            CashbackUnit.count ||
                        CashbackCatalog.unit(metric.key) == CashbackUnit.days,
                    money:
                        CashbackCatalog.unit(metric.key) == CashbackUnit.money,
                  ),
                ),
              if (c.indicator == CashbackIndicator.redemptionTime)
                AppMetricStatCard(
                  leading: const Icon(Icons.schedule),
                  label: l.cashbackUiAverage,
                  value: value(row.averageDays),
                ),
            ],
          ),
          gap,
        ],
        if (c.indicator == CashbackIndicator.cohort) ...[
          AppSectionCardWithHeading(
            title: l.cashbackUiCohortCalculationTitle,
            subtitle: l.cashbackUiCohortWindow(
              metadata.effectiveParameters['days'] as int? ?? c.days,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.cashbackUiCohortCalculation),
                gap,
                Text(l.cashbackUiCohortEligibility),
                gap,
                Text(l.cashbackUiCohortMeaning),
                if (totals.isEmpty ||
                    totals.every((row) => row.redemptionPercent == null)) ...[
                  gap,
                  Text(l.cashbackUiCohortNoSample),
                ],
              ],
            ),
          ),
          gap,
        ],
        if (monthly.isNotEmpty && chartMetrics.isNotEmpty) ...[
          AppStepLineChart(
            title: l.cashbackUiMonthly,
            style: AppStepLineChartStyle(
              showMarkers: true,
              yAxisFormat: c.indicator == CashbackIndicator.flow
                  ? AppBrFormatters.compactCurrencyFormatForLocale(l.localeName)
                  : NumberFormat.decimalPattern(l.localeName),
            ),
            entries: [
              for (final metric in chartMetrics)
                AppStepLineEntry(
                  color: metric == chartMetrics.first
                      ? Theme.of(context).colorScheme.surfaceAccent
                      : Theme.of(context).colorScheme.onTertiaryContainer,
                  label: cashbackMetricLabel(metric, l),
                  points: [
                    for (final row in monthly)
                      if (row.metrics[metric] != null)
                        AppChartPoint(
                          label: DateFormat.yMMM(l.localeName)
                              .format(DateTime(row.year!, row.month!)),
                          value: row.metrics[metric]!,
                        ),
                  ],
                ),
            ],
          ),
          gap,
        ],
        if (c.paged) SalesCashbackDetailsGrid(controller: c),
      ],
    );
  }

  IconData _metricIcon(CashbackMetric metric) => switch (metric) {
    CashbackMetric.generated => Icons.card_giftcard_outlined,
    CashbackMetric.redeemedGross => Icons.payments_outlined,
    CashbackMetric.reversed => Icons.undo_outlined,
    CashbackMetric.redeemedNet => Icons.redeem_outlined,
    CashbackMetric.creditedCustomers => Icons.person_add_alt_outlined,
    CashbackMetric.redeemedCustomers => Icons.how_to_reg_outlined,
    CashbackMetric.balance => Icons.account_balance_wallet_outlined,
    CashbackMetric.expiringBalance => Icons.hourglass_bottom_outlined,
    CashbackMetric.expiringCustomers => Icons.person_search_outlined,
    CashbackMetric.today => Icons.today_outlined,
    CashbackMetric.nextSevenDays => Icons.date_range_outlined,
    CashbackMetric.eightToThirtyDays => Icons.calendar_month_outlined,
    CashbackMetric.afterThirtyDays => Icons.event_outlined,
    CashbackMetric.noExpiry => Icons.all_inclusive,
    CashbackMetric.observedCustomers => Icons.groups_outlined,
    CashbackMetric.participatingCustomers => Icons.how_to_reg_outlined,
    CashbackMetric.sampleItems => Icons.fact_check_outlined,
    CashbackMetric.totalDays => Icons.timelapse_outlined,
    CashbackMetric.minDays => Icons.hourglass_top_outlined,
    CashbackMetric.maxDays => Icons.hourglass_bottom_outlined,
    CashbackMetric.leftoverItems => Icons.inventory_2_outlined,
    CashbackMetric.leftoverBalance => Icons.savings_outlined,
    CashbackMetric.items => Icons.receipt_long_outlined,
    CashbackMetric.nominalValue => Icons.payments_outlined,
    CashbackMetric.expiredItems => Icons.event_busy_outlined,
  };

  String _category(String category, AppLocalizations l) {
    for (final reason in CashbackReviewReason.values) {
      if (reason.name == category) return cashbackReasonLabel(reason, l);
    }
    return switch (category) {
      'UNKNOWN' => l.userRoleStatusUnknown,
      'PENDENTE' => l.userRoleStatusPending,
      'BLOQUEADO' => l.userRoleStatusBlocked,
      'EXPIRADO' => l.cashbackUiReasonExpired,
      _ => category,
    };
  }
}
