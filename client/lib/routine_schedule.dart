import 'package:intl/intl.dart';

String routineStatusOn(Map<String, dynamic> item, DateTime day) {
  final history = List<String>.from((item['payload'] as Map)['history'] ?? []);
  final key = DateFormat('yyyy-MM-dd').format(day);
  return history.where((entry) => entry.startsWith('$key:')).firstOrNull?.split(':').last ?? 'pending';
}

bool routineDueOn(Map<String, dynamic> item, Iterable<Map<String, dynamic>> allRoutines, DateTime day) {
  final payload = item['payload'] as Map;
  final dayKey = DateFormat('yyyy-MM-dd').format(day);
  final history = List<String>.from(payload['history'] ?? []);
  if (history.any((entry) => entry.startsWith('$dayKey:'))) return true;
  if (payload['paused'] == true) return false;
  if (payload['scheduleMode'] != 'dependency') {
    final start = _parseLocalDate((payload['startDate'] ?? payload['date'] ?? dayKey).toString());
    final interval = _positiveInt(payload['intervalDays'], 3);
    if (start == null || day.isBefore(DateTime(start.year, start.month, start.day))) return false;
    return DateTime(day.year, day.month, day.day)
        .difference(DateTime(start.year, start.month, start.day))
        .inDays % interval == 0;
  }
  final byId = {for (final routine in allRoutines) routine['id']: routine};
  final completions = <String>[];
  for (final sourceId in List<String>.from(payload['dependencyIds'] ?? [])) {
    final source = byId[sourceId];
    if (source == null) continue;
    final sourceHistory = List<String>.from((source['payload'] as Map)['history'] ?? []);
    completions.addAll(sourceHistory.where((entry) => entry.endsWith(':done')).map((entry) => entry.split(':').first));
  }
  completions.sort();
  final count = _positiveInt(payload['afterCount'], 1);
  for (var index = count - 1; index < completions.length; index += count) {
    if (completions[index] == dayKey) return true;
  }
  return false;
}

int _positiveInt(Object? value, int fallback) {
  final parsed = int.tryParse('$value');
  return parsed == null || parsed < 1 ? fallback : parsed;
}

DateTime? _parseLocalDate(String value) {
  final parts = value.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]), month = int.tryParse(parts[1]), day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  try { return DateTime(year, month, day); } catch (_) { return null; }
}
