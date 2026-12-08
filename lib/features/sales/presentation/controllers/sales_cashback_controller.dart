import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_cadastro_filial_page_use_case.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_target.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_row.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:flutter/foundation.dart';

class SalesCashbackController extends ChangeNotifier {
  SalesCashbackController({
    required this._targets,
    required this._branches,
    required this._summaries,
    required this._details,
    required AuthSessionEvents events,
    CashbackPurchasesRepository? purchases,
    this._cancelBinder,
    DateTime? now,
  }) {
    _purchases = purchases;
    _eventSource = events;
    final today = now ?? DateTime.now();
    end = DateTime(today.year, today.month, today.day);
    start = DateTime(today.year, today.month, today.day - 29);
    _events = events.stream.listen((event) {
      if (event.type == AuthSessionEventType.invalidated) {
        unawaited(bindUser(null));
      }
    });
  }
  final AgentQueryTargetResolver _targets;
  final LoadCadastroFilialPageUseCase _branches;
  final CashbackSummaryRepository _summaries;
  final CashbackDetailsRepository _details;
  CashbackPurchasesRepository? _purchases;
  CashbackPurchasesSummary? purchasesSummary;
  CashbackPageResult<CashbackSale>? sales;
  CashbackSaleSort saleSort = CashbackSaleSort.date;
  CashbackSortDirection saleDirection = CashbackSortDirection.descending;
  final AgentQueriesRelayCancelScopeBinder? _cancelBinder;
  late final StreamSubscription<AuthSessionEvent> _events;
  late final AuthSessionEvents _eventSource;
  bool _filterDraft = false;
  SalesCashbackController? _draftOwner;
  int? _draftGeneration;
  AgentQueriesCancelScope? _cancel;
  String? _user;
  int _generation = 0;
  bool _disposed = false;
  List<AgentQueryTarget> agents = const [];
  List<CadastroFilialRow> branches = const [];
  String? agentId;
  CashbackBranch? branch;
  CashbackIndicator indicator = CashbackIndicator.flow;
  late DateTime start;
  late DateTime end;
  int _expiryDays = 7;
  int _observationDays = 7;
  int get days =>
      indicator == CashbackIndicator.cohort ? _observationDays : _expiryDays;
  set days(int value) {
    if (indicator == CashbackIndicator.cohort) {
      _observationDays = value;
    } else {
      _expiryDays = value;
    }
  }

  int page = 1;
  String search = '';
  CashbackMobileFilter mobile = CashbackMobileFilter.all;
  CashbackSummary? summary;
  CashbackPageResult<CashbackCustomer>? customers;
  CashbackPageResult<CashbackReviewItem>? review;
  AppFailure? failure;
  bool loading = false;
  String? get boundUserId => _user;

  Future<void> applyFilters({
    required DateTime from,
    required DateTime to,
    required int windowDays,
    required String customerSearch,
    required CashbackMobileFilter mobileFilter,
  }) async {
    if (CashbackPeriod(start: from, end: to).validationError() != null ||
        windowDays < 1 ||
        windowDays > 365 ||
        customerSearch.length > 200) {
      return;
    }
    start = from;
    end = to;
    days = windowDays;
    search = customerSearch.trim();
    mobile = mobileFilter;
    page = 1;
    await refresh();
  }

  /// Independent editing state: only the branch catalog may be loaded.
  SalesCashbackController createFilterDraft() {
    final draft =
        SalesCashbackController(
            targets: _targets,
            branches: _branches,
            summaries: _summaries,
            details: _details,
            purchases: _purchases,
            events: _eventSource,
            cancelBinder: _cancelBinder,
            now: end,
          )
          .._filterDraft = true
          .._draftOwner = this
          .._draftGeneration = _generation
          .._user = _user
          .._copyFilters(this);
    return draft;
  }

  void _copyFilters(SalesCashbackController source) {
    agents = List.unmodifiable(source.agents);
    branches = List.unmodifiable(source.branches);
    agentId = source.agentId;
    branch = source.branch;
    indicator = source.indicator;
    saleSort = source.saleSort;
    saleDirection = source.saleDirection;
    start = source.start;
    end = source.end;
    _expiryDays = source._expiryDays;
    _observationDays = source._observationDays;
    search = source.search;
    mobile = source.mobile;
    page = 1;
  }

