import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';

enum CashbackGrouping { total, branch, month, branchMonth }

class CashbackSummaryRow {
  CashbackSummaryRow({
    required this.grouping,
    required Map<CashbackMetric, num?> metrics,
    this.branch,
    this.year,
    this.month,
    this.category,
  }) : metrics = Map.unmodifiable(metrics);
  final CashbackGrouping grouping;
  final CashbackBranch? branch;
  final int? year;
  final int? month;
  final String? category;
  final Map<CashbackMetric, num?> metrics;
  double? get redemptionPercent {
    final count = metrics[CashbackMetric.observedCustomers];
    return count == null || count == 0
        ? null
        : 100 * metrics[CashbackMetric.participatingCustomers]! / count;
  }

  double? get averageDays {
    final count = metrics[CashbackMetric.sampleItems];
    return count == null || count == 0
        ? null
        : metrics[CashbackMetric.totalDays]! / count;
  }
}

class CashbackMetadata {
  CashbackMetadata({
    required this.indicator,
    required this.userId,
    required this.agentId,
    required this.referenceDate,
    required this.collectedAt,
    required Map<String, Object?> effectiveParameters,
  }) : effectiveParameters = Map.unmodifiable(effectiveParameters);
  final CashbackIndicator indicator;
  final String userId;
  final String agentId;
  final DateTime referenceDate;
  final DateTime collectedAt;
  final Map<String, Object?> effectiveParameters;
  int get formatVersion => 1;
  bool get complete => true;
  bool get estimated => CashbackCatalog.describe(indicator).estimated;

  /// The expiry estimate requires real ERP validation before a UI enables it.
  bool get requiresBusinessValidation => estimated;
}

class CashbackSummary {
  CashbackSummary({
    required this.metadata,
    required Iterable<CashbackSummaryRow> rows,
  }) : rows = List.unmodifiable(rows);
  final CashbackMetadata metadata;
  final List<CashbackSummaryRow> rows;
}

class CashbackPageResult<T> {
  CashbackPageResult({
    required this.metadata,
    required Iterable<T> items,
    required this.totalCount,
    required this.page,
  }) : items = List.unmodifiable(items);
  final CashbackMetadata metadata;
  final List<T> items;
  final int totalCount;
  final CashbackPage page;
}

class CashbackCustomer {
  const CashbackCustomer({
    required this.branch,
    required this.customerId,
    required this.name,
    required this.nextExpiry,
    required this.nextExpiryAmount,
    required this.windowAmount,
    required this.expiringItems,
    required this.hasMobile,
  });
  final CashbackBranch branch;
  final int? customerId;
  final String? name;
  final DateTime nextExpiry;
  final num nextExpiryAmount;
  final num windowAmount;
  final int expiringItems;
  final bool hasMobile;
}

class CashbackReviewItem {
  const CashbackReviewItem({
    required this.branch,
    required this.cashbackId,
    required this.item,
    required this.reason,
    this.releaseDate,
    this.expiryDate,
    this.balance,
  });
  final CashbackBranch branch;
  final int cashbackId;
  final int item;
  final CashbackReviewReason reason;
  final DateTime? releaseDate;
  final DateTime? expiryDate;
  final num? balance;
}
