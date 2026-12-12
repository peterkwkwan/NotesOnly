import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/data/calendar_billing.dart';
import 'package:pelvi_crm/data/database.dart';
import 'package:pelvi_crm/data/visit_reason_prices.dart';

void main() {
  final catalog = VisitReasonCatalog(
    currency: 'HKD',
    reasons: [
      VisitReasonTemplate(
        id: 'msk',
        name: 'Physio-MSK',
        prices: const {30: 1400, 60: 1900},
        overrides: {
          'senior': {60: 2100},
        },
      ),
    ],
  );

  Appointment appt({
    required DateTime startsAt,
    int minutes = 60,
    String reason = 'Physio-MSK',
    String uid = '',
    AppointmentStatus status = AppointmentStatus.scheduled,
  }) {
    return Appointment(
      id: 1,
      remoteId: '',
      clientId: 1,
      practitionerUid: uid,
      startsAt: startsAt,
      endsAt: startsAt.add(Duration(minutes: minutes)),
      status: status,
      notes: null,
      visitReason: reason,
      createdAt: startsAt,
      updatedAt: startsAt,
      syncStatus: RowSyncStatus.synced,
      deletedAt: null,
      googleEventId: null,
    );
  }

  test('skips cancelled, no-show, and unresolved reasons', () {
    final day = DateTime(2026, 11, 6, 10);
    expect(
      appointmentBillableAmount(
        appt(startsAt: day, status: AppointmentStatus.cancelled),
        catalog,
        defaultMinutes: 60,
      ),
      isNull,
    );
    expect(
      appointmentBillableAmount(
        appt(startsAt: day, status: AppointmentStatus.noShow),
        catalog,
        defaultMinutes: 60,
      ),
      isNull,
    );
    expect(
      appointmentBillableAmount(
        appt(startsAt: day, reason: 'Unknown'),
        catalog,
        defaultMinutes: 60,
      ),
      isNull,
    );
  });

  test('uses practitioner override and snaps duration', () {
    final day = DateTime(2026, 11, 6, 10);
    expect(
      appointmentBillableAmount(
        appt(startsAt: day, uid: 'senior'),
        catalog,
        defaultMinutes: 60,
      ),
      2100,
    );
    expect(
      appointmentBillableAmount(
        appt(startsAt: day, minutes: 55),
        catalog,
        defaultMinutes: 60,
      ),
      1900,
    );
  });

  test('projected = booked month + billed/day × remaining days', () {
    final month = DateTime(2026, 11);
    // Nov 12 "today": 2 past @1900, 1 future @1400
    final now = DateTime(2026, 11, 12, 15);
    final billables = [
      BillableAppointment(
        startsAt: DateTime(2026, 11, 3, 10),
        amount: 1900,
        status: AppointmentStatus.scheduled,
      ),
      BillableAppointment(
        startsAt: DateTime(2026, 11, 6, 14),
        amount: 1900,
        status: AppointmentStatus.completed,
      ),
      BillableAppointment(
        startsAt: DateTime(2026, 11, 20, 10),
        amount: 1400,
        status: AppointmentStatus.scheduled,
      ),
    ];
    final totals = computeMonthBillingTotals(
      billables: billables,
      month: month,
      now: now,
    );
    expect(totals.billed, 3800);
    expect(totals.bookedMonth, 5200);
    expect(totals.daysElapsed, 12);
    expect(totals.remainingDays, 18);
    // avg = 3800/12; projected = 5200 + round(3800/12*18)
    expect(totals.projected, 5200 + (3800 / 12 * 18).round());
  });

  test('past month has no run-rate remainder', () {
    final totals = computeMonthBillingTotals(
      billables: [
        BillableAppointment(
          startsAt: DateTime(2026, 10, 5, 10),
          amount: 1900,
          status: AppointmentStatus.scheduled,
        ),
      ],
      month: DateTime(2026, 10),
      now: DateTime(2026, 11, 12),
    );
    expect(totals.billed, 1900);
    expect(totals.bookedMonth, 1900);
    expect(totals.remainingDays, 0);
    expect(totals.projected, 1900);
  });

  test('formats money like Figma', () {
    expect(formatBillableMoney('HKD', 3050), 'HK\$3,050');
    expect(formatDailyBilledCell(0), '0');
    expect(formatDailyBilledCell(3050), '\$3,050');
  });

  test('payout percent scales billed and projected the same way', () {
    final month = DateTime(2026, 11);
    final now = DateTime(2026, 11, 12, 15);
    final billables = [
      BillableAppointment(
        startsAt: DateTime(2026, 11, 3, 10),
        amount: 1900,
        status: AppointmentStatus.scheduled,
      ),
      BillableAppointment(
        startsAt: DateTime(2026, 11, 6, 14),
        amount: 1900,
        status: AppointmentStatus.completed,
      ),
      BillableAppointment(
        startsAt: DateTime(2026, 11, 20, 10),
        amount: 1400,
        status: AppointmentStatus.scheduled,
      ),
    ];
    final full = computeMonthBillingTotals(
      billables: billables,
      month: month,
      now: now,
    );
    final half = computeMonthBillingTotals(
      billables: billables,
      month: month,
      now: now,
      payoutPercent: 50,
    );
    expect(applyPractitionerPayout(3800, 50), 1900);
    expect(half.billed, applyPractitionerPayout(full.billed, 50));
    expect(half.projected, applyPractitionerPayout(full.projected, 50));
    expect(half.bookedMonth, applyPractitionerPayout(full.bookedMonth, 50));

    final daily = dailyBilledTotals(
      billables: billables,
      now: now,
      payoutPercent: 60,
    );
    expect(daily[DateTime(2026, 11, 3)], applyPractitionerPayout(1900, 60));
  });

  test('unset payout defaults stay full billable', () {
    expect(AppDatabase.parsePractitionerPayoutPercent(null), 100);
    expect(AppDatabase.parsePractitionerPayoutPercent(''), 100);
    expect(AppDatabase.parsePractitionerPayoutPercent('  '), 100);
    expect(AppDatabase.parsePractitionerPayoutPercent('70'), 70);
    expect(AppDatabase.parsePractitionerPayoutPercent('101'), 100);
    expect(AppDatabase.parsePractitionerPayoutPercent('-1'), 0);
  });
}