  Future<void> applyFilterDraft(SalesCashbackController draft) async {
    if (_disposed ||
        _user == null ||
        draft._disposed ||
        draft.loading ||
        draft._draftOwner != this ||
        draft._draftGeneration != _generation ||
        draft._user != _user ||
        !supported.contains(draft.indicator) ||
        draft.branch != defaultBranch ||
        !agents.any((a) => a.agentId == draft.agentId) ||
        !draft.branches.any(
          (b) =>
              b.codEmpresa == draft.branch?.companyId &&
              b.codFilial == draft.branch?.branchId,
        ) ||
        CashbackPeriod(start: draft.start, end: draft.end).validationError() !=
            null ||
        draft.days < 1 ||
        draft.days > 365 ||
        draft.search.length > 200) {
      return;
    }
    _copyFilters(draft);
    await refresh();
  }

  static final List<CashbackIndicator> supported = List.unmodifiable(
    CashbackIndicator.values.where(
      (value) => value != CashbackIndicator.expiryEstimate,
    ),
  );
  bool get historical =>
      CashbackCatalog.describe(indicator).temporalKind !=
      CashbackTemporalKind.current;
  bool get paged => CashbackCatalog.describe(indicator).paged;
  int get total =>
      sales?.totalCount ?? customers?.totalCount ?? review?.totalCount ?? 0;
  int get displayedPage =>
      sales?.page.number ??
      customers?.page.number ??
      review?.page.number ??
      page;
  int get pageSize => (const CashbackPage()).size;
  int get lastPage => total == 0 ? 1 : (total / pageSize).ceil();
  CashbackMetadata? get metadata =>
      purchasesSummary?.metadata ??
      sales?.metadata ??
      summary?.metadata ??
      customers?.metadata ??
      review?.metadata;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  bool _valid(int generation) =>
      !_disposed && generation == _generation && _user != null;
  void _clearResults() {
    purchasesSummary = null;
    sales = null;
    summary = null;
    customers = null;
    review = null;
    failure = null;
  }

  int _begin({bool preserveResults = false}) {
    _cancel?.cancelAll();
    _cancel = AgentQueriesCancelScope();
    _cancelBinder?.call(_cancel!);
    if (preserveResults) {
      failure = null;
    } else {
      _clearResults();
    }
    loading = true;
    _generation++;
    _notify();
    return _generation;
  }

  Future<void> bindUser(String? user) async {
    if (user == _user) return;
    _user = user;
    agents = const [];
    branches = const [];
    agentId = null;
    branch = null;
    search = '';
    mobile = CashbackMobileFilter.all;
    _expiryDays = 7;
    _observationDays = 7;
    page = 1;
    final generation = _begin();
    if (user == null) {
      loading = false;
      _notify();
      return;
    }
    try {
      final result = await _targets.resolve(userId: user);
      if (!_valid(generation)) return;
      result.fold(
        (value) => agents = List.unmodifiable(value.consideredApprovedTargets),
        (error) => failure = error,
      );
    } on Exception catch (error, stack) {
      if (_valid(generation)) {
        failure = UnknownFailure(
          message: 'Cashback agent catalog failed',
          cause: error,
          stackTrace: stack,
        );
      }
    } finally {
      if (_valid(generation)) {
        loading = false;
        _notify();
      }
    }
  }

  // Same internal scope used by product margin and the incoming-invoice default.
  static const CashbackBranch defaultBranch = (companyId: 1, branchId: 1);

