import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_cadastro_filial_page_use_case.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target_resolution.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_page_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/client_agents/domain/entities/agent_connection_status.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:result_dart/result_dart.dart';

class _Targets extends Mock implements AgentQueryTargetResolver {}

class _Branches extends Mock implements LoadCadastroFilialPageUseCase {}

class _Summary extends Mock implements CashbackSummaryRepository {}

class _Purchases extends Mock implements CashbackPurchasesRepository {}

class _Details extends Mock implements CashbackDetailsRepository {}

CashbackMetadata _meta(CashbackIndicator indicator) => CashbackMetadata(
  indicator: indicator,
  userId: 'user',
  agentId: 'agent',
  referenceDate: DateTime(2026, 12, 8),
  collectedAt: DateTime(2026, 12, 8),
  effectiveParameters: {},
);
CashbackSummary _summary(CashbackIndicator indicator) =>
    CashbackSummary(metadata: _meta(indicator), rows: []);
void main() {
  late _Targets targets;
  late _Branches branches;
  late _Summary summaries;
  late _Details details;
  late _Purchases purchases;
  late AuthSessionEvents events;
  late SalesCashbackController controller;
  final scope = CashbackScope([(companyId: 1, branchId: 1)]);
  final history = CashbackHistoryFilter(
    scope: scope,
    period: CashbackPeriod(
      start: DateTime(2026, 12),
      end: DateTime(2026, 12, 8),
    ),
  );
  setUpAll(() {
    registerFallbackValue(
      const CashbackExecution(userId: 'user', agentId: 'agent'),
    );
    registerFallbackValue(CashbackFlowQuery(history));
    registerFallbackValue(
      CashbackCustomersFilter(balance: CashbackBalanceFilter(scope: scope)),
    );
    registerFallbackValue(const CadastroFilialFilter());
    registerFallbackValue(
      CashbackReviewPageFilter(review: CashbackReviewFilter(scope: scope)),
    );
    registerFallbackValue(AgentQueriesCancelScope());
  });
  setUp(() {
    targets = _Targets();
    branches = _Branches();
    summaries = _Summary();
    details = _Details();
    purchases = _Purchases();
    registerFallbackValue(
      CashbackPurchasesFilter(
        branch: (companyId: 1, branchId: 1),
        period: history.period,
      ),
    );
    registerFallbackValue(
      CashbackSalesFilter(
        purchases: CashbackPurchasesFilter(
          branch: (companyId: 1, branchId: 1),
          period: history.period,
        ),
      ),
    );
    events = AuthSessionEvents();
    when(
      () => targets.resolve(
        userId: any(named: 'userId'),
        selectedAgentIds: any(named: 'selectedAgentIds'),
      ),
    ).thenAnswer(
      (_) async => const Success(
        AgentQueryTargetResolution(
          consideredApprovedTargets: [
            AgentQueryTarget(
              agentId: 'agent',
              displayName: 'Store',
              connectionStatus: AgentConnectionStatus.online,
              clientToken: 'test-token',
            ),
          ],
          missingClientTokenTargets: [],
          consideredApprovedAgentCount: 1,
        ),
      ),
    );
    when(
      () => branches(
        userId: any(named: 'userId'),
        agentId: any(named: 'agentId'),
        clientToken: any(named: 'clientToken'),
        filter: any(named: 'filter'),
        bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
        cancelScope: any(named: 'cancelScope'),
      ),
    ).thenAnswer(
      (_) async => const Success(
        CadastroFilialPageResult(
          items: [
            CadastroFilialRow(
              codEmpresa: 1,
              codFilial: 1,
              nomeFilial: 'Branch',
            ),
          ],
          totalCount: 1,
        ),
      ),
    );
    when(
      () => summaries.load(
        execution: any(named: 'execution'),
        query: any(named: 'query'),
      ),
    ).thenAnswer(
      (inv) async => Success(
        _summary(
          (inv.namedArguments[#query] as CashbackSummaryQuery).indicator,
        ),
      ),
    );
    when(
      () => details.loadCustomers(
        execution: any(named: 'execution'),
        filter: any(named: 'filter'),
      ),
    ).thenAnswer(
      (inv) async => Success(
        CashbackPageResult(
          metadata: _meta(CashbackIndicator.customers),
          items: <CashbackCustomer>[],
          totalCount: 37,
          page: (inv.namedArguments[#filter] as CashbackCustomersFilter).page,
        ),
      ),
    );
    controller = SalesCashbackController(
      targets: targets,
      branches: branches,
      summaries: summaries,
      details: details,
      purchases: purchases,
      events: events,
      now: DateTime(2026, 12, 8),
    );
  });
  tearDown(() async {
    controller.dispose();
    await events.dispose();
  });
  Future<void> select() async {
    await controller.bindUser('user');
    await controller.selectAgent('agent');
    await controller.selectBranch((companyId: 1, branchId: 1));
  }

  test(
    'selecting a branch resolves internal 1/1 without querying reports',
    () async {
      await controller.bindUser('user');
      await controller.selectAgent('agent');
      expect(controller.branch, SalesCashbackController.defaultBranch);
      expect(controller.failure, isNull);
      verifyNever(
        () => summaries.load(
          execution: any(named: 'execution'),
          query: any(named: 'query'),
        ),
      );
      final draft = controller.createFilterDraft();
      await controller.applyFilterDraft(draft);
      final query =
          verify(
                () => summaries.load(
                  execution: any(named: 'execution'),
                  query: captureAny(named: 'query'),
                ),
              ).captured.single
              as CashbackSummaryQuery;
      expect(query.scope.branches, {SalesCashbackController.defaultBranch});
      draft.dispose();
    },
  );

  test(
    'missing default scope does not select another catalog branch',
    () async {
      when(
        () => branches(
          userId: any(named: 'userId'),
          agentId: any(named: 'agentId'),
          clientToken: any(named: 'clientToken'),
          filter: any(named: 'filter'),
          bridgeTimeoutMs: any(named: 'bridgeTimeoutMs'),
          cancelScope: any(named: 'cancelScope'),
        ),
      ).thenAnswer(
        (_) async => const Success(
          CadastroFilialPageResult(
            items: [
              CadastroFilialRow(
                codEmpresa: 2,
                codFilial: 3,
                nomeFilial: 'Other',
              ),
            ],
            totalCount: 1,
          ),
        ),
      );
      await controller.bindUser('user');
      await controller.selectAgent('agent');
      expect(controller.branch, isNull);
      expect(controller.failure, isA<ValidationFailure>());
      await controller.refresh();
      verifyNever(
        () => summaries.load(
          execution: any(named: 'execution'),
          query: any(named: 'query'),
        ),
      );
    },
  );

  test('filter draft discards changes without querying reports', () async {
    await select();
    clearInteractions(summaries);
    final draft = controller.createFilterDraft();
    await draft.selectIndicator(CashbackIndicator.balance);
    await draft.setDays(30);
    expect(controller.indicator, CashbackIndicator.flow);
    expect(controller.days, 7);
    verifyNever(
      () => summaries.load(
        execution: any(named: 'execution'),
        query: any(named: 'query'),
      ),
    );
    draft.dispose();
  });

  test('applying a draft publishes all filters in one query', () async {
    await select();
    clearInteractions(summaries);
    final draft = controller.createFilterDraft();
    await draft.selectIndicator(CashbackIndicator.balance);
    await draft.setDays(30);
    await controller.applyFilterDraft(draft);
    expect(controller.indicator, CashbackIndicator.balance);
    expect(controller.days, 30);
    verify(
      () => summaries.load(
        execution: any(named: 'execution'),
        query: any(named: 'query'),
      ),
    ).called(1);
    draft.dispose();
  });

  test(
    'a draft from an ended session cannot be applied after signing in',
    () async {
      await select();
      final draft = controller.createFilterDraft();
      await draft.selectIndicator(CashbackIndicator.balance);
      await controller.bindUser(null);
      await controller.bindUser('user');
      clearInteractions(summaries);
      await controller.applyFilterDraft(draft);
      expect(controller.branch, isNull);
      verifyNever(
        () => summaries.load(
          execution: any(named: 'execution'),
          query: any(named: 'query'),
        ),
      );
      draft.dispose();
    },
  );

  test(
    'requires authorized agent and catalog branch before querying',
    () async {
      await controller.bindUser('user');
      await controller.selectAgent('other');
      await controller.selectBranch((companyId: 1, branchId: 1));
      verifyNever(
        () => summaries.load(
          execution: any(named: 'execution'),
          query: any(named: 'query'),
        ),
      );
      await select();
      final invocation = verify(
        () => summaries.load(
          execution: captureAny(named: 'execution'),
          query: captureAny(named: 'query'),
        ),
      ).captured;
      final execution = invocation[0] as CashbackExecution;
      expect(execution.userId, 'user');
      expect(execution.agentId, 'agent');
      expect(execution.forceRefresh, isTrue);
      expect((invocation[1] as CashbackFlowQuery).filter.scope.branches, {
        (companyId: 1, branchId: 1),
      });
    },
  );
  test(
    'applies period inclusively in one request and rejects invalid filters',
    () async {
      await select();
      clearInteractions(summaries);
      await controller.applyFilters(
        from: DateTime(2026, 11),
        to: DateTime(2026, 11, 30),
        windowDays: 7,
        customerSearch: '',
        mobileFilter: CashbackMobileFilter.all,
      );
      final query =
          verify(
                () => summaries.load(
                  execution: any(named: 'execution'),
                  query: captureAny(named: 'query'),
                ),
              ).captured.single
              as CashbackFlowQuery;
      expect(query.filter.period.end, DateTime(2026, 11, 30));
      expect(query.filter.period.endExclusive, DateTime.utc(2026, 12));
      await controller.setDays(0);
      verifyNoMoreInteractions(summaries);
    },
  );
  test('customer filter and page are sent to repository; changing filter resets page', () async {
    await select();
    await controller.selectIndicator(CashbackIndicator.customers);
    await controller.setPage(2);
    expect(controller.page, 2);
    await controller.applyFilters(
      from: controller.start,
      to: controller.end,
      windowDays: 30,
      customerSearch: ' Ana ',
      mobileFilter: CashbackMobileFilter.present,
    );
    final filters = verify(
      () => details.loadCustomers(
        execution: any(named: 'execution'),
        filter: captureAny(named: 'filter'),
      ),
    ).captured.cast<CashbackCustomersFilter>();
    expect(filters.map((f) => f.page.number), [1, 2, 1]);
    expect(filters.last.search, 'Ana');
    expect(filters.last.mobile, CashbackMobileFilter.present);
    expect(filters.last.balance.expiryDays, 30);
  });
  test(
    'keeps the displayed page during pagination and commits only on success',
    () async {
      await select();
      await controller.selectIndicator(CashbackIndicator.customers);
      final previous = controller.customers;
      final pending =
          Completer<AppResult<CashbackPageResult<CashbackCustomer>>>();
      when(
        () => details.loadCustomers(
          execution: any(named: 'execution'),
          filter: any(named: 'filter'),
        ),
      ).thenAnswer((_) => pending.future);
      final change = controller.setPage(2);
      expect(controller.loading, isTrue);
      expect(controller.customers, same(previous));
      expect(controller.displayedPage, 1);
      await controller.setPage(1);
      expect(controller.page, 2);
      pending.complete(
        Success(
          CashbackPageResult(
            metadata: _meta(CashbackIndicator.customers),
            items: <CashbackCustomer>[],
            totalCount: 37,
            page: const CashbackPage(number: 2),
          ),
        ),
      );
      await change;
      expect(controller.loading, isFalse);
      expect(controller.displayedPage, 2);
    },
  );

  test('pagination authorization rejection clears the retained page', () async {
    await select();
    await controller.selectIndicator(CashbackIndicator.customers);
    when(
      () => details.loadCustomers(
        execution: any(named: 'execution'),
        filter: any(named: 'filter'),
      ),
    ).thenAnswer(
      (_) async => const Failure(AuthorizationFailure(message: 'revoked')),
    );
    await controller.setPage(2);
    expect(controller.customers, isNull);
    expect(controller.metadata, isNull);
    expect(controller.failure, isA<AuthorizationFailure>());
    expect(controller.loading, isFalse);
  });

  test('purchase pagination search and sorting retain summary without refetching it', () async {
    final data = CashbackPurchasesSummary(
      metadata: _meta(CashbackIndicator.purchases),
      totals: const CashbackPurchaseTotals(
        sales: 37,
        amount: 3700,
        customers: 20,
        identifiedSales: 37,
        identifiedAmount: 3700,
        cashback: 370,
        otherPayments: 3330,
        unreconciledSales: 0,
      ),
      months: [],
    );
    when(
      () => purchases.loadSummary(
        execution: any(named: 'execution'),
        filter: any(named: 'filter'),
      ),
    ).thenAnswer((_) async => Success(data));
    when(
      () => purchases.loadSales(
        execution: any(named: 'execution'),
        filter: any(named: 'filter'),
      ),
    ).thenAnswer(
      (inv) async => Success(
        CashbackPageResult(
          metadata: _meta(CashbackIndicator.purchases),
          items: <CashbackSale>[],
          totalCount: 37,
          page: (inv.namedArguments[#filter] as CashbackSalesFilter).page,
        ),
      ),
    );
    await select();
    await controller.selectIndicator(CashbackIndicator.purchases);
    await controller.setPage(2);
    await controller.setSaleSearch(' Ana ');
    await controller.setSaleSort(CashbackSaleSort.amount);
    expect(controller.purchasesSummary, same(data));
    expect(controller.displayedPage, 1);
    verify(
      () => purchases.loadSummary(
        execution: any(named: 'execution'),
        filter: any(named: 'filter'),
      ),
    ).called(1);
    final filters = verify(
      () => purchases.loadSales(
        execution: any(named: 'execution'),
        filter: captureAny(named: 'filter'),
      ),
    ).captured.cast<CashbackSalesFilter>();
    expect(filters.map((f) => f.page.number), [1, 2, 1, 1]);
    expect(filters.last.search, 'Ana');
    expect(filters.last.sort, CashbackSaleSort.amount);
    await controller.bindUser(null);
    expect(controller.purchasesSummary, isNull);
    expect(controller.sales, isNull);
  });

  test('unvalidated estimate cannot be selected', () async {
    await select();
    clearInteractions(summaries);
    await controller.selectIndicator(CashbackIndicator.expiryEstimate);
    expect(controller.indicator, CashbackIndicator.flow);
    verifyNoMoreInteractions(summaries);
  });
  test(
    'session invalidation cancels query and rejects late response',
    () async {
      await select();
      final pending = Completer<AppResult<CashbackSummary>>();
      CashbackExecution? captured;
      when(
        () => summaries.load(
          execution: any(named: 'execution'),
          query: any(named: 'query'),
        ),
      ).thenAnswer((inv) {
        captured = inv.namedArguments[#execution] as CashbackExecution;
        return pending.future;
      });
      final loading = controller.refresh();
      await Future<void>.delayed(Duration.zero);
      events.notifyInvalidated();
      await Future<void>.delayed(Duration.zero);
      expect(captured!.cancelScope!.isCancelled, isTrue);
      expect(controller.boundUserId, isNull);
      pending.complete(Success(_summary(CashbackIndicator.flow)));
      await loading;
      expect(controller.summary, isNull);
      expect(controller.agents, isEmpty);
      expect(controller.loading, isFalse);
    },
  );
  test('revoked authorization clears data and does not query', () async {
    await select();
    clearInteractions(summaries);
    when(
      () => targets.resolve(
        userId: any(named: 'userId'),
        selectedAgentIds: any(named: 'selectedAgentIds'),
      ),
    ).thenAnswer(
      (_) async => const Failure(AuthorizationFailure(message: 'revoked')),
    );
    await controller.refresh();
    expect(controller.failure, isA<AuthorizationFailure>());
    expect(controller.summary, isNull);
    verifyNoMoreInteractions(summaries);
  });
  test('old response cannot overwrite a new indicator', () async {
    await select();
    final pending = Completer<AppResult<CashbackSummary>>();
    when(
      () => summaries.load(
        execution: any(named: 'execution'),
        query: any(named: 'query'),
      ),
    ).thenAnswer((inv) {
      final query = inv.namedArguments[#query] as CashbackSummaryQuery;
      return query.indicator == CashbackIndicator.flow
          ? pending.future
          : Future.value(Success(_summary(query.indicator)));
    });
    final old = controller.refresh();
    await Future<void>.delayed(Duration.zero);
    await controller.selectIndicator(CashbackIndicator.balance);
    pending.complete(Success(_summary(CashbackIndicator.flow)));
    await old;
    expect(controller.summary!.metadata.indicator, CashbackIndicator.balance);
  });
  test(
    'expiry and cohort windows remain independent across indicators',
    () async {
      await select();
      await controller.selectIndicator(CashbackIndicator.balance);
      await controller.setDays(30);
      await controller.selectIndicator(CashbackIndicator.cohort);
      expect(controller.days, 7);
      await controller.setDays(14);
      await controller.selectIndicator(CashbackIndicator.customers);
      expect(controller.days, 30);
      await controller.selectIndicator(CashbackIndicator.cohort);
      expect(controller.days, 14);
      final queries = verify(
        () => summaries.load(
          execution: any(named: 'execution'),
          query: captureAny(named: 'query'),
        ),
      ).captured.whereType<CashbackCohortQuery>();
      expect(queries.map((q) => q.filter.observationDays), [7, 14, 14]);
    },
  );

  for (final remaining in [0, 1]) {
    test(
      'recovers an obsolete customer page when total shrinks to $remaining',
      () async {
        await select();
        await controller.selectIndicator(CashbackIndicator.customers);
        clearInteractions(details);
        when(
          () => details.loadCustomers(
            execution: any(named: 'execution'),
            filter: any(named: 'filter'),
          ),
        ).thenAnswer(
          (inv) async => Success(
            CashbackPageResult(
              metadata: _meta(CashbackIndicator.customers),
              items: <CashbackCustomer>[],
              totalCount: remaining,
              page:
                  (inv.namedArguments[#filter] as CashbackCustomersFilter).page,
            ),
          ),
        );
        await controller.setPage(2);
        expect(controller.page, 1);
        expect(controller.total, remaining);
        expect(controller.loading, isFalse);
        final filters = verify(
          () => details.loadCustomers(
            execution: any(named: 'execution'),
            filter: captureAny(named: 'filter'),
          ),
        ).captured.cast<CashbackCustomersFilter>();
        expect(filters.map((f) => f.page.number), [2, 1]);
        await controller.setPage(1);
        verifyNoMoreInteractions(details);
      },
    );
  }

  test('logout clears private customer filters and both windows', () async {
    await select();
    await controller.selectIndicator(CashbackIndicator.customers);
    await controller.applyFilters(
      from: controller.start,
      to: controller.end,
      windowDays: 30,
      customerSearch: 'Private customer',
      mobileFilter: CashbackMobileFilter.present,
    );
    await controller.bindUser(null);
    expect(controller.search, isEmpty);
    expect(controller.mobile, CashbackMobileFilter.all);
    expect(controller.days, 7);
    expect(controller.page, 1);
    expect(controller.customers, isNull);
  });
  test(
    'reselecting the current indicator preserves filters without refetching',
    () async {
      await select();
      await controller.selectIndicator(CashbackIndicator.customers);
      await controller.setSearch('Ana');
      clearInteractions(details);
      await controller.selectIndicator(CashbackIndicator.customers);
      expect(controller.search, 'Ana');
      verifyNoMoreInteractions(details);
    },
  );

  test('review list also recovers when its last page disappears', () async {
    var remaining = 37;
    when(
      () => details.loadReviewItems(
        execution: any(named: 'execution'),
        filter: any(named: 'filter'),
      ),
    ).thenAnswer(
      (inv) async => Success(
        CashbackPageResult(
          metadata: _meta(CashbackIndicator.reviewItems),
          items: <CashbackReviewItem>[],
          totalCount: remaining,
          page: (inv.namedArguments[#filter] as CashbackReviewPageFilter).page,
        ),
      ),
    );
    await select();
    await controller.selectIndicator(CashbackIndicator.reviewItems);
    clearInteractions(details);
    remaining = 0;
    await controller.setPage(2);
    expect(controller.page, 1);
    expect(controller.review!.totalCount, 0);
    final filters = verify(
      () => details.loadReviewItems(
        execution: any(named: 'execution'),
        filter: captureAny(named: 'filter'),
      ),
    ).captured.cast<CashbackReviewPageFilter>();
    expect(filters.map((f) => f.page.number), [2, 1]);
  });
}
