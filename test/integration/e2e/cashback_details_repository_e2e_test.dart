@Tags(['e2e'])
library;

import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/di/injector.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';

import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:flutter_test/flutter_test.dart' hide group;
import 'package:test_api/scaffolding.dart' show group;

import 'support/e2e_agent_queries_test_helpers.dart';
import 'support/e2e_dependency_bootstrap.dart'
    show e2eAgentSqlFailureDiagnostic;

void main() {
  const requireSuccess = bool.fromEnvironment('E2E_CASHBACK_REQUIRE_SUCCESS');
  group('Cashback details repository (e2e)', () {
    registerE2eAgentQueriesSuiteHooks();
    final scope = CashbackScope([(companyId: 1, branchId: 1)]);
    for (final customers in [true, false]) {
      test(
        'executes ${customers ? "customers" : "review"} page on the real agent',
        () async {
          if (shouldSkipE2eRepositoryTest('cashback_details')) {
            if (requireSuccess) {
              fail('Real cashback validation requires E2E credentials.');
            }
            markTestSkipped('Missing E2E credentials; cashback not validated');
            return;
          }
          final cancelScope = AgentQueriesCancelScope();
          addTearDown(cancelScope.cancelAll);
          final execution = CashbackExecution(
            userId: 'user-1',
            agentId: AppEnvironment.e2eAgentId,
            clientToken: AppEnvironment.e2eClientToken,
            forceRefresh: true,
            bridgeTimeoutMs: 30000,
            cancelScope: cancelScope,
          );
          final repository = getIt<CashbackDetailsRepository>();
          Future<AppResult<CashbackPageResult<Object>>> loadPage(
            CashbackPage page,
          ) => runE2eAppResult(
            () => customers
                ? repository.loadCustomers(
                    execution: execution,
                    filter: CashbackCustomersFilter(
                      balance: CashbackBalanceFilter(scope: scope),
                      page: page,
                    ),
                  )
                : repository.loadReviewItems(
                    execution: execution,
                    filter: CashbackReviewPageFilter(
                      review: CashbackReviewFilter(scope: scope),
                      page: page,
                    ),
                  ),
          );
          final result = await loadPage(const CashbackPage());
          result.fold(
            (data) {
              expect(data.items.length, lessThanOrEqualTo(20));
              expect(data.totalCount, greaterThanOrEqualTo(data.items.length));
              // ignore: avoid_print -- Counts only; no personal or financial data.
              print(
                'Cashback ${customers ? "customers" : "review"}: '
                'pageItems=${data.items.length}, total=${data.totalCount}',
              );
              for (final item in data.items) {
                if (item is CashbackCustomer) {
                  expect(item.nextExpiryAmount, greaterThan(0));
                  expect(
                    item.windowAmount,
                    greaterThanOrEqualTo(item.nextExpiryAmount),
                  );
                  expect(item.expiringItems, greaterThan(0));
                  expect(
                    item.nextExpiry.isBefore(data.metadata.referenceDate),
                    isFalse,
                  );
                  expect(scope.branches, contains(item.branch));
                } else if (item is CashbackReviewItem) {
                  expect(scope.branches, contains(item.branch));
                }
              }
            },
            (failure) {
              if (failure is RpcFailure &&
                  (failure.reason == 'cashbackResourceUnavailable' ||
                      failure.reason == 'cashbackIncompatibleSchema')) {
                if (requireSuccess) {
                  fail(
                    'Cashback must be available on the validation database. '
                    '${e2eAgentSqlFailureDiagnostic(failure)}',
                  );
                }
                markTestSkipped(
                  'Cashback unavailable on configured E2E database: ${failure.reason}',
                );
                return;
              }
              expectAcceptableAgentQueriesE2eFailure(
                failure,
                failureScope: 'Cashback details',
              );
              if (requireSuccess) {
                fail(
                  'Cashback data validation did not complete: '
                  '${e2eAgentSqlFailureDiagnostic(failure)}',
                );
              }
              markTestSkipped('External limitation: ${failure.runtimeType}');
            },
          );
          final first = result.getOrNull();
          if (first == null) return;
          Object key(Object item) => switch (item) {
            CashbackCustomer() => (item.branch, item.customerId),
            CashbackReviewItem() => (
              item.branch,
              item.cashbackId,
              item.item,
              item.reason,
            ),
            _ => throw StateError('Unexpected cashback page item'),
          };
          final firstKeys = first.items.map(key).toSet();
          final emptyPageNumber = first.totalCount ~/ 20 + 2;
          for (final number in {2, emptyPageNumber}) {
            final nextResult = await loadPage(CashbackPage(number: number));
            nextResult.fold((next) {
              expect(next.page.number, number);
              expect(next.metadata.agentId, AppEnvironment.e2eAgentId);
              expect(next.metadata.effectiveParameters['company0'], 1);
              expect(next.metadata.effectiveParameters['branch0'], 1);
              expect(next.items.map(key).toSet().length, next.items.length);
              // ignore: avoid_print -- Only page sizes, no private row values.
              print(
                'Cashback pagination: page=$number items=${next.items.length} total=${next.totalCount}',
              );
              expect(
                next.totalCount,
                first.totalCount,
                reason: 'Pagination validation requires stable ERP data',
              );
              expect(
                next.items.map(key).toSet().intersection(firstKeys),
                isEmpty,
              );
              expect(
                next.items.length,
                (first.totalCount - (number - 1) * 20).clamp(0, 20),
              );
              if (number == emptyPageNumber) expect(next.items, isEmpty);
            }, (failure) => fail(e2eAgentSqlFailureDiagnostic(failure)));
          }
          final back = await loadPage(const CashbackPage());
          back.fold((page) {
            expect(page.items.map(key).toList(), first.items.map(key).toList());
            expect(page.totalCount, first.totalCount);
            // ignore: avoid_print -- No row contents.
            print('Cashback pagination: returned to page 1 with stable order');
          }, (failure) => fail(e2eAgentSqlFailureDiagnostic(failure)));
        },
        timeout: const Timeout(Duration(minutes: 4)),
      );
    }
  });
}