  Future<void> selectAgent(String id) async {
    if (_user == null || !agents.any((a) => a.agentId == id)) return;
    agentId = id;
    branch = null;
    branches = const [];
    page = 1;
    final generation = _begin();
    try {
      final target = await _authorizedTarget();
      if (!_valid(generation)) return;
      final collected = <CadastroFilialRow>[];
      var number = 1;
      var pageSize = CadastroFilialFilter.defaultPageSize;
      final seen = <CashbackBranch>{};
      while (_valid(generation)) {
        final result = await _branches(
          userId: _user!,
          agentId: id,
          clientToken: target.clientToken,
          filter: CadastroFilialFilter(
            page: number,
            pageSize: pageSize,
            branchOptionsProjection: true,
          ),
          bridgeTimeoutMs: 30000,
          cancelScope: _cancel,
        );
        if (!_valid(generation)) return;
        final value = result.fold((data) => data, (error) => throw error);
        final actualSize = value.fetchedPageSize ?? pageSize;
        if (actualSize <= 0) {
          throw const ValidationFailure(message: 'Invalid branch page size');
        }
        if (actualSize != pageSize && number > 1) {
          collected.clear();
          seen.clear();
          number = 1;
          pageSize = actualSize;
          continue;
        }
        pageSize = actualSize;
        for (final row in value.items) {
          if (!seen.add((companyId: row.codEmpresa, branchId: row.codFilial))) {
            throw const ValidationFailure(
              message: 'Branch catalog changed during pagination',
            );
          }
          collected.add(row);
        }
        if (collected.length >= value.totalCount) break;
        if (value.items.isEmpty) {
          throw const ValidationFailure(message: 'Incomplete branch catalog');
        }
        number++;
      }
      if (!_valid(generation)) return;
      branches = List.unmodifiable(collected);
      if (!branches.any(
        (row) =>
            row.codEmpresa == defaultBranch.companyId &&
            row.codFilial == defaultBranch.branchId,
      )) {
        throw const ValidationFailure(
          message: 'Cashback default company/branch 1/1 is absent from catalog',
          context: {
            AgentSqlRpcFailureUiKey.field: 'cashbackBranchScopeUnavailable',
          },
        );
      }
      branch = defaultBranch;
    } on AppFailure catch (error) {
      if (_valid(generation)) failure = error;
    } on Exception catch (error, stack) {
      if (_valid(generation)) {
        failure = UnknownFailure(
          message: 'Cashback branch catalog failed',
          cause: error,
          stackTrace: stack,
        );
      }
    } finally {
      if (_valid(generation)) {
        loading = false;
        _notify();
      }
    }
  }

  Future<AgentQueryTarget> _authorizedTarget() async {
    final user = _user!;
    final id = agentId!;
    final result = await _targets.resolve(userId: user, selectedAgentIds: {id});
    final resolved = result.fold((value) => value, (error) => throw error);
    final matches = resolved.consideredApprovedTargets.where(
      (a) => a.agentId == id && a.hasClientToken,
    );
    if (matches.isEmpty) {
      throw const AuthorizationFailure(
        message: 'Cashback agent access unavailable',
      );
    }
    return matches.first;
  }

  Future<void> selectBranch(CashbackBranch value) async {
    if (value != defaultBranch) return;
    if (!branches.any(
      (b) => b.codEmpresa == value.companyId && b.codFilial == value.branchId,
    )) {
      return;
    }
    branch = value;
    page = 1;
    await refresh();
  }

  Future<void> selectIndicator(CashbackIndicator value) async {
    if (value == indicator || !supported.contains(value)) return;
    indicator = value;
    if (value == CashbackIndicator.purchases) {
      start = DateTime(end.year, end.month);
    }
    saleSort = CashbackSaleSort.date;
    saleDirection = CashbackSortDirection.descending;
    page = 1;
    search = '';
    mobile = CashbackMobileFilter.all;
    _clearResults();
    _notify();
    await refresh();
  }

  Future<void> setPeriod(DateTime from, DateTime to) async {
    if (CashbackPeriod(start: from, end: to).validationError() != null) return;
    start = from;
    end = to;
    page = 1;
    await refresh();
  }

  Future<void> setDays(int value) async {
    if (value < 1 || value > 365) return;
    days = value;
    page = 1;
    await refresh();
  }

  Future<void> setSaleSearch(String value) async {
    if (loading ||
        value.length > 200 ||
        indicator != CashbackIndicator.purchases) {
      return;
    }
    search = value.trim();
    page = 1;
    await _refresh(preserveResults: true, purchasesPageOnly: true);
  }

  Future<void> setSaleSort(CashbackSaleSort value) async {
    if (loading || indicator != CashbackIndicator.purchases) return;
    saleSort = value;
    saleDirection = value == CashbackSaleSort.customer
        ? CashbackSortDirection.ascending
        : CashbackSortDirection.descending;
    page = 1;
    await _refresh(preserveResults: true, purchasesPageOnly: true);
  }

  Future<void> setSearch(String value) async {
    search = value;
    page = 1;
    await refresh();
  }

  Future<void> setMobile(CashbackMobileFilter value) async {
    mobile = value;
    page = 1;
    await refresh();
  }

  Future<void> setPage(int value) async {
    if (loading || value == page || value < 1 || value > lastPage) return;
    page = value;
    await _refresh(
      preserveResults: true,
      purchasesPageOnly: indicator == CashbackIndicator.purchases,
    );
  }

  Future<void> retry() async {
    if (agentId != null && branch == null) {
      await selectAgent(agentId!);
      return;
    }
    if (agentId == null && _user != null) {
      final user = _user;
      _user = null;
      await bindUser(user);
      return;
    }
    await refresh();
  }

  Future<void> refresh() async {
    if (_filterDraft) {
      _notify();
      return;
    }
    await _refresh();
  }

