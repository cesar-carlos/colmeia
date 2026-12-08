@Tags(['e2e'])
library;

import 'package:colmeia/core/config/app_environment.dart';
import 'package:colmeia/core/di/injector.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_row_reader.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_options.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:flutter_test/flutter_test.dart' hide group;
import 'package:test_api/scaffolding.dart' show group;

import 'support/e2e_agent_queries_test_helpers.dart';
import 'support/e2e_dependency_bootstrap.dart'
    show e2eAgentSqlFailureDiagnostic;

void main() {
  group('Cashback expiry estimate repository (e2e)', () {
    registerE2eAgentQueriesSuiteHooks();
    test('should reconcile expiry estimate with bounded real item movements', () async {
      if (shouldSkipE2eRepositoryTest('cashback_expiry_estimate')) {
        if (const bool.fromEnvironment('E2E_CASHBACK_REQUIRE_SUCCESS')) {
          fail('Real expiry validation requires E2E credentials.');
        }
        markTestSkipped('Missing E2E credentials');
        return;
      }
      final cancellation = AgentQueriesCancelScope();
      addTearDown(cancellation.cancelAll);
      final execution = CashbackExecution(
        userId: 'user-1',
        agentId: AppEnvironment.e2eAgentId,
        clientToken: AppEnvironment.e2eClientToken,
        forceRefresh: true,
        bridgeTimeoutMs: 30000,
        cancelScope: cancellation,
      );
      final query = CashbackExpiryEstimateQuery(
        CashbackHistoryFilter(
          scope: CashbackScope([(companyId: 1, branchId: 1)]),
          period: CashbackPeriod(
            start: DateTime(2026, 11),
            end: DateTime(2026, 12, 8),
          ),
        ),
      );
      final summaryResult = await runE2eAppResult(
        () => getIt<CashbackSummaryRepository>().load(
          execution: execution,
          query: query,
        ),
      );
      final summary = summaryResult.fold(
        (value) => value,
        (failure) => fail(e2eAgentSqlFailureDiagnostic(failure)),
      );
      // Read only the expired items in the same scope and period. Values remain
      // in memory for assertions; no identities or financial amounts are logged.
      final movementsResult = await runE2eAppResult(
        () => getIt<AgentQueriesRepository>().executeSql(
          AgentSqlExecuteRequest(
            agentId: execution.agentId,
            clientToken: execution.clientToken,
            requestingUserId: execution.userId,
            skipTransportCache: true,
            bridgeTimeoutMs: 30000,
            executeOptions: const AgentSqlExecuteOptions(
              maxRows: 201,
              sqlTimeoutMs: 10000,
              executionMode: AgentSqlExecutionMode.preserve,
            ),
            sql: '''
            SELECT TOP 200 cb.CodCashback,cb.Item,cb.DataValidade,
            m.DataLancamento,m.TipoMovimento,m.MotivoMovimento,m.Valor
            FROM Customizado.Cashback cb JOIN Customizado.CashbackMovimento m
              ON m.CodCashback=cb.CodCashback AND m.ItemCashback=cb.Item
            WHERE cb.CodEmpresa=:company AND cb.CodFilial=:branch
              AND cb.DataValidade>=CAST(:start AS DATE)
              AND cb.DataValidade<CAST(:endExclusive AS DATE)
              AND cb.DataValidade<CAST(:referenceDate AS DATE)
            ORDER BY cb.CodCashback,cb.Item,m.DataLancamento''',
            namedParams: {
              'company': 1,
              'branch': 1,
              'start': '2026-11-01',
              'endExclusive': '2026-12-09',
              'referenceDate': summary.metadata.referenceDate
                  .toIso8601String()
                  .substring(0, 10),
            },
          ),
          cancelScope: cancellation,
        ),
      );
      final movements = movementsResult.fold(
        (value) => value,
        (failure) => fail(e2eAgentSqlFailureDiagnostic(failure)),
      );
      expect(movements.rowCount, movements.rows.length);
      expect(
        movements.rows.length,
        lessThan(200),
        reason: 'Independent reconciliation requires a complete bounded sample',
      );
      final balances = <(int, int), num>{};
      var onExpiryDay = 0;
      var afterExpiryDay = 0;
      for (final raw in movements.rows) {
        final row = CashbackRowReader(raw);
        final expiry = row.requiredDate('DataValidade');
        final day = DateTime(expiry.year, expiry.month, expiry.day);
        final exclusive = DateTime(expiry.year, expiry.month, expiry.day + 1);
        final posted = row.requiredDate('DataLancamento');
        if (!posted.isBefore(exclusive)) {
          afterExpiryDay++;
          continue;
        }
        if (!posted.isBefore(day)) onExpiryDay++;
        final key = (row.requiredInt('CodCashback'), row.requiredInt('Item'));
        final sign = switch (row.text('TipoMovimento')) {
          'CREDITO' => 1,
          'DEBITO' => -1,
          _ => fail('Unrecognized movement type requires ERP validation'),
        };
        balances.update(
          key,
          (amount) => amount + sign * row.requiredNumber('Valor'),
          ifAbsent: () => sign * row.requiredNumber('Valor'),
        );
      }
      final positive = balances.values.where((value) => value > 0).toList();
      final total = summary.rows.singleWhere(
        (row) => row.grouping == CashbackGrouping.total,
      );
      expect(total.metrics[CashbackMetric.leftoverItems], positive.length);
      expect(
        total.metrics[CashbackMetric.leftoverBalance],
        closeTo(
          positive.fold<num>(0, (sum, value) => sum + value).toDouble(),
          0.01,
        ),
      );
      expect(summary.metadata.estimated, isTrue);
      expect(summary.metadata.requiresBusinessValidation, isTrue);
      expect(
        CashbackCatalog.describe(query.indicator).limitations,
        containsAll([
          'usesCurrentlyRegisteredExpiryDate',
          'sameDayWriteOffCanReduceEstimate',
          'expiredStatusIsNotRequired',
        ]),
      );
      // ignore: avoid_print -- Evidence counts only, not ERP identities/amounts.
      print(
        'Expiry reconciliation: items=${balances.length}, movements=${movements.rows.length}, '
        'onExpiryDay=$onExpiryDay, afterExpiryDay=$afterExpiryDay; '
        'does not certify ERP expiry write-off semantics.',
      );
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
