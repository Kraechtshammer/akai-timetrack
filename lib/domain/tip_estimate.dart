import 'dart:math' as math;

import '../core/time.dart';
import '../data/app_settings.dart';
import '../data/database.dart';
import 'planning.dart';
import 'shift_info.dart';

/// Tip estimate (experimental): a rough guess at the user's tips for a
/// week, from the daily pool. Pure Dart. Rules in docs/02-design.md §4.7.

/// How many weeks before the shown week the pool averages look back.
const tipAverageWeeks = 6;

/// A weekday average needs at least this many pools of that weekday.
const tipWeekdayMinSamples = 2;

/// Parses a percentage as typed: `10`, `12,5`, `12.5`, with or without
/// `%`. Returns null unless it is more than 0 and at most 100.
double? parsePercent(String text) {
  final t = text.replaceAll(RegExp(r'[\s% ]'), '').replaceAll(',', '.');
  if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(t)) return null;
  final value = double.parse(t);
  return value > 0 && value <= 100 ? value : null;
}

/// The restaurant's open minutes on [day]: the length of each shift that
/// is open on that weekday ("Open shifts"), with the "Default shift
/// times". Lunch always counts with the times of a lunch on its own, also
/// when the evening is open too.
int openMinutesOn(DateTime day, AppSettings settings) {
  var sum = 0;
  for (final shift in TeamShift.values) {
    if (!settings.teamStaffNeeded.isOpen(day.weekday, shift)) continue;
    final times = defaultTimes(
      shift == TeamShift.lunch ? ShiftType.lunch : ShiftType.evening,
      settings,
    );
    // A shift that ends after midnight.
    final end = times.end < times.start ? times.end + 24 * 60 : times.end;
    sum += math.max(0, end - times.start);
  }
  return sum;
}

/// The pool used for a day without one: the average of the same weekday
/// in [history] (at least [tipWeekdayMinSamples] pools), else the average
/// of all of [history], else null. [history] should be the pools of the
/// [tipAverageWeeks] weeks before the shown week.
int? averagePoolFor(DateTime day, List<TipDay> history) {
  int? average(Iterable<TipDay> days) => days.isEmpty
      ? null
      : (days.fold(0, (sum, t) => sum + t.poolCents) / days.length).round();
  final sameWeekday = history
      .where((t) => parseDayKey(t.day).weekday == day.weekday)
      .toList();
  if (sameWeekday.length >= tipWeekdayMinSamples) return average(sameWeekday);
  return average(history);
}

/// One workday of the estimate.
class TipEstimateDay {
  const TipEstimateDay({
    required this.day,
    required this.shiftTypes,
    required this.myMinutes,
    required this.openMinutes,
    required this.poolCents,
    required this.averageCents,
    required this.shareCents,
  });

  final DateTime day;
  final Set<ShiftType> shiftTypes;

  /// The user's minutes: recorded, or planned for shifts not recorded.
  final int myMinutes;

  /// The restaurant's open minutes ([openMinutesOn]); never below
  /// [myMinutes], so the user's part of the day is at most all of it.
  final int openMinutes;

  /// The entered pool, or null.
  final int? poolCents;

  /// The average used when there is no pool, or null.
  final int? averageCents;

  /// The estimated share; null without a pool or an average.
  final int? shareCents;

  /// The pool the share is based on.
  int? get usedPoolCents => poolCents ?? averageCents;

  bool get usesAverage => poolCents == null && averageCents != null;
}

/// The estimate for one week.
class TipEstimate {
  const TipEstimate(this.days);

  final List<TipEstimateDay> days;

  int get totalCents => days.fold(0, (sum, d) => sum + (d.shareCents ?? 0));

  /// Whether any day uses an average instead of an entered pool.
  bool get usesAverages => days.any((d) => d.usesAverage);

  /// Whether at least one day has a share.
  bool get hasShare => days.any((d) => d.shareCents != null);
}

/// Estimates the user's tips for a week:
/// `percent × (my minutes / open minutes) × pool` for each day with a
/// shift. [shifts] and [tipDays] are those of the week (all its days, also
/// later ones, so the rest of the week is projected), [history] the pools
/// of the weeks before it.
TipEstimate estimateTips({
  required double percent,
  required List<Shift> shifts,
  required List<TipDay> tipDays,
  required List<TipDay> history,
  required AppSettings settings,
}) {
  final byDay = <String, List<Shift>>{};
  for (final s in shifts) {
    (byDay[s.day] ??= []).add(s);
  }
  final keys = byDay.keys.toList()..sort();
  return TipEstimate([
    for (final key in keys)
      () {
        final day = parseDayKey(key);
        final mine = byDay[key]!.fold(0, (sum, s) => sum + s.expectedMinutes);
        final open = math.max(openMinutesOn(day, settings), mine);
        final pool = tipDays.where((t) => t.day == key).firstOrNull?.poolCents;
        final average = pool == null ? averagePoolFor(day, history) : null;
        final used = pool ?? average;
        return TipEstimateDay(
          day: day,
          shiftTypes: {for (final s in byDay[key]!) s.type},
          myMinutes: mine,
          openMinutes: open,
          poolCents: pool,
          averageCents: average,
          shareCents: used == null || open == 0
              ? null
              : (used * percent / 100 * mine / open).round(),
        );
      }(),
  ]);
}