  Future<void> _refresh({
    bool recoverPage = true,
    bool preserveResults = false,
    bool purchasesPageOnly = false,
  }) async {
    if (_user == null || agentId == null || branch == null) return;
    final generation = _begin(preserveResults: preserveResults);
    final user = _user!;
    final id = agentId!;
    final scope = CashbackScope([branch!]);
    final history = CashbackHistoryFilter(
      scope: scope,
      period: CashbackPeriod(start: start, end: end),
    );
    try {
      final target = await _authorizedTarget();
      if (!_valid(generation)) return;
      final execution = CashbackExecution(
        userId: user,
        agentId: id,
        clientToken: target.clientToken,
        cancelScope: _cancel,
        bridgeTimeoutMs: 30000,
        forceRefresh: true,
      );
      if (indicator == CashbackIndicator.purchases) {
        final repo = _purchases;
        if (repo == null) {
          throw const ValidationFailure(
            message: 'Purchases repository not configured',
          );
        }
        final filter = CashbackPurchasesFilter(
          branch: branch!,
          period: history.period,
        );
        if (!purchasesPageOnly || purchasesSummary == null) {
          final result = await repo.loadSummary(
            execution: execution,
            filter: filter,
          );
          if (!_valid(generation)) return;
          result.fold(
            (value) => purchasesSummary = value,
            (error) => failure = error,
          );
          if (failure != null) return;
        }
        final result = await repo.loadSales(
          execution: execution,
          filter: CashbackSalesFilter(
            purchases: filter,
            page: CashbackPage(number: page),
            search: search,
            sort: saleSort,
            direction: saleDirection,
          ),
        );
        if (_valid(generation)) {
          result.fold((value) => sales = value, (error) => failure = error);
        }
      } else if (indicator == CashbackIndicator.customers) {
        final result = await _details.loadCustomers(
          execution: execution,
          filter: CashbackCustomersFilter(
            balance: CashbackBalanceFilter(scope: scope, expiryDays: days),
            page: CashbackPage(number: page),
            search: search,
            mobile: mobile,
          ),
        );
        if (_valid(generation)) {
          result.fold((value) => customers = value, (error) => failure = error);
        }
      } else if (indicator == CashbackIndicator.reviewItems) {
        final result = await _details.loadReviewItems(
          execution: execution,
          filter: CashbackReviewPageFilter(
            review: CashbackReviewFilter(scope: scope),
            page: CashbackPage(number: page),
          ),
        );
        if (_valid(generation)) {
          result.fold((value) => review = value, (error) => failure = error);
        }
      } else {
        final query = switch (indicator) {
          CashbackIndicator.flow => CashbackFlowQuery(history),
          CashbackIndicator.balance => CashbackBalanceQuery(
            CashbackBalanceFilter(scope: scope, expiryDays: days),
          ),
          CashbackIndicator.cohort => CashbackCohortQuery(
            CashbackCohortFilter(history: history, observationDays: days),
          ),
          CashbackIndicator.redemptionTime => CashbackRedemptionTimeQuery(
            history,
          ),
          CashbackIndicator.reviewSummary => CashbackReviewQuery(
            CashbackReviewFilter(scope: scope),
          ),
          CashbackIndicator.situations => CashbackSituationsQuery(scope),
          _ => throw const ValidationFailure(
            message: 'Cashback indicator not released',
          ),
        };
        final result = await _summaries.load(
          execution: execution,
          query: query,
        );
        if (_valid(generation)) {
          result.fold((value) => summary = value, (error) => failure = error);
        }
      }
      // ERP updates can remove rows between pages. Retry the last valid page
      // only once; a changing database must not cause an unbounded reload loop.
      if (_valid(generation) &&
          failure == null &&
          paged &&
          recoverPage &&
          page > lastPage) {
        page = lastPage;
        await _refresh(
          recoverPage: false,
          preserveResults: true,
          purchasesPageOnly: indicator == CashbackIndicator.purchases,
        );
      }
    } on AppFailure catch (error) {
      if (_valid(generation)) failure = error;
    } on Exception catch (error, stack) {
      if (_valid(generation)) {
        failure = UnknownFailure(
          message: 'Cashback report failed',
          cause: error,
          stackTrace: stack,
        );
      }
    } finally {
      if (_valid(generation)) {
        if (failure != null) {
          final error = failure;
          _clearResults();
          failure = error;
        }
        loading = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _cancel?.cancelAll();
    unawaited(_events.cancel());
    super.dispose();
  }
}
