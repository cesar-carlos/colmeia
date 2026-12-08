import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/l10n/app_localizations.dart';

String cashbackIndicatorLabel(
  CashbackIndicator value,
  AppLocalizations l10n,
) => switch (value) {
  CashbackIndicator.purchases => l10n.cashbackPurchasesTitle,
  CashbackIndicator.flow => l10n.cashbackUiIndicatorFlow,
  CashbackIndicator.balance => l10n.cashbackUiIndicatorBalance,
  CashbackIndicator.customers => l10n.cashbackUiIndicatorCustomers,
  CashbackIndicator.cohort => l10n.cashbackUiIndicatorCohort,
  CashbackIndicator.redemptionTime => l10n.cashbackUiIndicatorRedemptionTime,
  CashbackIndicator.expiryEstimate => l10n.cashbackUiIndicatorExpiryEstimate,
  CashbackIndicator.reviewSummary => l10n.cashbackUiIndicatorReviewSummary,
  CashbackIndicator.reviewItems => l10n.cashbackUiIndicatorReviewItems,
  CashbackIndicator.situations => l10n.cashbackUiIndicatorSituations,
};

String cashbackMetricLabel(
  CashbackMetric value,
  AppLocalizations l10n,
) => switch (value) {
  CashbackMetric.generated => l10n.cashbackUiMetricGenerated,
  CashbackMetric.redeemedGross => l10n.cashbackUiMetricRedeemedGross,
  CashbackMetric.reversed => l10n.cashbackUiMetricReversed,
  CashbackMetric.redeemedNet => l10n.cashbackUiMetricRedeemedNet,
  CashbackMetric.creditedCustomers => l10n.cashbackUiMetricCreditedCustomers,
  CashbackMetric.redeemedCustomers => l10n.cashbackUiMetricRedeemedCustomers,
  CashbackMetric.balance => l10n.cashbackUiMetricBalance,
  CashbackMetric.expiringBalance => l10n.cashbackUiMetricExpiringBalance,
  CashbackMetric.expiringCustomers => l10n.cashbackUiMetricExpiringCustomers,
  CashbackMetric.today => l10n.cashbackUiMetricToday,
  CashbackMetric.nextSevenDays => l10n.cashbackUiMetricNextSevenDays,
  CashbackMetric.eightToThirtyDays => l10n.cashbackUiMetricEightToThirtyDays,
  CashbackMetric.afterThirtyDays => l10n.cashbackUiMetricAfterThirtyDays,
  CashbackMetric.noExpiry => l10n.cashbackUiMetricNoExpiry,
  CashbackMetric.observedCustomers => l10n.cashbackUiMetricObservedCustomers,
  CashbackMetric.participatingCustomers =>
    l10n.cashbackUiMetricParticipatingCustomers,
  CashbackMetric.sampleItems => l10n.cashbackUiMetricSampleItems,
  CashbackMetric.totalDays => l10n.cashbackUiMetricTotalDays,
  CashbackMetric.minDays => l10n.cashbackUiMetricMinDays,
  CashbackMetric.maxDays => l10n.cashbackUiMetricMaxDays,
  CashbackMetric.leftoverItems => l10n.cashbackUiMetricLeftoverItems,
  CashbackMetric.leftoverBalance => l10n.cashbackUiMetricLeftoverBalance,
  CashbackMetric.items => l10n.cashbackUiMetricItems,
  CashbackMetric.nominalValue => l10n.cashbackUiMetricNominalValue,
  CashbackMetric.expiredItems => l10n.cashbackUiMetricExpiredItems,
};

String cashbackReasonLabel(
  CashbackReviewReason value,
  AppLocalizations l10n,
) => switch (value) {
  CashbackReviewReason.expired => l10n.cashbackUiReasonExpired,
  CashbackReviewReason.missingRelease => l10n.cashbackUiReasonMissingRelease,
  CashbackReviewReason.futureRelease => l10n.cashbackUiReasonFutureRelease,
  CashbackReviewReason.missingBalance => l10n.cashbackUiReasonMissingBalance,
  CashbackReviewReason.nullBalance => l10n.cashbackUiReasonNullBalance,
  CashbackReviewReason.nonPositiveBalance =>
    l10n.cashbackUiReasonNonPositiveBalance,
};
