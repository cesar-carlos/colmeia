import 'package:colmeia/features/agent_queries/domain/cache/calendar_bucket_closure.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CalendarBucketClosure', () {
    // Includes both historical DST transitions in America/Sao_Paulo.
    for (final (year, month, first) in [
      (2019, 2, 15),
      (2018, 11, 3),
      (2024, 3, 30),
      (2024, 2, 28),
      (2025, 12, 30),
    ]) {
      test(
        'daysInRange visits each local date once from $year-$month-$first',
        () {
          final days = CalendarBucketClosure.daysInRange(
            start: DateTime(year, month, first, 14),
            end: DateTime(year, month, first + 3, 9),
          );
          expect(days, [
            for (var i = 0; i < 4; i++) DateTime(year, month, first + i),
          ]);
        },
      );
    }

    test('isCalendarDayClosed is true before today', () {
      final clock = DateTime(2026, 6, 2);
      expect(
        CalendarBucketClosure.isCalendarDayClosed(
          day: DateTime(2026, 6),
          clock: clock,
        ),
        isTrue,
      );
    });

    test('isCalendarDayClosed is false for today', () {
      final clock = DateTime(2026, 6, 2, 15);
      expect(
        CalendarBucketClosure.isCalendarDayClosed(
          day: DateTime(2026, 6, 2),
          clock: clock,
        ),
        isFalse,
      );
    });

    test('isCalendarMonthClosed for prior months', () {
      final clock = DateTime(2026, 6, 2);
      expect(
        CalendarBucketClosure.isCalendarMonthClosed(
          year: 2026,
          month: 5,
          clock: clock,
        ),
        isTrue,
      );
      expect(
        CalendarBucketClosure.isCalendarMonthClosed(
          year: 2026,
          month: 6,
          clock: clock,
        ),
        isFalse,
      );
    });

    test('dayBucketId round-trips via parseDayBucketId', () {
      final day = DateTime(2026, 3, 7);
      final id = CalendarBucketClosure.dayBucketId(day);
      expect(CalendarBucketClosure.parseDayBucketId(id), day);
    });
  });
}
