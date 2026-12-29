import 'package:colmeia/features/agent_queries/domain/cache/calendar_bucket_closure.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';

/// Buckets required to satisfy a range filter for one agent load.
final class AgentQueryBucketPlan {
  const AgentQueryBucketPlan({
    required this.allBucketIdsInRange,
    required this.closedBucketIds,
    required this.openBucketIds,
    required this.networkBucketIds,
  });

  /// Only complete past months can use a shared yyyy-MM key. Partial
  /// boundaries always go to SQL, even when that month is already closed.
  factory AgentQueryBucketPlan.calendarMonths({
    required DateTime start,
    required DateTime end,
    required DateTime clock,
    required AgentQueryLoadPolicy policy,
  }) {
    final all = <String>[];
    final closed = <String>[];
    final open = <String>[];
    for (final month in CalendarBucketClosure.monthsInRange(
      start: start,
      end: end,
    )) {
      final id = CalendarBucketClosure.monthBucketId(
        year: month.year,
        month: month.month,
      );
      all.add(id);
      final slice = CalendarBucketClosure.monthSlice(
        month: month,
        start: start,
        end: end,
      );
      if (slice.isFullMonth &&
          CalendarBucketClosure.isCalendarMonthClosed(
            year: month.year,
            month: month.month,
            clock: clock,
          )) {
        closed.add(id);
      } else {
        open.add(id);
      }
    }
    return AgentQueryBucketPlan(
      allBucketIdsInRange: all,
      closedBucketIds: closed,
      openBucketIds: open,
      networkBucketIds: policy == AgentQueryLoadPolicy.forceRefresh
          ? all
          : open,
    );
  }

  final List<String> allBucketIdsInRange;
  final List<String> closedBucketIds;
  final List<String> openBucketIds;

  /// Buckets that must be loaded from the network on this request.
  final List<String> networkBucketIds;
}
