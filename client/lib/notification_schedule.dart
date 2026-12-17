int stableNotificationBaseId(String itemId) {
  var hash = 0;
  for (final unit in itemId.codeUnits) {
    hash = (hash * 31 + unit) % 2147483000;
  }
  return hash == 0 ? 1 : hash;
}

List<DateTime> upcomingWeeklyOccurrences({
  required DateTime now,
  required DateTime startDate,
  required int weekday,
  required int hour,
  required int minute,
  int count = 26,
}) {
  final today = DateTime(now.year, now.month, now.day);
  final firstDay = DateTime(startDate.year, startDate.month, startDate.day);
  final baseDay = firstDay.isAfter(today) ? firstDay : today;
  var next = DateTime(baseDay.year, baseDay.month, baseDay.day, hour, minute);
  next = next.add(Duration(days: (weekday - next.weekday + 7) % 7));
  if (!next.isAfter(now)) next = next.add(const Duration(days: 7));
  return List<DateTime>.generate(
    count,
    (index) => next.add(Duration(days: index * 7)),
  );
}
