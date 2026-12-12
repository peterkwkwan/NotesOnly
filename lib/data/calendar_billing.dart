import 'appointment_overlap.dart';
import 'database.dart';
import 'visit_reason_prices.dart';

/// One priced appointment used for calendar billed / projected totals.
class BillableAppointment {
  const BillableAppointment({
    required this.startsAt,
    required this.amount,
    required this.status,
  });

  final DateTime startsAt;
  final int amount;
  final AppointmentStatus status;
}

/// Month billed + projected revenue from visit-reason prices.
class MonthBillingTotals {
  const MonthBillingTotals({
    required this.billed,
    required this.bookedMonth,
    required this.projected,
    required this.avgRevenuePerDay,
    required this.daysElapsed,
    required this.remainingDays,
  });

  /// Past/completed priced appointments in the month.
  final int billed;

  /// All priced non-cancelled appointments in the month (past + future).
  final int bookedMonth;

  /// [bookedMonth] + revenue run-rate × remaining days.
  final int projected;

  final double avgRevenuePerDay;
  final int daysElapsed;
  final int remainingDays;
}

/// Resolve price for one appointment, or null when not billable.
///
/// Skips cancelled and no-show. Duration is snapped onto the pricing ladder.
int? appointmentBillableAmount(
  Appointment appointment,
  VisitReasonCatalog catalog, {
  required int defaultMinutes,
}) {
  if (appointment.status == AppointmentStatus.cancelled ||
      appointment.status == AppointmentStatus.noShow) {
    return null;
  }
  final reason = appointment.visitReason?.trim() ?? '';
  if (reason.isEmpty) return null;
  final end = appointmentEffectiveEnd(
    appointment.startsAt,
    appointment.endsAt,
    defaultMinutes,
  );
  final rawMins = end.difference(appointment.startsAt).inMinutes;
  final minutes = AppDatabase.snapAppointmentDuration(
    rawMins > 0 ? rawMins : defaultMinutes,
  );
  return resolveVisitReasonPrice(
    catalog,
    reason: reason,
    minutes: minutes,
    practitionerUid: appointment.practitionerUid,
  );
}

/// True when this appointment counts toward "billed this month".
///
/// No payment field exists: completed status, or start already in the past.
bool isAppointmentBilled(BillableAppointment appt, DateTime now) {
  if (appt.status == AppointmentStatus.completed) return true;
  return !appt.startsAt.isAfter(now);
}

/// Build priced rows for [month] (local calendar month of [month]).
List<BillableAppointment> billableAppointmentsInMonth({
  required Iterable<Appointment> appointments,
  required VisitReasonCatalog catalog,
  required DateTime month,
  required int defaultMinutes,
}) {
  final start = DateTime(month.year, month.month);
  final end = DateTime(month.year, month.month + 1);
  final out = <BillableAppointment>[];
  for (final appt in appointments) {
    if (appt.startsAt.isBefore(start) || !appt.startsAt.isBefore(end)) {
      continue;
    }
    final amount = appointmentBillableAmount(
      appt,
      catalog,
      defaultMinutes: defaultMinutes,
    );
    if (amount == null) continue;
    out.add(
      BillableAppointment(
        startsAt: appt.startsAt,
        amount: amount,
        status: appt.status,
      ),
    );
  }
  return out;
}

/// Practitioner payout share of a billable amount (`percent` 0–100).
///
/// Unset callers should pass 100. Uses the same `.round()` style as projected.
int applyPractitionerPayout(int billableAmount, int payoutPercent) {
  final p = payoutPercent < 0 ? 0 : (payoutPercent > 100 ? 100 : payoutPercent);
  if (p >= 100) return billableAmount;
  if (p <= 0) return 0;
  return (billableAmount * p / 100).round();
}

/// Count Mon–Fri from [from] through [to] inclusive (date-only).
int _countWeekdaysInclusive(DateTime from, DateTime to) {
  var day = DateTime(from.year, from.month, from.day);
  final end = DateTime(to.year, to.month, to.day);
  if (end.isBefore(day)) return 0;
  var n = 0;
  while (!day.isAfter(end)) {
    if (day.weekday <= DateTime.friday) n++;
    day = day.add(const Duration(days: 1));
  }
  return n;
}

