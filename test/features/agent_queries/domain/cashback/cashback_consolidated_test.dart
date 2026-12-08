import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/application/cashback/load_cashback_across_agents.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_executor.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_plan_builder.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_consolidated.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_resolution.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/agent_queries/presentation/agent_query_failure_presentation.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/l10n/app_localizations_en.dart';
import 'package:colmeia/l10n/app_localizations_pt.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _Resolver extends Mock implements AgentQueryTargetResolver {}

class _Summaries extends Mock implements CashbackSummaryRepository {}

CashbackSummary _summary(String agent, Map<CashbackMetric, num?> metrics) =>
    CashbackSummary(
      metadata: CashbackMetadata(
        indicator: CashbackIndicator.cohort,
        userId: 'user',
        agentId: agent,
        referenceDate: DateTime(2026, 12, 8),
        collectedAt: DateTime(2026, 12, 8),
        effectiveParameters: const {},
      ),
      rows: [
        CashbackSummaryRow(grouping: CashbackGrouping.total, metrics: metrics),
      ],
    );

void main() {
  final query = CashbackBalanceQuery(
    CashbackBalanceFilter(scope: CashbackScope([(companyId: 1, branchId: 1)])),
  );
  setUpAll(() {
    registerFallbackValue(query);
    registerFallbackValue(const CashbackExecution(userId: 'u', agentId: 'a'));
  });
  test('should calculate ratios from components and weight averages', () {
    final result = CashbackConsolidated([
      CashbackAgentOutcome(
        agentId: 'a',
        summary: _summary('a', {
          CashbackMetric.observedCustomers: 10,
          CashbackMetric.participatingCustomers: 5,
          CashbackMetric.sampleItems: 2,
          CashbackMetric.totalDays: 20,
          CashbackMetric.minDays: 2,
          CashbackMetric.maxDays: 18,
        }),
      ),
      CashbackAgentOutcome(
        agentId: 'b',
        summary: _summary('b', {
          CashbackMetric.observedCustomers: 90,
          CashbackMetric.participatingCustomers: 9,
          CashbackMetric.sampleItems: 8,
          CashbackMetric.totalDays: 20,
          CashbackMetric.minDays: 1,
          CashbackMetric.maxDays: 5,
        }),
      ),
    ]);
    expect(result.totals.single.redemptionPercent, 14);
    expect(result.totals.single.averageDays, 4);
    expect(result.totals.single.metrics[CashbackMetric.minDays], 1);
    expect(result.totals.single.metrics[CashbackMetric.maxDays], 18);
    expect(result.complete, isTrue);
  });
  test('should preserve null ratios when there is no sample', () {
    final row = CashbackSummaryRow(
      grouping: CashbackGrouping.total,
      metrics: {
        CashbackMetric.observedCustomers: 0,
        CashbackMetric.sampleItems: 0,
      },
    );
    expect(row.redemptionPercent, isNull);
    expect(row.averageDays, isNull);
  });
  test('should not add branch or monthly counts into distinct totals', () {
    final data = _summary('a', {CashbackMetric.creditedCustomers: 1});
    final summary = CashbackSummary(
      metadata: data.metadata,
      rows: [
        ...data.rows,
        CashbackSummaryRow(
          grouping: CashbackGrouping.month,
          year: 2026,
          month: 11,
          metrics: {CashbackMetric.creditedCustomers: 1},
        ),
        CashbackSummaryRow(
          grouping: CashbackGrouping.month,
          year: 2026,
          month: 12,
          metrics: {CashbackMetric.creditedCustomers: 1},
        ),
      ],
    );
    expect(
      CashbackConsolidated([
        CashbackAgentOutcome(agentId: 'a', summary: summary),
      ]).totals.single.metrics[CashbackMetric.creditedCustomers],
      1,
    );
  });
  test('should keep agent B data when agent A lacks the feature', () async {
    final resolver = _Resolver();
    final repository = _Summaries();
    final events = AuthSessionEvents();
    addTearDown(events.dispose);
    when(
      () => resolver.resolve(
        userId: 'user',
        selectedAgentIds: any(named: 'selectedAgentIds'),
      ),
    ).thenAnswer(
      (_) async => const Success(
        AgentQueryTargetResolution(
          consideredApprovedTargets: [
            AgentQueryTarget(
              agentId: 'a',
              displayName: 'A',
              connectionStatus: AgentConnectionStatus.online,
              clientToken: 'a',
            ),
            AgentQueryTarget(
              agentId: 'b',
              displayName: 'B',
              connectionStatus: AgentConnectionStatus.online,
              clientToken: 'b',
            ),
          ],
          missingClientTokenTargets: [],
          consideredApprovedAgentCount: 2,
        ),
      ),
    );
    when(
      () => repository.load(
        execution: any(named: 'execution'),
        query: any(named: 'query'),
      ),
    ).thenAnswer((call) async {
      final execution = call.namedArguments[#execution] as CashbackExecution;
      if (execution.agentId == 'a') {
        return const Failure(
          RpcFailure(
            message: 'missing',
            userMessage: '',
            rpcCode: -32101,
            retryable: false,
            reason: 'cashbackResourceUnavailable',
            context: {'agentSqlRpcFailureUiKey': 'cashbackResourceUnavailable'},
          ),
        );
      }
      return Success(_summary('b', {CashbackMetric.balance: 50}));
    });
    final load = LoadCashbackAcrossAgents(
      resolver,
      const AgentQueryPlanBuilder(),
      AgentQueryExecutor<CashbackAgentOutcome>(),
      repository,
      events,
    );
    final result = (await load(
      userId: 'user',
      queriesByAgent: {'a': query, 'b': query},
    )).getOrNull()!;
    expect(result.complete, isFalse);
    expect(result.hasData, isTrue);
    expect(result.agents.first.status, CashbackAgentStatus.unavailable);
    expect(result.totals.single.metrics[CashbackMetric.balance], 50);
  });
  test('should localize unavailable states without hiding the diagnostic', () {
    const failure = RpcFailure(
      message: 'technical diagnostic',
      userMessage: 'old copy',
      rpcCode: -32101,
      retryable: false,
      reason: 'cashbackResourceUnavailable',
      context: {'agentSqlRpcFailureUiKey': 'cashbackResourceUnavailable'},
    );
    final pt = AgentQueryFailurePresentation.from(
      failure,
      AppLocalizationsPtBr(),
    );
    final en = AgentQueryFailurePresentation.from(
      failure,
      AppLocalizationsEn(),
    );
    expect(pt.category, AgentQueryFailureCategory.unavailable);
    expect(pt.message, AppLocalizationsPtBr().cashbackResourceUnavailable);
    expect(en.message, AppLocalizationsEn().cashbackResourceUnavailable);
    expect(pt.showRetry, isTrue);
  });

  test(
    'should reject different analytical windows before resolving agents',
    () async {
      final resolver = _Resolver();
      final events = AuthSessionEvents();
      addTearDown(events.dispose);
      final load = LoadCashbackAcrossAgents(
        resolver,
        const AgentQueryPlanBuilder(),
        AgentQueryExecutor<CashbackAgentOutcome>(),
        _Summaries(),
        events,
      );
      final other = CashbackBalanceQuery(
        CashbackBalanceFilter(scope: query.scope, expiryDays: 30),
      );
      final result = await load(
        userId: 'user',
        queriesByAgent: {'a': query, 'b': other},
      );
      expect(result.exceptionOrNull(), isA<ValidationFailure>());
      verifyNever(
        () => resolver.resolve(
          userId: any(named: 'userId'),
          selectedAgentIds: any(named: 'selectedAgentIds'),
        ),
      );
    },
  );
}
