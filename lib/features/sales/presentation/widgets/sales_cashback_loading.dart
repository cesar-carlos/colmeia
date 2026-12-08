import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/widgets/app_skeleton.dart';
import 'package:colmeia/shared/widgets/metrics/app_metric_stat_card.dart';
import 'package:colmeia/shared/widgets/metrics/app_responsive_metric_stat_grid.dart';
import 'package:material_ui/material_ui.dart';

/// Reserves the summary footprint while queries are running, without old data.
class SalesCashbackLoading extends StatelessWidget {
  const SalesCashbackLoading({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AppSkeleton(
      enabled: true,
      showDelay: Duration.zero,
      child: ExcludeSemantics(
        child: AppResponsiveMetricStatGrid(
          narrowColumns: 1,
          children: [
            for (final label in [
              l10n.cashbackUiMetricGenerated,
              l10n.cashbackUiMetricRedeemedNet,
              l10n.cashbackUiMetricCreditedCustomers,
            ])
              AppMetricStatCard(
                leading: const Icon(Icons.card_giftcard_outlined),
                label: label,
                value: '000.000,00',
              ),
          ],
        ),
      ),
    );
  }
}
