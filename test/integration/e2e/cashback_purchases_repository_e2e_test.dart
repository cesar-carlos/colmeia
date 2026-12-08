@Tags(['e2e'])
library;

import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/di/injector.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:flutter_test/flutter_test.dart' hide group;
import 'package:test_api/scaffolding.dart' show group;

import 'support/e2e_agent_queries_test_helpers.dart';
import 'support/e2e_dependency_bootstrap.dart'
    show e2eAgentSqlFailureDiagnostic;

void main() {
  const strict = bool.fromEnvironment('E2E_CASHBACK_REQUIRE_SUCCESS');
  group('Cashback purchases repository (e2e)', () {
    registerE2eAgentQueriesSuiteHooks();
    final filter = CashbackPurchasesFilter(
      branch: (companyId: 1, branchId: 1),
      period: CashbackPeriod(
        start: DateTime(2026, 11),
        end: DateTime(2026, 12, 8),
      ),
    );
    test('summary reconciles with all bounded sale pages on real database', () async {
      if (shouldSkipE2eRepositoryTest('cashback_purchases')) {
        if (strict) fail('Missing real database credentials');
        markTestSkipped('Missing E2E credentials');
        return;
      }
      final execution = CashbackExecution(
        userId: 'user-1',
        agentId: AppEnvironment.e2eAgentId,
        clientToken: AppEnvironment.e2eClientToken,
        forceRefresh: true,
        bridgeTimeoutMs: 30000,
      );
      final repo = getIt<CashbackPurchasesRepository>();
      final result = await runE2eAppResult(
        () => repo.loadSummary(execution: execution, filter: filter),
      );
      final failure = result.exceptionOrNull();
      if (failure != null) {
        if (strict) fail(e2eAgentSqlFailureDiagnostic(failure));
        expectAcceptableAgentQueriesE2eFailure(
          failure,
          failureScope: 'cashback purchases',
        );
        return;
      }
      final summary = result.getOrNull()!;
      expect(summary.metadata.agentId, AppEnvironment.e2eAgentId);
      final collected = <CashbackSale>[];
      final ids = <int>{};
      for (var page = 1; page <= 200; page++) {
        final loaded = await runE2eAppResult(
          () => repo.loadSales(
            execution: execution,
            filter: CashbackSalesFilter(
              purchases: filter,
              page: CashbackPage(number: page, size: 2),
            ),
          ),
        );
        if (loaded.isError()) {
          fail(e2eAgentSqlFailureDiagnostic(loaded.exceptionOrNull()!));
        }
        final data = loaded.getOrNull()!;
        expect(
          data.totalCount,
          summary.totals.sales,
          reason: 'ERP changed during validation',
        );
        for (final sale in data.items) {
          expect(ids.add(sale.saleId), isTrue);
          expect(sale.branch, filter.branch);
          expect(sale.cashback, greaterThan(0));
        }
        collected.addAll(data.items);
        if (collected.length >= data.totalCount) break;
      }
      expect(
        collected.length,
        summary.totals.sales,
        reason: 'Restrict period if validation exceeds 400 sales',
      );
      expect(
        collected.fold<num>(0, (n, s) => n + s.amount),
        closeTo(summary.totals.amount, .01),
      );
      expect(
        collected.fold<num>(0, (n, s) => n + s.cashback),
        closeTo(summary.totals.cashback, .01),
      );
      expect(
        collected.fold<num>(0, (n, s) => n + s.otherPayments),
        closeTo(summary.totals.otherPayments, .01),
      );
      expect(
        collected.map((s) => s.customerId).whereType<int>().toSet().length,
        summary.totals.customers,
      );
      final again = await runE2eAppResult(
        () => repo.loadSales(
          execution: execution,
          filter: CashbackSalesFilter(
            purchases: filter,
            page: const CashbackPage(size: 2),
          ),
        ),
      );
      expect(
        again.getOrNull()!.items.map((s) => s.saleId),
        collected.take(2).map((s) => s.saleId),
      );
      if (collected.isNotEmpty) {
        final searched = await runE2eAppResult(
          () => repo.loadSales(
            execution: execution,
            filter: CashbackSalesFilter(
              purchases: filter,
              search: collected.first.saleId.toString(),
            ),
          ),
        );
        expect(
          searched.getOrNull()!.items.any(
            (s) => s.saleId == collected.first.saleId,
          ),
          isTrue,
        );
      }
      final empty = await runE2eAppResult(
        () => repo.loadSales(
          execution: execution,
          filter: CashbackSalesFilter(
            purchases: filter,
            page: CashbackPage(number: summary.totals.sales + 2, size: 1),
          ),
        ),
      );
      expect(empty.getOrNull()?.items, isEmpty);
      // ignore: avoid_print -- Counts only; no customer or financial content.
      print(
        'Cashback purchases: validated ${collected.length} sales; ${summary.months.length} monthly groups',
      );
    });
  });
}
