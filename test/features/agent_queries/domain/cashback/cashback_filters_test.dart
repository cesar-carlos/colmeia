import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('should reject an empty branch scope', () {
    expect(CashbackScope([]).validationError(), isNotNull);
  });

  test('should preserve company and branch pairs and copy the selection', () {
    final branches = <CashbackBranch>[
      (companyId: 1, branchId: 2),
      (companyId: 2, branchId: 1),
    ];
    final scope = CashbackScope(branches);
    branches.clear();
    expect(scope.branches.length, 2);
    expect(scope.validationError(), isNull);
    expect(scope.branches.clear, throwsUnsupportedError);
  });

  test('should include the final day across a year boundary', () {
    final period = CashbackPeriod(
      start: DateTime(2026, 12),
      end: DateTime(2026, 12, 31),
    );
    expect(period.validationError(), isNull);
    expect(period.endExclusive, DateTime.utc(2027));
  });

  test('should reject times and inverted date ranges', () {
    expect(
      CashbackPeriod(
        start: DateTime(2026, 12, 1, 1),
        end: DateTime(2026, 12, 2),
      ).validationError(),
      isNotNull,
    );
    expect(
      CashbackPeriod(
        start: DateTime(2026, 12, 3),
        end: DateTime(2026, 12, 2),
      ).validationError(),
      isNotNull,
    );
  });

  test('should enforce expiry and observation windows', () {
    final scope = CashbackScope([(companyId: 1, branchId: 1)]);
    expect(CashbackBalanceFilter(scope: scope).expiryDays, 7);
    for (final days in [0, 366]) {
      expect(
        CashbackBalanceFilter(scope: scope, expiryDays: days).validationError(),
        isNotNull,
      );
      expect(
        CashbackCohortFilter(
          history: CashbackHistoryFilter(
            scope: scope,
            period: CashbackPeriod(start: DateTime(2026), end: DateTime(2026)),
          ),
          observationDays: days,
        ).validationError(),
        isNotNull,
      );
    }
  });

  test(
    'should calculate disjoint page boundaries and reject invalid sizes',
    () {
      expect(const CashbackPage().endRow, 20);
      expect(const CashbackPage(number: 2).startRow, 21);
      expect(const CashbackPage(size: 501).validationError(), isNotNull);
      expect(const CashbackPage(number: 0).validationError(), isNotNull);
      expect(
        const CashbackPage(number: 2147483647).validationError(),
        isNotNull,
      );
    },
  );
}
