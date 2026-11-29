import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/data/database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('calendar setting watches ignore unrelated writes', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final minutes = <int>[];
    final hours = <(String, String)>[];
    final names = <String?>[];
    final zones = <String>[];
    final subs = [
      db.watchDefaultAppointmentMinutes().listen(minutes.add),
      db.watchClinicHours().listen(hours.add),
      db.watchPractitionerName().listen(names.add),
      db.watchTimezone().listen(zones.add),
    ];
    addTearDown(() async {
      for (final sub in subs) {
        await sub.cancel();
      }
    });

    await _until(
      () =>
          minutes.isNotEmpty &&
          hours.isNotEmpty &&
          names.isNotEmpty &&
          zones.isNotEmpty,
    );
    await _settle();
    expect(minutes.last, 60);
    expect(hours.last, ('09:00', '18:00'));
    expect(names.last, isNull);
    expect(zones.last, 'Asia/Hong_Kong');
    final baseline = (
      minutes.length,
      hours.length,
      names.length,
      zones.length,
    );

    await db.setSetting(AppDatabase.themeModeKey, 'dark');
    await _settle();
    expect((minutes.length, hours.length, names.length, zones.length), baseline);

    await db.setDefaultAppointmentMinutes(90);
    await _until(() => minutes.last == 90);
    await _settle();
    expect(hours.length, baseline.$2);
    expect(names.length, baseline.$3);
    expect(zones.length, baseline.$4);

    await db.setSetting(AppDatabase.syncBoundUidKey, 'prac-1');
    await db.setSetting(
      AppDatabase.defaultAppointmentMinutesKeyFor('prac-1'),
      '45',
    );
    await _until(() => minutes.last == 45);

    await db.setClinicHoursStart('08:00');
    await _until(() => hours.last == ('08:00', '18:00'));

    await db.setPractitionerName('Ada');
    await _until(() => names.last == 'Ada');

    await db.setTimezone('Asia/Tokyo');
    await _until(() => zones.last == 'Asia/Tokyo');
  });
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 200));

Future<void> _until(bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!ready()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for settings watch');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
