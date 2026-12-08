@Tags(['e2e'])
library;

import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/di/injector.dart';
import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_filter.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/cadastro_filial_repository.dart';
import 'package:flutter_test/flutter_test.dart' hide group;
import 'package:test_api/scaffolding.dart' show group;

import 'support/e2e_agent_queries_test_helpers.dart';
import 'support/e2e_dependency_bootstrap.dart'
    show e2eAgentSqlFailureDiagnostic;

void main() {
  const requireSuccess = bool.fromEnvironment('E2E_CASHBACK_REQUIRE_SUCCESS');
  group('Cashback summary repository (e2e)', () {
    registerE2eAgentQueriesSuiteHooks();
    test('confirms internal branch 1/1 on the configured real agent', () async {
      if (shouldSkipE2eRepositoryTest('cashback_branch_scope')) {
        if (requireSuccess) {
          fail('Real branch validation requires credentials.');
        }
        markTestSkipped('Missing E2E credentials');
        return;
      }
      final result = await runE2eAppResult(
        () => getIt<CadastroFilialRepository>().loadPage(
          userId: 'user-1',
          agentId: AppEnvironment.e2eAgentId,
          clientToken: AppEnvironment.e2eClientToken,
          filter: const CadastroFilialFilter(
            codEmpresa: 1,
            codFilial: 1,
            branchOptionsProjection: true,
          ),
        ),
      );
      result.fold((data) {
        expect(data.items, hasLength(1));
        expect(data.items.single.codEmpresa, 1);
        expect(data.items.single.codFilial, 1);
        expect(data.items.single.nomeFilial.trim(), isNotEmpty);
        // ignore: avoid_print -- Internal identifiers only.
        print('Cashback catalog: confirmed company=1 branch=1');
      }, (failure) => fail(e2eAgentSqlFailureDiagnostic(failure)));
    });
    final scope = CashbackScope([(companyId: 1, branchId: 1)]);
    final history = CashbackHistoryFilter(
      scope: scope,
      period: CashbackPeriod(
        start: DateTime(2026, 11),
        end: DateTime(2026, 12, 8),
      ),
    );
    final queries = <CashbackSummaryQuery>[
      CashbackFlowQuery(history),
      CashbackBalanceQuery(CashbackBalanceFilter(scope: scope)),
      CashbackCohortQuery(CashbackCohortFilter(history: history)),
      CashbackRedemptionTimeQuery(history),
      CashbackExpiryEstimateQuery(history),
      CashbackReviewQuery(CashbackReviewFilter(scope: scope)),
      CashbackSituationsQuery(scope),
    ];
    for (final query in queries) {
      test('executes ${query.indicator.name} on the real agent', () async {
        if (shouldSkipE2eRepositoryTest('cashback_summary')) {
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
        final result = await runE2eAppResult(
          () => getIt<CashbackSummaryRepository>().load(
            execution: execution,
            query: query,
          ),
        );
        result.fold(
          (data) {
            expect(data.metadata.complete, isTrue);
            expect(data.metadata.agentId, AppEnvironment.e2eAgentId);
            expect(data.metadata.effectiveParameters['company0'], 1);
            expect(data.metadata.effectiveParameters['branch0'], 1);
            for (final row in data.rows.where((row) => row.branch != null)) {
              expect(scope.branches, contains(row.branch));
            }
            // Counts only: never log customer identities or financial values.
            // ignore: avoid_print
            print(
              'Cashback ${query.indicator.name}: groups=${data.rows.length}, '
              'populatedGroups=${data.rows.where((row) => row.metrics.values.whereType<num>().any((value) => value != 0)).length}, '
              'referenceDate=${data.metadata.referenceDate.toIso8601String()}',
            );
            final additiveMetrics = switch (query.indicator) {
              CashbackIndicator.flow => [
                CashbackMetric.generated,
                CashbackMetric.redeemedGross,
                CashbackMetric.reversed,
                CashbackMetric.redeemedNet,
              ],
              CashbackIndicator.expiryEstimate => [
                CashbackMetric.leftoverItems,
                CashbackMetric.leftoverBalance,
              ],
              _ => <CashbackMetric>[],
            };
            for (final metric in additiveMetrics) {
              num sum(CashbackGrouping grouping) => data.rows
                  .where((row) => row.grouping == grouping)
                  .fold<num>(0, (value, row) => value + row.metrics[metric]!);
              for (final grouping in [
                CashbackGrouping.branch,
                CashbackGrouping.month,
                CashbackGrouping.branchMonth,
              ]) {
                expect(
                  sum(grouping),
                  closeTo(sum(CashbackGrouping.total).toDouble(), 0.01),
                  reason:
                      '${query.indicator.name}/${metric.name}: $grouping must reconcile with total',
                );
              }
            }
            for (final row in data.rows) {
              for (final value in row.metrics.values.whereType<num>()) {
                expect(value.isFinite, isTrue);
              }
              final m = row.metrics;
              if (query.indicator == CashbackIndicator.flow) {
                expect(
                  m[CashbackMetric.redeemedNet],
                  closeTo(
                    (m[CashbackMetric.redeemedGross]! -
                            m[CashbackMetric.reversed]!)
                        .toDouble(),
                    0.01,
                  ),
                );
              }
              if (query.indicator == CashbackIndicator.balance) {
                final buckets = [
                  CashbackMetric.today,
                  CashbackMetric.nextSevenDays,
                  CashbackMetric.eightToThirtyDays,
                  CashbackMetric.afterThirtyDays,
                  CashbackMetric.noExpiry,
                ];
                expect(
                  m[CashbackMetric.balance],
                  closeTo(
                    buckets
                        .fold<num>(0, (sum, key) => sum + m[key]!)
                        .toDouble(),
                    0.01,
                  ),
                );
                expect(
                  m[CashbackMetric.expiringBalance],
                  lessThanOrEqualTo(m[CashbackMetric.balance]!),
                );
              }
              if (query.indicator == CashbackIndicator.cohort) {
                expect(
                  m[CashbackMetric.participatingCustomers],
                  lessThanOrEqualTo(m[CashbackMetric.observedCustomers]!),
                );
                if (m[CashbackMetric.observedCustomers] == 0) {
                  expect(row.redemptionPercent, isNull);
                }
              }
              if (query.indicator == CashbackIndicator.redemptionTime) {
                if (m[CashbackMetric.sampleItems] == 0) {
                  expect(row.averageDays, isNull);
                } else {
                  expect(
                    row.averageDays,
                    inInclusiveRange(
                      m[CashbackMetric.minDays]!,
                      m[CashbackMetric.maxDays]!,
                    ),
                  );
                }
              }
            }
            if (query.indicator == CashbackIndicator.situations) {
              expect(
                data.rows
                    .where((r) => r.grouping == CashbackGrouping.total)
                    .map((r) => r.category)
                    .toSet(),
                containsAll([
                  'PENDENTE',
                  'BLOQUEADO',
                  'DISPONIVEL',
                  'RESGATADO',
                  'CANCELADO',
                  'EXPIRADO',
                  'UNKNOWN',
                ]),
              );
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
              failureScope: 'Cashback summary',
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
      }, timeout: const Timeout(Duration(minutes: 4)));
    }
  });
}
