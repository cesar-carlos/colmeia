import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/client_agents/domain/entities/client_agent.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_query.dart';
import 'package:colmeia/features/client_agents/domain/entities/paginated_result.dart';
import 'package:colmeia/features/client_agents/domain/repositories/client_approved_agents_repository.dart';
import 'package:result_dart/result_dart.dart';

/// Loads the unfiltered catalog. Only the management list can display a
/// truncated result. Query plans need a complete set of distinct agents.
Future<AppResult<PaginatedResult<ClientAgent>>> loadApprovedAgentPages({
  required ClientApprovedAgentsRepository repository,
  required String userId,
  required PaginatedQuery query,
  required bool includeOnlineStatus,
  bool refresh = false,
  bool allowTruncated = false,
  int maxPages = 400,
}) async {
  final agents = <String, ClientAgent>{};
  var pageSize = query.pageSize;
  var lastPage = query.page;
  int? total;
  var stale = false;
  var complete = false;

  for (var i = 0; i < maxPages; i++) {
    lastPage = query.page + i;
    final result = await repository.loadApprovedAgents(
      userId: userId,
      query: query.copyWith(page: lastPage, pageSize: pageSize),
      includeOnlineStatus: includeOnlineStatus,
      refresh: refresh && i == 0,
    );
    final page = result.getOrNull();
    if (page == null) return Failure(result.exceptionOrNull()!);
    stale = stale || page.isStaleCache;
    if (page.page != lastPage || page.total < 0) break;
    // Keep the initial effective size stable even if the last page only
    // reports its item count as pageSize.
    if (i == 0 && page.pageSize > 0) pageSize = page.pageSize;
    if (page.total > 0) {
      if (total != null && total != page.total) break;
      total = page.total;
    }
    final previousCount = agents.length;
    var invalidId = false;
    for (final agent in page.items) {
      final id = agent.agentId.trim();
      if (id.isEmpty) {
        invalidId = true;
        continue;
      }
      agents[id] = agent;
    }
    if (invalidId || page.isResultTruncated) break;
    if (page.items.isEmpty) {
      complete = total == null;
      break;
    }
    if (agents.length == previousCount || page.pageSize <= 0) break;

    // A server-side page cap or overlap can produce a short page even
    // when there are still agents to fetch.
    if (total != null && agents.length >= total) {
      complete = agents.length == total;
      break;
    }
    if (total == null && page.items.length < page.pageSize) {
      complete = true;
      break;
    }
  }

  if (!complete && !allowTruncated) {
    return Failure(
      UnknownFailure(
        message: 'Incomplete approved agent catalog',
        userMessage: 'Não foi possível carregar todos os agentes aprovados. Tente novamente.',
        context: {
          'operation': 'loadApprovedAgentPages',
          'reason': 'incomplete_approved_agents',
          'page': lastPage,
          'loadedCount': agents.length,
          'total': total,
        },
      ),
    );
  }
  return Success(
    PaginatedResult(
      items: agents.values.toList(growable: false),
      count: agents.length,
      total: total ?? agents.length,
      page: query.page,
      pageSize: pageSize,
      isStaleCache: stale,
      isResultTruncated: !complete,
    ),
  );
}