/// Revenue run-rate projection for the visible billing month.
///
/// - **billed**: sum of prices for billable appointments that are completed
///   or whose start is ≤ [now].
/// - **bookedMonth**: sum of prices for every billable appointment in the month.
/// - **projected**: `bookedMonth + avgRevenuePerDay × remainingDays`, where
///   `avgRevenuePerDay = billed / daysElapsed`. Day counts are **weekdays only**
///   (Mon–Fri): `daysElapsed` is weekdays from month start through [now]
///   (through the Friday before [now] when [now] is Sat/Sun); `remainingDays`
///   is weekdays strictly after [now] through month end. Future month →
///   elapsed 0 / all month weekdays remaining; past month → all weekdays
///   elapsed / 0 remaining.
///
/// [payoutPercent] scales billed / booked / projected after those sums
/// (same % for projected). Default 100 = full billable.
MonthBillingTotals computeMonthBillingTotals({
  required List<BillableAppointment> billables,
  required DateTime month,
  required DateTime now,
  int payoutPercent = 100,
}) {
  final monthStart = DateTime(month.year, month.month);
  final monthEnd = DateTime(month.year, month.month + 1);
  final lastDay = DateTime(month.year, month.month + 1, 0);

  var billed = 0;
  var bookedMonth = 0;
  for (final row in billables) {
    bookedMonth += row.amount;
    if (isAppointmentBilled(row, now)) billed += row.amount;
  }

  final int daysElapsed;
  final int remainingDays;
  if (now.isBefore(monthStart)) {
    daysElapsed = 0;
    remainingDays = _countWeekdaysInclusive(monthStart, lastDay);
  } else if (!now.isBefore(monthEnd)) {
    daysElapsed = _countWeekdaysInclusive(monthStart, lastDay);
    remainingDays = 0;
  } else {
    final today = DateTime(now.year, now.month, now.day);
    // Weekend: elapsed weekdays stop at the Friday before today.
    final elapsedThrough = today.weekday == DateTime.saturday
        ? today.subtract(const Duration(days: 1))
        : today.weekday == DateTime.sunday
            ? today.subtract(const Duration(days: 2))
            : today;
    daysElapsed = _countWeekdaysInclusive(monthStart, elapsedThrough);
    remainingDays = _countWeekdaysInclusive(
      today.add(const Duration(days: 1)),
      lastDay,
    );
  }
  final avg = daysElapsed == 0 ? 0.0 : billed / daysElapsed;
  final projected = bookedMonth + (avg * remainingDays).round();

  return MonthBillingTotals(
    billed: applyPractitionerPayout(billed, payoutPercent),
    bookedMonth: applyPractitionerPayout(bookedMonth, payoutPercent),
    projected: applyPractitionerPayout(projected, payoutPercent),
    avgRevenuePerDay: avg,
    daysElapsed: daysElapsed,
    remainingDays: remainingDays,
  );
}

/// Sum of billed amounts per local calendar day for the visible columns.
Map<DateTime, int> dailyBilledTotals({
  required List<BillableAppointment> billables,
  required DateTime now,
  int payoutPercent = 100,
}) {
  final out = <DateTime, int>{};
  for (final row in billables) {
    if (!isAppointmentBilled(row, now)) continue;
    final day = DateTime(
      row.startsAt.year,
      row.startsAt.month,
      row.startsAt.day,
    );
    out[day] = (out[day] ?? 0) + row.amount;
  }
  if (payoutPercent == 100) return out;
  return {
    for (final e in out.entries)
      e.key: applyPractitionerPayout(e.value, payoutPercent),
  };
}

/// Figma-style money label: `HK$3,050` for HKD, else `USD 3,050`.
String formatBillableMoney(String currency, int amount) {
  final digits = _withThousands(amount);
  final code = currency.trim().toUpperCase();
  if (code == 'HKD' || code.isEmpty) return 'HK\$$digits';
  return '$code $digits';
}

/// Daily cell: `0` or `$3,050` (currency symbol stripped to `$` like Figma).
String formatDailyBilledCell(int amount) {
  if (amount <= 0) return '0';
  return '\$${_withThousands(amount)}';
}

String _withThousands(int amount) {
  final s = amount.abs().toString();
  final buf = StringBuffer();
  if (amount < 0) buf.write('-');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return buf.toString();
}
