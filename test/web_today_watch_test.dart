import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/data/database.dart';
import 'package:pelvi_crm/data/database_provider.dart';
import 'package:pelvi_crm/data/sync.dart';
import 'package:pelvi_crm/features/today/web_today_dashboard.dart';

Future<void> _until(bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for stream');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<void> _untilFound(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (finder.evaluate().isEmpty) {
    if (DateTime.now().isAfter(deadline)) break;
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('minutes watch ignores unrelated settings when uid is set', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final events = <int>[];
    final sub = db.watchDefaultAppointmentMinutes(uid: 'prac').listen(events.add);
    addTearDown(sub.cancel);

    await _until(() => events.isNotEmpty);
    expect(events, [60]);

    await db.setClinicName('Other Clinic');
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(events, [60]);

    await db.setDefaultAppointmentMinutes(90, uid: 'prac');
    await _until(() => events.last == 90);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(events.where((e) => e == 60).toList(), [60]);
    expect(events.last, 90);
  });

  test('practitioner name watch ignores unrelated settings when uid is set',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final events = <String?>[];
    final sub = db.watchPractitionerName(uid: 'prac').listen(events.add);
    addTearDown(sub.cancel);

    await _until(() => events.isNotEmpty);
    final before = events.length;

    await db.setClinicName('Other Clinic');
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(events.length, before);

    await db.setPractitionerName('Ada', uid: 'prac');
    await _until(() => events.last == 'Ada');
    expect(events.last, 'Ada');
  });

  test('open SOAP drafts stay blank-only and skip filled-note writes', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(firstName: 'Ada', lastName: 'Lovelace');
    final day = DateTime(2026, 11, 29, 9);
    final blankAppt = await db.insertAppointment(
      clientId: clientId,
      startsAt: day,
    );
    final filledAppt = await db.insertAppointment(
      clientId: clientId,
      startsAt: day.add(const Duration(hours: 3)),
    );
    final blank = await db.getOrCreateNoteForAppointment(
      appointmentId: blankAppt,
      clientId: clientId,
      noteDate: day,
    );
    final filled = await db.getOrCreateNoteForAppointment(
      appointmentId: filledAppt,
      clientId: clientId,
      noteDate: day.add(const Duration(hours: 3)),
    );
    await db.updateNoteSoap(
      id: blank.id,
      subjective: '\n',
      objective: ' \t',
      assessment: '',
      plan: '  ',
    );
    await db.updateNoteSoap(
      id: filled.id,
      subjective: 'Sore hip',
      objective: '',
      assessment: '',
      plan: '',
    );

    final events = <List<int>>[];
    final sub = db.watchOpenSoapDrafts().listen((rows) {
      events.add([for (final row in rows) row.note.id]);
    });
    addTearDown(sub.cancel);

    await _until(() => events.isNotEmpty);
    expect(events.last, [blank.id]);

    final n = events.length;
    await db.updateNoteSoap(
      id: filled.id,
      subjective: 'Sore hip, worse on stairs',
      objective: 'ROM limited',
      assessment: 'Irritable',
      plan: 'Load slowly',
    );
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(events.length, n);
    expect(events.last, [blank.id]);
  });

  testWidgets('web Today keeps both visits after one status change', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final now = DateTime.now();
    final nine = DateTime(now.year, now.month, now.day, 9);
    final eleven = DateTime(now.year, now.month, now.day, 11);
    final ada = await db.insertClient(firstName: 'Ada', lastName: 'Lovelace');
    final grace = await db.insertClient(firstName: 'Grace', lastName: 'Hopper');
    final adaAppt = await db.insertAppointment(clientId: ada, startsAt: nine);
    await db.insertAppointment(clientId: grace, startsAt: eleven);

    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: const MaterialApp(home: WebTodayDashboard()),
      ),
    );
    await _untilFound(tester, find.text('Ada Lovelace'));
    await _untilFound(tester, find.text('Grace Hopper'));

    expect(find.text('Your agenda'), findsOneWidget);
    expect(find.text('Edit appointment'), findsNWidgets(2));
    expect(find.text('Start SOAP note'), findsNWidgets(2));
    expect(find.text('Scheduled - 60 min'), findsNWidgets(2));
    expect(find.text('09:00'), findsWidgets);
    expect(find.text('Nothing booked after today.'), findsOneWidget);
    expect(find.text('Add appointment'), findsOneWidget);

    await db.updateAppointment(
      id: adaAppt,
      startsAt: nine,
      status: AppointmentStatus.completed,
    );
    await _untilFound(tester, find.text('Completed - 60 min'));

    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('Grace Hopper'), findsOneWidget);
    expect(find.text('Scheduled - 60 min'), findsOneWidget);
    expect(find.text('Start SOAP note'), findsNWidgets(2));
    expect(find.text('Edit appointment'), findsNWidgets(2));
  });
}
