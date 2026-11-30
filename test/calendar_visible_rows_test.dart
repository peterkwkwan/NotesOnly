import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/data/database.dart';
import 'package:pelvi_crm/features/calendar/web_calendar_page.dart';

void main() {
  test('visible calendar rows ignore sync metadata and client phone', () {
    final start = DateTime(2026, 6, 1, 9);
    final same = _row(start);
    final synced = _row(
      start,
      syncStatus: RowSyncStatus.synced,
      googleEventId: 'gcal-1',
      phone: '555',
    );
    expect(sameVisibleCalendarRows([same], [synced]), isTrue);

    final moved = _row(start.add(const Duration(hours: 1)));
    expect(sameVisibleCalendarRows([same], [moved]), isFalse);

    final renamed = _row(start, lastName: 'Ng');
    expect(sameVisibleCalendarRows([same], [renamed]), isFalse);
  });
}

({Appointment appointment, Client client}) _row(
  DateTime startsAt, {
  String lastName = 'Chan',
  String? phone,
  RowSyncStatus syncStatus = RowSyncStatus.pending,
  String? googleEventId,
}) {
  final at = DateTime(2026, 1, 1);
  return (
    appointment: Appointment(
      id: 1,
      remoteId: 'appt-1',
      clientId: 7,
      practitionerUid: 'prac',
      startsAt: startsAt,
      endsAt: startsAt.add(const Duration(hours: 1)),
      status: AppointmentStatus.scheduled,
      createdAt: at,
      updatedAt: at,
      syncStatus: syncStatus,
      googleEventId: googleEventId,
    ),
    client: Client(
      id: 7,
      remoteId: 'client-7',
      firstName: 'Ada',
      lastName: lastName,
      phone: phone,
      createdAt: at,
      updatedAt: at,
      syncStatus: syncStatus,
    ),
  );
}
