import 'package:colmeia/core/errors/app_result.dart';

import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';

enum CashbackSaleSort { date, saleId, customer, amount, cashback }

class CashbackPurchasesFilter {
  const CashbackPurchasesFilter({required this.branch, required this.period});
  final CashbackBranch branch;
  final CashbackPeriod period;
  String? validationError() =>
      CashbackScope([branch]).validationError() ?? period.validationError();
}

class CashbackSalesFilter {
  const CashbackSalesFilter({
    required this.purchases,
    this.page = const CashbackPage(),
    this.search = '',
    this.sort = CashbackSaleSort.date,
    this.direction = CashbackSortDirection.descending,
  });
  final CashbackPurchasesFilter purchases;
  final CashbackPage page;
  final String search;
  final CashbackSaleSort sort;
  final CashbackSortDirection direction;
  String? validationError() =>
      purchases.validationError() ??
      page.validationError() ??
      (search.length > 200 ? 'Search is too long' : null);
}

/// Components are additive; customer counts must be computed for the whole scope.
class CashbackPurchaseTotals {
  const CashbackPurchaseTotals({
    required this.sales,
    required this.amount,
    required this.customers,
    required this.identifiedSales,
    required this.identifiedAmount,
    required this.cashback,
    required this.otherPayments,
    required this.unreconciledSales,
  });
  final int sales;
  final num amount;
  final int customers;
  final int identifiedSales;
  final num identifiedAmount;
  final num cashback;
  final num otherPayments;
  final int unreconciledSales;
  int get unidentifiedSales => sales - identifiedSales;
  double? get averageTicket => sales == 0 ? null : amount / sales;
  double? get purchasesPerCustomer =>
      customers == 0 ? null : identifiedSales / customers;
  double? get averageCustomerSpend =>
      customers == 0 ? null : identifiedAmount / customers;
  double? get cashbackPercent => amount <= 0 ? null : 100 * cashback / amount;
}

class CashbackPurchaseMonth {
  const CashbackPurchaseMonth({
    required this.year,
    required this.month,
    required this.totals,
  });
  final int year;
  final int month;
  final CashbackPurchaseTotals totals;
}

class CashbackPurchasesSummary {
  CashbackPurchasesSummary({
    required this.metadata,
    required this.totals,
    required Iterable<CashbackPurchaseMonth> months,
  }) : months = List.unmodifiable(months);
  final CashbackMetadata metadata;
  final CashbackPurchaseTotals totals;
  final List<CashbackPurchaseMonth> months;
  bool get includesPartialDay {
    final end = DateTime.parse(
      metadata.effectiveParameters['endExclusive']! as String,
    );
    return metadata.referenceDate.isBefore(end);
  }
}

class CashbackSale {
  const CashbackSale({
    required this.branch,
    required this.saleId,
    required this.date,
    required this.customerId,
    required this.customerName,
    required this.amount,
    required this.cashback,
    required this.otherPayments,
  });
  final CashbackBranch branch;
  final int saleId;
  final DateTime date;
  final int? customerId;
  final String? customerName;
  final num amount;
  final num cashback;
  final num otherPayments;
  num get reconciliationDifference => amount - cashback - otherPayments;
  bool get reconciled => reconciliationDifference.abs() <= .01;
  double? get cashbackPercent => amount <= 0 ? null : 100 * cashback / amount;
}

abstract interface class CashbackPurchasesRepository {
  Future<AppResult<CashbackPurchasesSummary>> loadSummary({
    required CashbackExecution execution,
    required CashbackPurchasesFilter filter,
  });
  Future<AppResult<CashbackPageResult<CashbackSale>>> loadSales({
    required CashbackExecution execution,
    required CashbackSalesFilter filter,
  });
}
