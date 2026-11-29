import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/data/database.dart';
import 'package:pelvi_crm/data/database_provider.dart';
import 'package:pelvi_crm/data/sync.dart';
import 'package:pelvi_crm/features/clients/client_format.dart';
import 'package:pelvi_crm/features/clients/client_profile_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('web profile pin and visit meta ignore unrelated settings', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1440, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await db.setPractitionerName('Ada');
    final clientId = await db.insertClient(
      firstName: 'Stewie',
      lastName: 'Brown',
    );
    await db.setClientsPinned([clientId], true);
    final starts = DateTime(2026, 10, 28, 16);
    await db.insertAppointment(clientId: clientId, startsAt: starts);

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(home: ClientProfileScreen(clientId: clientId)),
      ),
    );

    final meta = formatApptHistoryMeta(
      startsAt: starts,
      defaultMinutes: 60,
      practitionerName: 'Ada',
    );
    await _until(tester, () {
      return find.byIcon(Icons.push_pin).evaluate().isNotEmpty &&
          find.text(meta).evaluate().isNotEmpty;
    });

    final before = find.text(meta).evaluate().length;
    await db.setSetting(AppDatabase.themeModeKey, 'dark');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(find.text(meta), findsNWidgets(before));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (ready()) return;
  }
  fail('profile pin or visit meta did not show');
}
