/// A branch is identified by its company and branch together, within an agent.
typedef CashbackBranch = ({int companyId, int branchId});

/// Explicit branch scope resolved by the authorized application context.
/// Empty selections are rejected rather than interpreted as unrestricted SQL.
class CashbackScope {
  CashbackScope(Iterable<CashbackBranch> branches)
    : branches = Set<CashbackBranch>.unmodifiable(branches);

  final Set<CashbackBranch> branches;

  String? validationError() {
    if (branches.isEmpty) return 'At least one authorized branch is required';
    if (branches.any((b) => b.companyId <= 0 || b.branchId <= 0)) {
      return 'Company and branch identifiers must be positive';
    }
    return null;
  }
}

/// Inclusive calendar dates. Times are rejected instead of silently rounded.
class CashbackPeriod {
  const CashbackPeriod({required this.start, required this.end});

  final DateTime start;
  final DateTime end;

  DateTime get endExclusive => DateTime.utc(end.year, end.month, end.day + 1);

  String? validationError() {
    if (!_isCalendarDate(start) || !_isCalendarDate(end)) {
      return 'Cashback periods require calendar dates without a time';
    }
    final first = DateTime.utc(start.year, start.month, start.day);
    final last = DateTime.utc(end.year, end.month, end.day);
    if (last.isBefore(first)) return 'End date must not precede start date';
    return null;
  }

  static bool _isCalendarDate(DateTime value) =>
      value.hour == 0 &&
      value.minute == 0 &&
      value.second == 0 &&
      value.millisecond == 0 &&
      value.microsecond == 0;
}

class CashbackHistoryFilter {
  const CashbackHistoryFilter({required this.scope, required this.period});

  final CashbackScope scope;
  final CashbackPeriod period;

  String? validationError() =>
      scope.validationError() ?? period.validationError();
}

class CashbackBalanceFilter {
  const CashbackBalanceFilter({required this.scope, this.expiryDays = 7});

  final CashbackScope scope;
  final int expiryDays;

  String? validationError() =>
      scope.validationError() ??
      (expiryDays < 1 || expiryDays > 365
          ? 'Expiry days must be between 1 and 365'
          : null);
}

class CashbackCohortFilter {
  const CashbackCohortFilter({required this.history, this.observationDays = 7});

  final CashbackHistoryFilter history;
  final int observationDays;

  String? validationError() =>
      history.validationError() ??
      (observationDays < 1 || observationDays > 365
          ? 'Observation days must be between 1 and 365'
          : null);
}

enum CashbackCustomerSort { expiry, amount, customerName, customerId }

enum CashbackReviewSort { expiry, reason, balance, item }

enum CashbackSortDirection { ascending, descending }

enum CashbackMobileFilter { all, present, absent }

enum CashbackReviewReason {
  expired,
  missingRelease,
  futureRelease,
  missingBalance,
  nullBalance,
  nonPositiveBalance,
}

class CashbackPage {
  const CashbackPage({this.number = 1, this.size = 20});

  static const int maxSize = 500;
  final int number;
  final int size;

  int get startRow => (number - 1) * size + 1;
  int get endRow => number * size;

  String? validationError() {
    if (number < 1) return 'Page number must be positive';
    if (size < 1 || size > maxSize) {
      return 'Page size must be between 1 and 500';
    }
    if (endRow > 2147483647) return 'Page exceeds the supported row range';
    return null;
  }
}

class CashbackCustomersFilter {
  const CashbackCustomersFilter({
    required this.balance,
    this.page = const CashbackPage(),
    this.search,
    this.mobile = CashbackMobileFilter.all,
    this.sort = CashbackCustomerSort.expiry,
    this.direction = CashbackSortDirection.ascending,
  });

  final CashbackBalanceFilter balance;
  final CashbackPage page;
  final String? search;
  final CashbackMobileFilter mobile;
  final CashbackCustomerSort sort;
  final CashbackSortDirection direction;

  String? get normalizedSearch =>
      search?.trim().isEmpty ?? true ? null : search!.trim();

  String? validationError() =>
      balance.validationError() ??
      page.validationError() ??
      ((normalizedSearch?.length ?? 0) > 200
          ? 'Search must not exceed 200 characters'
          : null);
}

class CashbackReviewFilter {
  CashbackReviewFilter({
    required this.scope,
    Iterable<CashbackReviewReason> reasons = const [],
  }) : reasons = Set<CashbackReviewReason>.unmodifiable(reasons);

  final CashbackScope scope;
  final Set<CashbackReviewReason> reasons;

  String? validationError() => scope.validationError();
}

class CashbackReviewPageFilter {
  const CashbackReviewPageFilter({
    required this.review,
    this.page = const CashbackPage(),
    this.sort = CashbackReviewSort.expiry,
    this.direction = CashbackSortDirection.ascending,
  });

  final CashbackReviewFilter review;
  final CashbackPage page;
  final CashbackReviewSort sort;
  final CashbackSortDirection direction;

  String? validationError() =>
      review.validationError() ?? page.validationError();
}
