import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/features/agent_queries/domain/agent_sql_rpc_failure_ui_key.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';

enum CashbackAgentStatus {
  available,
  unavailable,
  incompatible,
  permissionDenied,
  waitingConnection,
  failed,
}

class CashbackAgentOutcome {
  const CashbackAgentOutcome({
    required this.agentId,
    this.summary,
    this.failure,
  });
  final String agentId;
  final CashbackSummary? summary;
  final AppFailure? failure;
  CashbackAgentStatus get status {
    if (summary != null) return CashbackAgentStatus.available;
    final key = failure?.context[AgentSqlRpcFailureUiKey.field];
    if (key == 'cashbackResourceUnavailable') {
      return CashbackAgentStatus.unavailable;
    }
    if (key == 'cashbackIncompatibleSchema') {
      return CashbackAgentStatus.incompatible;
    }
    if (failure is AuthorizationFailure ||
        key == AgentSqlRpcFailureUiKey.permissionDenied) {
      return CashbackAgentStatus.permissionDenied;
    }
    if (failure is NetworkFailure || (failure?.isTransient ?? false)) {
      return CashbackAgentStatus.waitingConnection;
    }
    return CashbackAgentStatus.failed;
  }
}

class CashbackConsolidated {
  CashbackConsolidated(Iterable<CashbackAgentOutcome> agents)
    : agents = List.unmodifiable(agents);
  final List<CashbackAgentOutcome> agents;
  bool get complete =>
      agents.isNotEmpty && agents.every((a) => a.summary != null);
  bool get hasData => agents.any((a) => a.summary != null);
  Set<DateTime> get referenceDates => agents
      .where((a) => a.summary != null)
      .map((a) => a.summary!.metadata.referenceDate)
      .toSet();
  bool get hasMixedReferenceDates => referenceDates.length > 1;

  /// Counts are per database, not globally deduplicated people.
  String get customerCountBasis => 'perDatabase';
  List<CashbackSummaryRow> get totals {
    final groups = <String?, List<CashbackSummaryRow>>{};
    for (final agent in agents) {
      for (final row in agent.summary?.rows ?? <CashbackSummaryRow>[]) {
        if (row.grouping != CashbackGrouping.total) continue;
        groups.putIfAbsent(row.category, () => []).add(row);
      }
    }
    return groups.entries
        .map((group) {
          final metrics = <CashbackMetric, num?>{};
          for (final metric in group.value.first.metrics.keys) {
            final values = group.value
                .map((r) => r.metrics[metric])
                .whereType<num>()
                .toList();
            metrics[metric] = values.isEmpty
                ? null
                : metric == CashbackMetric.minDays
                ? values.reduce((a, b) => a < b ? a : b)
                : metric == CashbackMetric.maxDays
                ? values.reduce((a, b) => a > b ? a : b)
                : values.fold<num>(0, (a, b) => a + b);
          }
          return CashbackSummaryRow(
            grouping: CashbackGrouping.total,
            category: group.key,
            metrics: metrics,
          );
        })
        .toList(growable: false);
  }
}
