import 'package:flutter_test/flutter_test.dart';
import 'package:daywell/routine_schedule.dart';

void main() {
  group('interval routines', () {
    final routine = {'id': 'wash', 'kind': 'routine', 'payload': {'scheduleMode': 'interval', 'startDate': '2026-12-10', 'intervalDays': 2, 'history': <String>[]}};

    test('is due on each interval day', () {
      expect(routineDueOn(routine, [routine], DateTime(2026, 12, 10)), isTrue);
      expect(routineDueOn(routine, [routine], DateTime(2026, 12, 12)), isTrue);
      expect(routineDueOn(routine, [routine], DateTime(2026, 12, 11)), isFalse);
    });

    test('keeps missed occurrences visible with their status', () {
      final missed = {'id': 'wash', 'kind': 'routine', 'payload': {'scheduleMode': 'interval', 'startDate': '2026-12-10', 'intervalDays': 2, 'history': ['2026-12-12:missed']}};
      expect(routineDueOn(missed, [missed], DateTime(2026, 12, 12)), isTrue);
      expect(routineStatusOn(missed, DateTime(2026, 12, 12)), 'missed');
    });
  });

  test('combines completions from multiple dependencies', () {
    final washA = {'id': 'a', 'kind': 'routine', 'payload': {'history': ['2026-12-10:done', '2026-12-14:done']}};
    final washB = {'id': 'b', 'kind': 'routine', 'payload': {'history': ['2026-12-12:done']}};
    final oil = {'id': 'oil', 'kind': 'routine', 'payload': {'scheduleMode': 'dependency', 'afterCount': 3, 'dependencyIds': ['a', 'b'], 'history': <String>[]}};
    expect(routineDueOn(oil, [washA, washB, oil], DateTime(2026, 12, 14)), isTrue);
    expect(routineDueOn(oil, [washA, washB, oil], DateTime(2026, 12, 12)), isFalse);
  });

  test('does not count missed dependency completions', () {
    final washA = {'id': 'a', 'kind': 'routine', 'payload': {'history': ['2026-12-10:missed']}};
    final washB = {'id': 'b', 'kind': 'routine', 'payload': {'history': ['2026-12-12:done']}};
    final oil = {'id': 'oil', 'kind': 'routine', 'payload': {'scheduleMode': 'dependency', 'afterCount': 2, 'dependencyIds': ['a', 'b'], 'history': <String>[]}};
    expect(routineDueOn(oil, [washA, washB, oil], DateTime(2026, 12, 12)), isFalse);
  });
}
