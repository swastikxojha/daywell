import 'package:flutter_test/flutter_test.dart';
import 'package:daywell/notification_schedule.dart';

void main() {
  test('notification ids are stable and remain within Windows id limits', () {
    final first = stableNotificationBaseId('routine:hair-oil');
    expect(stableNotificationBaseId('routine:hair-oil'), first);
    expect(first, greaterThan(0));
    expect(first + 182, lessThan(2147483647));
  });

  test('weekly reminders advance from today when the start date is stale', () {
    final dates = upcomingWeeklyOccurrences(
      now: DateTime(2026, 12, 18, 8),
      startDate: DateTime(2026, 10, 1),
      weekday: DateTime.friday,
      hour: 10,
      minute: 0,
      count: 3,
    );
    expect(dates, [
      DateTime(2026, 12, 18, 10),
      DateTime(2026, 12, 25, 10),
      DateTime(2027, 1, 1, 10),
    ]);
  });

  test('weekly reminders respect a future start date', () {
    final dates = upcomingWeeklyOccurrences(
      now: DateTime(2026, 12, 18, 8),
      startDate: DateTime(2027, 1, 4),
      weekday: DateTime.monday,
      hour: 9,
      minute: 30,
      count: 1,
    );
    expect(dates.single, DateTime(2027, 1, 4, 9, 30));
  });
}
