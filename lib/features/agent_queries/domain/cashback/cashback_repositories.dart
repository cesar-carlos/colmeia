import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';

class CashbackExecution {
  const CashbackExecution({
    required this.userId,
    required this.agentId,
    this.clientToken,
    this.cancelScope,
    this.bridgeTimeoutMs,
    this.forceRefresh = false,
  });
  final String userId;
  final String agentId;
  final String? clientToken;
  final AgentQueriesCancelScope? cancelScope;
  final int? bridgeTimeoutMs;
  final bool forceRefresh;
}

// Injectable domain port; implementations share the existing transport chain.
// ignore: one_member_abstracts
abstract interface class CashbackSummaryRepository {
  Future<AppResult<CashbackSummary>> load({
    required CashbackExecution execution,
    required CashbackSummaryQuery query,
  });
}

abstract interface class CashbackDetailsRepository {
  Future<AppResult<CashbackPageResult<CashbackCustomer>>> loadCustomers({
    required CashbackExecution execution,
    required CashbackCustomersFilter filter,
  });
  Future<AppResult<CashbackPageResult<CashbackReviewItem>>> loadReviewItems({
    required CashbackExecution execution,
    required CashbackReviewPageFilter filter,
  });
}
