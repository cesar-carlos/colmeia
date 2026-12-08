import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';

/// Typed summary requests cannot carry irrelevant date or page parameters.
sealed class CashbackSummaryQuery {
  const CashbackSummaryQuery();
  CashbackIndicator get indicator;
  CashbackScope get scope;
  String? validationError();

  /// Comparable analytical filters; branch pairs intentionally differ by agent.
  String get comparisonKey {
    final period = switch (this) {
      CashbackFlowQuery(:final filter) ||
      CashbackRedemptionTimeQuery(:final filter) ||
      CashbackExpiryEstimateQuery(:final filter) => filter.period,
      CashbackCohortQuery(:final filter) => filter.history.period,
      _ => null,
    };
    final days = switch (this) {
      CashbackBalanceQuery(:final filter) => filter.expiryDays,
      CashbackCohortQuery(:final filter) => filter.observationDays,
      _ => null,
    };
    final reasons = this is CashbackReviewQuery
        ? ((this as CashbackReviewQuery).filter.reasons
                  .map((r) => r.name)
                  .toList()
                ..sort())
              .join(',')
        : '';
    String date(DateTime d) => '${d.year}-${d.month}-${d.day}';
    return '${indicator.name}|${period == null ? '' : '${date(period.start)}/${date(period.end)}'}|$days|$reasons';
  }
}

final class CashbackFlowQuery extends CashbackSummaryQuery {
  const CashbackFlowQuery(this.filter);
  final CashbackHistoryFilter filter;
  @override
  CashbackIndicator get indicator => CashbackIndicator.flow;
  @override
  CashbackScope get scope => filter.scope;
  @override
  String? validationError() => filter.validationError();
}

final class CashbackBalanceQuery extends CashbackSummaryQuery {
  const CashbackBalanceQuery(this.filter);
  final CashbackBalanceFilter filter;
  @override
  CashbackIndicator get indicator => CashbackIndicator.balance;
  @override
  CashbackScope get scope => filter.scope;
  @override
  String? validationError() => filter.validationError();
}

final class CashbackCohortQuery extends CashbackSummaryQuery {
  const CashbackCohortQuery(this.filter);
  final CashbackCohortFilter filter;
  @override
  CashbackIndicator get indicator => CashbackIndicator.cohort;
  @override
  CashbackScope get scope => filter.history.scope;
  @override
  String? validationError() => filter.validationError();
}

final class CashbackRedemptionTimeQuery extends CashbackSummaryQuery {
  const CashbackRedemptionTimeQuery(this.filter);
  final CashbackHistoryFilter filter;
  @override
  CashbackIndicator get indicator => CashbackIndicator.redemptionTime;
  @override
  CashbackScope get scope => filter.scope;
  @override
  String? validationError() => filter.validationError();
}

final class CashbackExpiryEstimateQuery extends CashbackSummaryQuery {
  const CashbackExpiryEstimateQuery(this.filter);
  final CashbackHistoryFilter filter;
  @override
  CashbackIndicator get indicator => CashbackIndicator.expiryEstimate;
  @override
  CashbackScope get scope => filter.scope;
  @override
  String? validationError() => filter.validationError();
}

final class CashbackReviewQuery extends CashbackSummaryQuery {
  const CashbackReviewQuery(this.filter);
  final CashbackReviewFilter filter;
  @override
  CashbackIndicator get indicator => CashbackIndicator.reviewSummary;
  @override
  CashbackScope get scope => filter.scope;
  @override
  String? validationError() => filter.validationError();
}

final class CashbackSituationsQuery extends CashbackSummaryQuery {
  const CashbackSituationsQuery(this.scope);
  @override
  final CashbackScope scope;
  @override
  CashbackIndicator get indicator => CashbackIndicator.situations;
  @override
  String? validationError() => scope.validationError();
}
