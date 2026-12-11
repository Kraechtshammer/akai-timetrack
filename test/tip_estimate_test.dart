import 'package:akai_timetrack/data/app_settings.dart';
import 'package:akai_timetrack/data/database.dart';
import 'package:akai_timetrack/domain/tip_estimate.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

TipDay tipDay(String day, int cents) => TipDay(
  id: 'tip-$day',
  day: day,
  poolCents: cents,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
);

void main() {
  // Defaults: lunch 12:00–16:00 (4 h), evening 17:30–23:00 (5.5 h); closed
  // on Monday, lunch and evening open on the other days.
  const settings = AppSettings();
  final tuesday = DateTime(2026, 12, 8);

  group('percent', () {
    test('parses what the user types', () {
      expect(parsePercent('10'), 10);
      expect(parsePercent('12,5'), 12.5);
      expect(parsePercent('12.5 %'), 12.5);
      expect(parsePercent('100'), 100);
    });

    test('rejects zero, too much and anything else', () {
      expect(parsePercent(''), isNull);
      expect(parsePercent('0'), isNull);
      expect(parsePercent('100,5'), isNull);
      expect(parsePercent('-3'), isNull);
      expect(parsePercent('ten'), isNull);
      expect(parsePercent('1,234'), isNull);
    });
  });

  group('open minutes', () {
    test('adds lunch on its own and evening', () {
      expect(openMinutesOn(tuesday, settings), 4 * 60 + 330);
    });

    test('lunch keeps its own end when the evening is open too', () {
      final s = settings.copyWith(
        lunch: const ShiftTimes(12 * 60, 15 * 60),
        lunchBeforeEvening: const ShiftTimes(12 * 60, 14 * 60),
      );
      expect(openMinutesOn(tuesday, s), 3 * 60 + 330);
    });

    test('counts only open shifts', () {
      final eveningOnly = settings.copyWith(
        teamStaffNeeded: StaffNeeds.standard.withOpen(
          DateTime.tuesday,
          TeamShift.lunch,
          false,
        ),
      );
      expect(openMinutesOn(tuesday, eveningOnly), 330);
      expect(openMinutesOn(DateTime(2026, 12, 7), settings), 0); // Monday
    });

    test('an evening ending after midnight', () {
      final late = settings.copyWith(evening: const ShiftTimes(18 * 60, 60));
      expect(openMinutesOn(tuesday, late), 4 * 60 + 7 * 60);
    });
  });

  group('average pool', () {
    test('same weekday with three or more pools', () {
      final history = [
        tipDay('2026-11-17', 10000), // Tue
        tipDay('2026-11-24', 20000), // Tue
        tipDay('2026-12-01', 30000), // Tue
        tipDay('2026-12-02', 90000), // Wed
      ];
      expect(averagePoolFor(tuesday, history, settings), 20000);
    });

    test('adds the days either side when the weekday has fewer', () {
      final history = [
        tipDay('2026-11-24', 20000), // Tue
        tipDay('2026-12-01', 30000), // Tue
        tipDay('2026-12-02', 40000), // Wed
        tipDay('2026-11-28', 90000), // Sat
      ];
      expect(averagePoolFor(tuesday, history, settings), 30000);
    });

    test('widens step by step, across the week end', () {
      final monday = DateTime(2026, 12, 7);
      final history = [
        tipDay('2026-12-01', 30000), // Tue, 1 day away
        tipDay('2026-11-29', 60000), // Sun, 1 day away
        tipDay('2026-11-28', 90000), // Sat, 2 days away
        tipDay('2026-12-03', 10000), // Thu, 3 days away
      ];
      expect(averagePoolFor(monday, history, settings), 60000);
    });

    test('pools of other weekdays are scaled to the open hours', () {
      // Saturday: evening only (5.5 h); Friday and Sunday: 9.5 h.
      final eveningSaturday = settings.copyWith(
        teamStaffNeeded: settings.teamStaffNeeded.withNeeded(
          DateTime.saturday,
          TeamShift.lunch,
          0,
        ),
      );
      final saturday = DateTime(2026, 12, 12);
      final history = [
        tipDay('2026-11-28', 30000), // Sat, as it is
        tipDay('2026-12-04', 38000), // Fri, 9.5 h -> 5.5 h: 22000
        tipDay('2026-11-29', 19000), // Sun, 9.5 h -> 5.5 h: 11000
      ];
      expect(
        averagePoolFor(saturday, history, eveningSaturday),
        (30000 + 22000 + 11000) ~/ 3,
      );
    });

    test('all days when there are fewer than three in all', () {
      final history = [
        tipDay('2026-12-01', 30000), // Tue
        tipDay('2026-11-28', 60000), // Sat
      ];
      expect(averagePoolFor(tuesday, history, settings), 45000);
    });

    test('nothing without history', () {
      expect(averagePoolFor(tuesday, const [], settings), isNull);
    });
  });

  group('estimate', () {
    test('share of the day the user worked', () {
      final estimate = estimateTips(
        percent: 10,
        shifts: [testShift(day: tuesday, actual: '17:30-23:00')],
        tipDays: [tipDay('2026-12-08', 38000)],
        history: const [],
        settings: settings,
      );
      final day = estimate.days.single;
      expect(day.myMinutes, 330);
      expect(day.openMinutes, 570);
      // 10 % × 5.5/9.5 × €380 = €22.
      expect(day.shareCents, 2200);
      expect(estimate.totalCents, 2200);
      expect(estimate.usesAverages, isFalse);
    });

    test('lunch and evening: the whole day', () {
      final estimate = estimateTips(
        percent: 10,
        shifts: [
          testShift(
            day: tuesday,
            type: ShiftType.lunch,
            planned: '12:00-15:30',
            actual: '12:00-16:00',
          ),
          testShift(day: tuesday, actual: '17:30-23:00'),
        ],
        tipDays: [tipDay('2026-12-08', 30000)],
        history: const [],
        settings: settings,
      );
      expect(estimate.days.single.shiftTypes, {
        ShiftType.lunch,
        ShiftType.evening,
      });
      expect(estimate.totalCents, 3000);
    });

    test('never more than the whole day', () {
      final estimate = estimateTips(
        percent: 10,
        shifts: [testShift(day: tuesday, actual: '12:00-23:30')],
        tipDays: [tipDay('2026-12-08', 30000)],
        history: const [],
        settings: settings,
      );
      final day = estimate.days.single;
      expect(day.openMinutes, day.myMinutes);
      expect(day.shareCents, 3000);
    });

    test('a shift on a closed day counts as the whole day', () {
      final monday = DateTime(2026, 12, 7);
      final estimate = estimateTips(
        percent: 10,
        shifts: [testShift(day: monday, actual: '17:30-23:00')],
        tipDays: [tipDay('2026-12-07', 10000)],
        history: const [],
        settings: settings,
      );
      expect(estimate.totalCents, 1000);
    });

    test('planned and missing days use the average', () {
      final wednesday = DateTime(2026, 12, 9);
      final estimate = estimateTips(
        percent: 10,
        shifts: [
          testShift(day: tuesday, actual: '17:30-23:00'),
          testShift(day: wednesday), // planned 17:30–23:00
        ],
        tipDays: const [],
        history: [
          tipDay('2026-11-25', 19000), // Wed
          tipDay('2026-12-02', 19000), // Wed
          tipDay('2026-11-18', 19000), // Wed
          tipDay('2026-12-01', 38000), // Tue, only one: Mon–Wed
        ],
        settings: settings,
      );
      final [tue, wed] = estimate.days;
      expect(tue.poolCents, isNull);
      expect(tue.averageCents, (3 * 19000 + 38000) ~/ 4);
      expect(wed.averageCents, 19000);
      expect(wed.usesAverage, isTrue);
      expect(wed.shareCents, 1100);
      expect(estimate.usesAverages, isTrue);
    });

    test('the pools of the week itself count for the average', () {
      final thursday = DateTime(2026, 12, 10);
      final estimate = estimateTips(
        percent: 10,
        shifts: [testShift(day: thursday, actual: '17:30-23:00')],
        tipDays: [
          tipDay('2026-12-08', 15000), // Tue, 2 days away
          tipDay('2026-12-09', 36000), // Wed
          tipDay('2026-12-11', 20000), // Fri
        ],
        history: const [],
        settings: settings,
      );
      final [thu] = estimate.days;
      expect(thu.averageCents, 23667); // (150 + 360 + 200) / 3 €
      expect(thu.usesAverage, isTrue);
    });

    test('no pool and no history: no share for that day', () {
      final estimate = estimateTips(
        percent: 10,
        shifts: [testShift(day: tuesday, actual: '17:30-23:00')],
        tipDays: const [],
        history: const [],
        settings: settings,
      );
      expect(estimate.days.single.shareCents, isNull);
      expect(estimate.hasShare, isFalse);
      expect(estimate.totalCents, 0);
    });

    test('a pool without a shift of the user adds nothing', () {
      final estimate = estimateTips(
        percent: 10,
        shifts: const [],
        tipDays: [tipDay('2026-12-08', 30000)],
        history: const [],
        settings: settings,
      );
      expect(estimate.days, isEmpty);
    });
  });
}
