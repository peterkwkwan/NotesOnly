import 'dart:async';

import 'package:drift/drift.dart' show Migrator;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/app.dart';
import 'package:pelvi_crm/data/appointment_overlap.dart';
import 'package:pelvi_crm/data/backup.dart';
import 'package:pelvi_crm/data/database.dart';
import 'package:pelvi_crm/data/database_provider.dart';
import 'package:pelvi_crm/data/online.dart';
import 'package:pelvi_crm/data/org.dart';
import 'package:pelvi_crm/data/sync.dart';
import 'package:pelvi_crm/data/remote_id.dart';
import 'package:pelvi_crm/features/appointments/appointment_agenda_row.dart';
import 'package:pelvi_crm/features/appointments/appointment_form_screen.dart';
import 'package:pelvi_crm/features/calendar/calendar_screen.dart';
import 'package:pelvi_crm/features/clients/client_format.dart';
import 'package:pelvi_crm/features/clients/phone_field.dart';
import 'package:pelvi_crm/features/clients/client_profile_screen.dart';
import 'package:pelvi_crm/features/clients/clients_screen.dart';
import 'package:pelvi_crm/features/notes/note_editor_screen.dart';
import 'package:pelvi_crm/features/notes/note_format.dart';
import 'package:pelvi_crm/features/notes/soap_dictation.dart';
import 'package:pelvi_crm/features/notes/soap_templates.dart';
import 'package:pelvi_crm/features/notes/web_soap_templates_library.dart';
import 'package:pelvi_crm/features/templates/template_body.dart';
import 'package:pelvi_crm/features/templates/web_template_builder.dart';
import 'package:pelvi_crm/features/notifications/notifications_sheet.dart';
import 'package:pelvi_crm/theme/theme.dart';
import 'package:pelvi_crm/widgets/show_snack.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('mobile snack floats at bottom above nav', (tester) async {
    const message = 'Overlapping appointment: Peter Kwan at 15:00';
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              appBar: AppBar(title: const Text('New appointment')),
              body: Center(
                child: TextButton(
                  onPressed: () => showPelviSnackBar(context, message),
                  child: const Text('Show'),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    final snack = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snack.behavior, SnackBarBehavior.floating);
    final margin = snack.margin! as EdgeInsets;
    expect(margin.top, 0);
    expect(margin.bottom, 12);
    expect(margin.left, 16);
    expect(margin.right, 16);
    expect(find.text(message), findsOneWidget);
  });

  testWidgets('desktop snack is dark bottom toast with dismiss', (tester) async {
    const message = 'Draft saved.';
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showPelviSnackBar(context, message),
                  child: const Text('Show'),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    final snack = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(snack.backgroundColor, const Color(0xFF2A2430));
    expect(snack.behavior, SnackBarBehavior.floating);
    final margin = snack.margin! as EdgeInsets;
    expect(margin.bottom, 28);
    expect(margin.top, 0);
    expect(find.text(message), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);
    expect(find.byIcon(Icons.sync), findsOneWidget);
  });

  test('LWW remote wins when updatedAt >= local', () {
    final older = DateTime.utc(2026, 1, 1);
    final newer = DateTime.utc(2026, 1, 2);
    expect(remoteWinsLww(older, newer), isTrue);
    expect(remoteWinsLww(newer, older), isFalse);
    expect(remoteWinsLww(newer, newer), isTrue);
  });

  test('defer remote while local appointment write is pending/error', () {
    expect(deferRemoteWhileLocalPending(RowSyncStatus.synced.index), isFalse);
    expect(deferRemoteWhileLocalPending(RowSyncStatus.pending.index), isTrue);
    expect(deferRemoteWhileLocalPending(RowSyncStatus.error.index), isTrue);
  });

  test('legacy pull cursor includes equal updatedAt; document id resumes after it', () {
    final t = DateTime.utc(2026, 11, 11);
    final legacy = syncPullBound(SyncPullCursor.decode(t.toIso8601String()));
    expect(legacy.notBefore, t);
    expect(legacy.afterId, isNull);

    final saved = SyncPullCursor(t, 'client-200').encode();
    final tied = syncPullBound(SyncPullCursor.decode(saved));
    expect(tied.notBefore, t);
    expect(tied.afterId, 'client-200');
    expect(syncPullBound(null).notBefore, isNull);
    expect(syncPullBound(SyncPullCursor.decode('')).notBefore, isNull);
  });

  test('equal updatedAt pages through 501 rows and does not repeat', () {
    final t = DateTime.utc(2026, 11, 11);
    final ids = [
      for (var i = 0; i < 501; i++) 'c${i.toString().padLeft(4, '0')}',
    ];
    // One-page pull parked the cursor on the shared import timestamp.
    SyncPullCursor? cursor = SyncPullCursor(t);
    final seen = <String>[];
    for (var guard = 0; guard < 10; guard++) {
      final page = [
        for (final id in ids)
          if (syncPullCursorBefore(cursor!, t, id)) id,
      ].take(syncPullPageSize).toList();
      if (page.isEmpty) break;
      final last = page.last;
      if (!syncPullCursorBefore(cursor!, t, last)) break;
      seen.addAll(page);
      cursor = SyncPullCursor(t, last);
      if (page.length < syncPullPageSize) break;
    }
    expect(seen, ids);
    expect(SyncPullCursor.decode(cursor!.encode())!.docId, ids.last);
    final again = [
      for (final id in ids)
        if (syncPullCursorBefore(cursor!, t, id)) id,
    ];
    expect(again, isEmpty);
    expect(
      syncPullCursorBefore(cursor!, t.add(const Duration(seconds: 1)), 'a'),
      isTrue,
    );
  });

  test('non-advancing page clears cursor once then pages from start', () {
    final t = DateTime.utc(2026, 11, 11);
    final ids = [
      for (var i = 0; i < 50; i++) 'c${i.toString().padLeft(4, '0')}',
    ];
    // Stuck resume: query keeps returning the same last id.
    SyncPullCursor? cursor = SyncPullCursor(t, ids.last);
    var unstuckOnce = false;
    final seen = <String>{};
    for (var guard = 0; guard < 5; guard++) {
      final List<String> page;
      if (cursor == null) {
        page = [
          for (final id in ids)
            if (!seen.contains(id)) id,
        ].take(syncPullPageSize).toList();
      } else {
        page = [cursor.docId!];
      }
      if (page.isEmpty) break;
      final last = page.last;
      if (cursor != null && !syncPullCursorBefore(cursor, t, last)) {
        if (!unstuckOnce) {
          unstuckOnce = true;
          cursor = null;
          continue;
        }
        break;
      }
      seen.addAll(page);
      cursor = SyncPullCursor(t, last);
      if (page.length < syncPullPageSize) break;
    }
    expect(unstuckOnce, isTrue);
    expect(seen, ids.toSet());
    expect(AppDatabase.clientsCursorResetV1Key, 'sync_clients_cursor_reset_v1');
    expect(syncPullMarker, 'notesonly_sync_pull_v2');
  });

  test('document-id pages cover every client when updatedAt ties', () {
    final ids = [
      for (var i = 0; i < 501; i++) 'c${i.toString().padLeft(4, '0')}',
    ];
    String? after;
    final seen = <String>[];
    for (var guard = 0; guard < 10; guard++) {
      final page = [
        for (final id in ids)
          if (after == null || id.compareTo(after!) > 0) id,
      ].take(syncPullPageSize).toList();
      if (page.isEmpty) break;
      seen.addAll(page);
      after = page.last;
      if (page.length < syncPullPageSize) break;
    }
    expect(seen, ids);
  });

  test('transient sync failures include timeout and unavailable', () {
    expect(isTransientSyncFailure(TimeoutException('sync')), isTrue);
    expect(isTransientSyncFailure(Exception('UNAVAILABLE')), isTrue);
    expect(isTransientSyncFailure(Exception('permission-denied')), isFalse);
  });

  test('deviceLooksOnline returns a bool without throwing', () async {
    // Environment may be online or offline; just assert the probe is safe.
    final online = await deviceLooksOnline(
      timeout: const Duration(milliseconds: 500),
    );
    expect(online, isA<bool>());
  });

  test('newRemoteId is UUID-shaped and unique', () {
    final a = newRemoteId();
    final b = newRemoteId();
    expect(a, matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    expect(a, isNot(b));
  });

  test('insertClient assigns remoteId and pending sync', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();
    final id = await db.insertClient(firstName: 'Ada', lastName: 'Lovelace');
    final client = await db.getClient(id);
    expect(client, isNotNull);
    expect(client!.remoteId, isNotEmpty);
    expect(client.syncStatus, RowSyncStatus.pending);
  });

  test('appointment visitReason round-trips and blank clears', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.hasSqliteColumn('appointments', 'visit_reason'), isTrue);
    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final starts = DateTime(2026, 12, 2, 10);
    final id = await db.insertAppointment(
      clientId: clientId,
      startsAt: starts,
      visitReason: 'Physio-MSK',
    );
    expect((await db.getAppointment(id))!.visitReason, 'Physio-MSK');

    await db.updateAppointment(
      id: id,
      startsAt: starts,
      visitReason: '  ',
    );
    expect((await db.getAppointment(id))!.visitReason, isNull);

    await db.updateAppointment(
      id: id,
      startsAt: starts,
      visitReason: 'home visit',
    );
    await db.updateAppointment(
      id: id,
      startsAt: starts.add(const Duration(hours: 1)),
    );
    final kept = (await db.getAppointment(id))!;
    expect(kept.visitReason, 'home visit');
    expect(kept.startsAt, starts.add(const Duration(hours: 1)));
  });

  test('v5 column adds are idempotent via pragma check', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.hasSqliteColumn('clients', 'remote_id'), isTrue);
    expect(await db.hasSqliteColumn('appointments', 'sync_status'), isTrue);
    expect(await db.hasSqliteColumn('notes', 'deleted_at'), isTrue);
    expect(await db.hasSqliteColumn('settings', 'updated_at'), isTrue);
    expect(await db.hasSqliteColumn('appointments', 'practitioner_uid'), isTrue);
    expect(await db.hasSqliteColumn('notes', 'practitioner_uid'), isTrue);
    expect(await db.hasSqliteColumn('clients', 'no_such_col'), isFalse);

    final m6 = Migrator(db);
    await db.migration.onUpgrade(m6, 5, 6);
    await db.migration.onUpgrade(m6, 5, 6);

    // Re-adding existing sync columns must not throw (half-applied migrate).
    final m = Migrator(db);
    await db.migration.onUpgrade(m, 4, 5);
    await db.migration.onUpgrade(m, 4, 5);
    expect(await db.hasSqliteColumn('clients', 'remote_id'), isTrue);
  });

  test('dateTime ADD COLUMN uses constant unix default', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customStatement(
      'CREATE TABLE t_probe (id INTEGER NOT NULL PRIMARY KEY)',
    );
    await db.customStatement('INSERT INTO t_probe (id) VALUES (1)');
    await db.addDateTimeColumnConstDefault(
      table: 't_probe',
      column: 'updated_at',
    );
    expect(await db.hasSqliteColumn('t_probe', 'updated_at'), isTrue);
    // Idempotent second call (would throw if non-constant DEFAULT were used twice).
    await db.addDateTimeColumnConstDefault(
      table: 't_probe',
      column: 'updated_at',
    );
    final row = await db.customSelect('SELECT updated_at FROM t_probe').getSingle();
    expect(row.read<int>('updated_at'), greaterThan(0));
  });

  test('formatNoteDate is EEE, d MMM yyyy', () {
    expect(
      formatNoteDate(DateTime(2026, 10, 28)),
      'Wed, 28 Oct 2026',
    );
  });

  test('formatApptWhen is weekday date · HH:mm', () {
    expect(
      formatApptWhen(DateTime(2026, 11, 9, 14, 0)),
      'Mon, 9 Nov 2026 · 14:00',
    );
  });

  test('formatApptHistoryMeta is time · duration · practitioner', () {
    expect(
      formatApptHistoryMeta(
        startsAt: DateTime(2026, 11, 9, 13, 0),
        endsAt: DateTime(2026, 11, 9, 14, 0),
        defaultMinutes: 60,
        practitionerName: 'Mandy Shum',
      ),
      '13:00 · 60 min · Mandy Shum',
    );
    expect(
      formatApptHistoryMeta(
        startsAt: DateTime(2026, 11, 9, 13, 0),
        endsAt: null,
        defaultMinutes: 45,
        practitionerName: '  ',
      ),
      '13:00 · 45 min · Practitioner',
    );
  });

  test('appendSoapTranscript joins with newline', () {
    expect(appendSoapTranscript('', '  pain on stairs  '), 'pain on stairs');
    expect(appendSoapTranscript('Sx: LBP', 'worse AM'), 'Sx: LBP\nworse AM');
    expect(appendSoapTranscript('keep', '  '), 'keep');
  });

  test('soap templates map S/O/A/P markers and preserve newlines', () {
    expect(soapTemplates.map((t) => t.label).toList(), [
      'Blank',
      'Postnatal Check',
      'Pelvic Floor',
      'DRAM',
    ]);
    expect(soapTemplateBlank.isBlank, isTrue);
    expect(soapTemplateBlank.hasFill, isFalse);

    final pn = soapTemplatePostnatal;
    expect(pn.subjective, contains('OBGYN'));
    expect(pn.subjective, contains('Coping/mood'));
    expect(pn.objective, contains('Obs / posture'));
    expect(pn.objective, contains('PF PERFECT'));
    expect(pn.assessment, contains('1. Postnatal check:'));
    expect(pn.assessment, contains('2. Home exercise program:'));
    expect(pn.plan, isEmpty);
    expect(pn.subjective, contains('\n'));

    final pf = soapTemplatePelvicFloor;
    expect(pf.subjective, isEmpty);
    expect(pf.objective, contains('Obs / posture'));
    expect(pf.objective, contains('DRAM Manual (head lift)l:'));
    expect(pf.objective, contains('PF PERFECT'));
    expect(pf.assessment, isEmpty);
    expect(pf.plan, isEmpty);

    final dram = soapTemplateDram;
    expect(dram.subjective, isEmpty);
    expect(dram.objective, contains('Obs / posture -'));
    expect(dram.objective, contains('Linea alba:'));
    expect(dram.objective, contains('DRAM Manual (head lift)l:'));
    expect(dram.objective, contains('C-section scar -'));
    expect(dram.assessment, isEmpty);
    expect(dram.plan, isEmpty);
  });

  test('template fields round-trip and fill SOAP by section', () {
    final raw = encodeTemplateFields([
      TemplateField(
        id: 'f1',
        section: SoapSection.subjective,
        label: 'Concerns',
        required: true,
      ),
      TemplateField(
        id: 'f2',
        section: SoapSection.plan,
        label: 'Follow-up',
      ),
      TemplateField(
        id: 'f3',
        section: SoapSection.objective,
        label: 'Pain today',
      ),
      TemplateField(
        id: 'f4',
        section: SoapSection.assessment,
        label: 'Tone',
      ),
    ]);
    final back = decodeTemplateFields(raw);
    expect(back, hasLength(4));
    expect(back.first.required, isTrue);
    expect(back.first.label, 'Concerns');
    expect(back[2].section, SoapSection.objective);
    expect(back[3].label, 'Tone');
    // Legacy typed JSON still loads; type/options are ignored.
    final legacy = decodeTemplateFields(
      '[{"id":"f9","type":"yesNo","section":"objective","label":"Pain","options":["a"],"required":false}]',
    );
    expect(legacy, hasLength(1));
    expect(legacy.single.label, 'Pain');
    final fill = soapFillFromFields(back);
    expect(fill.subjective, 'Concerns');
    expect(fill.plan, 'Follow-up');
    expect(fill.objective, 'Pain today');
    expect(fill.assessment, 'Tone');
    final collapsed = sectionBodiesFromFields([
      TemplateField(
        id: 'a',
        section: SoapSection.subjective,
        label: 'Presenting concerns',
      ),
      TemplateField(
        id: 'b',
        section: SoapSection.subjective,
        label: 'Client goals',
      ),
    ]);
    expect(collapsed[SoapSection.subjective], 'Presenting concerns\n\nClient goals');
    expect(
      fieldsFromSectionBodies(collapsed).single.label,
      'Presenting concerns\n\nClient goals',
    );
    final answers = soapTextFromAnswers(back, {
      'f1': 'Pelvic pain',
      'f3': 'Yes',
      'f4': 'Low',
    });
    expect(answers.subjective, 'Concerns: Pelvic pain');
    expect(answers.objective, 'Pain today: Yes');
    expect(answers.assessment, 'Tone: Low');
    expect(answers.plan, 'Follow-up');
    final envelope = encodeFieldAnswersEnvelope(
      fields: back,
      answers: {'f3': 'No'},
    );
    final decoded = tryDecodeFieldAnswersEnvelope(envelope);
    expect(decoded, isNotNull);
    expect(decoded!.fields, hasLength(4));
    expect(decoded.answers['f3'], 'No');
    expect(tryDecodeFieldAnswersEnvelope(''), isNull);
    expect(decodeTemplateFields('nope'), isEmpty);
    expect(templateMatchesMine(createdBy: 'a', viewerUid: 'a'), isTrue);
    expect(templateMatchesMine(createdBy: 'a', viewerUid: 'b'), isFalse);
    expect(templateMatchesMine(createdBy: null, viewerUid: 'a'), isFalse);
    expect(
      templateCreatorLabel(
        createdByName: 'Ada',
        createdBy: 'a',
        viewerUid: 'b',
      ),
      'Ada',
    );
    expect(
      templateCreatorLabel(createdByName: '', createdBy: 'a', viewerUid: 'b'),
      isNull,
    );
    expect(
      templateCreatorLabel(
        createdByName: '',
        createdBy: 'a',
        viewerUid: 'a',
        viewerName: 'Ada',
      ),
      'Ada',
    );
  });

  test('org template keeps createdBy and stamps a missing author', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final saved = await db.saveOrgTemplate(
      name: 'Evening',
      description: 'd',
      fieldsJson: '[]',
      createdBy: 'uid-a',
      createdByName: 'Ada',
    );
    expect(saved.remoteId, isNotEmpty);
    expect(saved.createdBy, 'uid-a');
    expect(saved.syncStatus, RowSyncStatus.pending);

    await expectLater(
      () => db.saveOrgTemplate(
        remoteId: saved.remoteId,
        name: 'Evening 2',
        description: 'd2',
        fieldsJson:
            '[{"id":"f1","type":"longText","section":"subjective","label":"Concerns","helpText":"","placeholder":"","required":false}]',
        createdBy: 'uid-b',
        createdByName: 'Bea',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Only the template creator'),
        ),
      ),
    );
    final keptName = (await db.listOrgTemplates()).single;
    expect(keptName.name, 'Evening');
    expect(keptName.createdBy, 'uid-a');
    expect(keptName.createdByName, 'Ada');

    final updated = await db.saveOrgTemplate(
      remoteId: saved.remoteId,
      name: 'Evening 2',
      description: 'd2',
      fieldsJson:
          '[{"id":"f1","type":"longText","section":"subjective","label":"Concerns","helpText":"","placeholder":"","required":false}]',
      createdBy: 'uid-a',
      createdByName: 'Ada',
    );
    expect(updated.id, saved.id);
    expect(updated.name, 'Evening 2');
    expect(updated.createdBy, 'uid-a');
    expect(updated.createdByName, 'Ada');
    expect(await db.listOrgTemplates(), hasLength(1));

    await expectLater(
      () => db.renameOrgTemplate(
        remoteId: saved.remoteId,
        name: 'Hijacked',
        renamedBy: 'uid-b',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Only the template creator'),
        ),
      ),
    );
    final renamed = await db.renameOrgTemplate(
      remoteId: saved.remoteId,
      name: 'Evening renamed',
      renamedBy: 'uid-a',
    );
    expect(renamed.name, 'Evening renamed');
    expect(renamed.createdBy, 'uid-a');
    expect(renamed.syncStatus, RowSyncStatus.pending);

    await db.applyRemoteOrgTemplate(
      remoteId: saved.remoteId,
      name: 'From cloud',
      description: '',
      fieldsJson: '[]',
      createdBy: 'uid-b',
      createdByName: 'Bea',
      createdAt: saved.createdAt,
      updatedAt: saved.updatedAt.add(const Duration(seconds: 1)),
      pending: false,
    );
    final pulled = (await db.listOrgTemplates()).single;
    expect(pulled.name, 'From cloud');
    expect(pulled.createdBy, 'uid-a');
    expect(pulled.createdByName, 'Ada');
    expect(pulled.syncStatus, RowSyncStatus.synced);

    await db.applyRemoteOrgTemplate(
      remoteId: saved.remoteId,
      name: 'Stale',
      description: '',
      fieldsJson: '[]',
      createdBy: 'uid-b',
      createdByName: 'Bea',
      createdAt: saved.createdAt,
      updatedAt: pulled.updatedAt.subtract(const Duration(seconds: 5)),
      pending: false,
    );
    expect((await db.listOrgTemplates()).single.name, 'From cloud');

    final unclaimed = await db.saveOrgTemplate(
      name: 'Later',
      description: '',
      fieldsJson: '[]',
      createdBy: '',
    );
    final claimed = await db.ensureTemplateCreator(
      unclaimed,
      uid: 'uid-a',
      name: 'Ada',
    );
    expect(claimed.createdBy, 'uid-a');
    expect(claimed.createdByName, 'Ada');
    final kept = await db.ensureTemplateCreator(
      claimed,
      uid: 'uid-b',
      name: 'Bea',
    );
    expect(kept.createdBy, 'uid-a');
    expect(kept.createdByName, 'Ada');
  });

  test('v7 templates table create is idempotent', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.hasSqliteColumn('templates', 'created_by'), isTrue);
    await db.customStatement('DROP TABLE templates');
    final m = Migrator(db);
    await db.migration.onUpgrade(m, 6, 7);
    await db.migration.onUpgrade(m, 6, 7);
    expect(await db.hasSqliteColumn('templates', 'created_by'), isTrue);
    expect(await db.hasSqliteColumn('templates', 'fields_json'), isTrue);
  });

  test('published template keeps one card for draft overlay and delete',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    expect(await db.hasSqliteColumn('templates', 'draft_overlay_json'), isTrue);

    final live = await db.saveOrgTemplate(
      name: 'Clinic form',
      description: 'Live',
      fieldsJson: '[{"id":"f1","section":"subjective","label":"Live S"}]',
      createdBy: 'uid-a',
      published: true,
    );
    expect(live.published, isTrue);
    expect(templateHasPendingDraft(live), isFalse);

    final drafted = await db.saveOrgTemplate(
      remoteId: live.remoteId,
      name: 'Clinic form v2',
      description: 'Drafting',
      fieldsJson: '[{"id":"f1","section":"subjective","label":"Draft S"}]',
      createdBy: 'uid-a',
      published: false,
    );
    expect(await db.listOrgTemplates(), hasLength(1));
    expect(drafted.published, isTrue);
    expect(drafted.name, 'Clinic form');
    expect(drafted.description, 'Live');
    expect(drafted.fieldsJson, contains('Live S'));
    expect(templateHasPendingDraft(drafted), isTrue);
    final working = templateWorkingCopy(drafted);
    expect(working.name, 'Clinic form v2');
    expect(working.description, 'Drafting');
    expect(working.fieldsJson, contains('Draft S'));

    final promoted = await db.saveOrgTemplate(
      remoteId: live.remoteId,
      name: 'Clinic form v2',
      description: 'Drafting',
      fieldsJson: '[{"id":"f1","section":"subjective","label":"Draft S"}]',
      createdBy: 'uid-a',
      published: true,
    );
    expect(await db.listOrgTemplates(), hasLength(1));
    expect(promoted.published, isTrue);
    expect(promoted.name, 'Clinic form v2');
    expect(promoted.fieldsJson, contains('Draft S'));
    expect(templateHasPendingDraft(promoted), isFalse);

    final copy = await db.saveOrgTemplate(
      name: 'Copy of Clinic form v2',
      description: promoted.description,
      fieldsJson: promoted.fieldsJson,
      createdBy: 'uid-a',
      published: false,
    );
    expect(await db.listOrgTemplates(), hasLength(2));
    expect(copy.published, isFalse);
    expect(copy.remoteId, isNot(promoted.remoteId));

    await db.deleteOrgTemplate(remoteId: copy.remoteId, deletedBy: 'uid-a');
    expect(await db.listOrgTemplates(), hasLength(1));

    await expectLater(
      () => db.deleteOrgTemplate(
        remoteId: promoted.remoteId,
        deletedBy: 'uid-b',
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Only the template creator'),
        ),
      ),
    );
    expect(await db.listOrgTemplates(), hasLength(1));

    expect(await db.getHiddenBuiltinTemplateIds(), isEmpty);
    await db.hideBuiltinTemplate('dram');
    expect(await db.getHiddenBuiltinTemplateIds(), {'dram'});
    final choices = await soapTemplateChoices(db, viewerUid: 'uid-a');
    expect(choices.map((t) => t.id), isNot(contains('dram')));
    expect(choices.map((t) => t.id), contains('blank'));
  });

  test('publishedSoapTemplateChoices is Published library + team, no drafts',
      () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();
    await db.setSetting(AppDatabase.syncBoundUidKey, 'uid-me');

    final mine = await db.saveOrgTemplate(
      name: 'My published',
      description: '',
      fieldsJson: '[]',
      createdBy: 'uid-me',
      createdByName: 'Ada',
      published: true,
    );
    await db.saveOrgTemplate(
      name: 'My draft',
      description: '',
      fieldsJson: '[]',
      createdBy: 'uid-me',
      createdByName: 'Ada',
      published: false,
    );
    final theirs = await db.saveOrgTemplate(
      name: 'Team published',
      description: '',
      fieldsJson: '[]',
      createdBy: 'uid-other',
      createdByName: 'Bea',
      published: true,
    );
    await db.saveOrgTemplate(
      name: 'Team draft',
      description: '',
      fieldsJson: '[]',
      createdBy: 'uid-other',
      createdByName: 'Bea',
      published: false,
    );

    final published = await publishedSoapTemplateChoices(db);
    final ids = published.map((t) => t.id).toList();
    expect(ids, containsAll([blankId, 'postnatal_check', 'pelvic_floor']));
    expect(ids, isNot(contains('dram')));
    expect(ids, contains(orgTemplateChoiceId(mine.remoteId)));
    expect(ids, contains(orgTemplateChoiceId(theirs.remoteId)));
    expect(
      published.map((t) => t.label),
      isNot(contains('My draft')),
    );
    expect(
      published.map((t) => t.label),
      isNot(contains('Team draft')),
    );
  });

  test('nextWholeHour rounds past the hour, keeps exact hour', () {
    expect(
      nextWholeHour(DateTime(2026, 10, 28, 12, 48)),
      const TimeOfDay(hour: 13, minute: 0),
    );
    expect(
      nextWholeHour(DateTime(2026, 10, 28, 9, 0)),
      const TimeOfDay(hour: 9, minute: 0),
    );
    expect(
      nextWholeHour(DateTime(2026, 10, 28, 23, 1)),
      const TimeOfDay(hour: 0, minute: 0),
    );
  });

  test('appointment overlap uses default duration when end missing', () {
    final aStart = DateTime(2026, 10, 28, 9);
    final aEnd = appointmentEffectiveEnd(aStart, null, 60);
    final bStart = DateTime(2026, 10, 28, 9, 30);
    final bEnd = appointmentEffectiveEnd(bStart, null, 60);
    expect(appointmentsOverlap(aStart, aEnd, bStart, bEnd), isTrue);
    expect(
      appointmentsOverlap(
        aStart,
        aEnd,
        DateTime(2026, 10, 28, 10),
        DateTime(2026, 10, 28, 11),
      ),
      isFalse,
    );
    expect(
      appointmentConflictCopy(
        clientName: 'Ada Lovelace',
        startsAt: aStart,
      ),
      'Overlapping appointment: Ada Lovelace at 09:00',
    );
    // Zero-length endsAt must not collapse layout/conflict to a point.
    expect(
      appointmentEffectiveEnd(aStart, aStart, 60),
      aStart.add(const Duration(minutes: 60)),
    );
  });

  test('calendarOverlapLanes places concurrent events side-by-side', () {
    final t9 = DateTime(2026, 11, 10, 9);
    final t10 = DateTime(2026, 11, 10, 10);
    final t11 = DateTime(2026, 11, 10, 11);
    final t14 = DateTime(2026, 11, 10, 14);
    final t15 = DateTime(2026, 11, 10, 15);

    final sameSlot = calendarOverlapLanes([
      (start: t9, end: t10),
      (start: t9, end: t10),
    ]);
    expect(sameSlot.map((e) => e.lane).toSet(), {0, 1});
    expect(sameSlot.every((e) => e.laneCount == 2), isTrue);

    // Separate clusters keep their own width (solo stays full width).
    final split = calendarOverlapLanes([
      (start: t9, end: t10),
      (start: t9, end: t10),
      (start: t14, end: t15),
    ]);
    expect(split[0].laneCount, 2);
    expect(split[1].laneCount, 2);
    expect(split[2].lane, 0);
    expect(split[2].laneCount, 1);

    // Partial overlap still gets two columns.
    final partial = calendarOverlapLanes([
      (start: t9, end: t11),
      (start: t10, end: t11),
    ]);
    expect(partial.map((e) => e.lane).toSet(), {0, 1});
    expect(partial.every((e) => e.laneCount == 2), isTrue);

    // Desktop "New booking" draft is packed as a peer interval (not stacked).
    final eventPlusDraft = calendarOverlapLanes([
      (start: t9, end: t10),
      (start: DateTime(2026, 11, 10, 9, 45), end: DateTime(2026, 11, 10, 10, 45)),
    ]);
    expect(eventPlusDraft.map((e) => e.lane).toSet(), {0, 1});
    expect(eventPlusDraft.every((e) => e.laneCount == 2), isTrue);
  });

  test('updateAppointment can change client and moves SOAP', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    final a = await db.insertClient(firstName: 'Ada', lastName: 'Lovelace');
    final b = await db.insertClient(firstName: 'Grace', lastName: 'Hopper');
    final apptId = await db.insertAppointment(
      clientId: a,
      startsAt: DateTime(2026, 10, 28, 9),
    );
    final note = await db.getOrCreateNoteForAppointment(
      appointmentId: apptId,
      clientId: a,
      noteDate: DateTime(2026, 10, 28, 9),
    );
    expect(note.clientId, a);

    expect(
      await db.updateAppointment(
        id: apptId,
        startsAt: DateTime(2026, 10, 28, 9),
        clientId: b,
      ),
      isTrue,
    );
    expect((await db.getAppointment(apptId))!.clientId, b);
    expect((await db.getNote(note.id))!.clientId, b);
  });

  test('insertAppointment blocks overlapping slot', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    final a = await db.insertClient(firstName: 'Ada', lastName: 'Lovelace');
    final b = await db.insertClient(firstName: 'Grace', lastName: 'Hopper');
    await db.insertAppointment(
      clientId: a,
      startsAt: DateTime(2026, 10, 28, 9),
    );

    await expectLater(
      db.insertAppointment(
        clientId: b,
        startsAt: DateTime(2026, 10, 28, 9, 30),
      ),
      throwsA(isA<AppointmentConflictException>()),
    );

    // Same start after move still blocked; update of self ok.
    final id = await db.insertAppointment(
      clientId: b,
      startsAt: DateTime(2026, 10, 28, 11),
    );
    await expectLater(
      db.updateAppointment(
        id: id,
        startsAt: DateTime(2026, 10, 28, 9, 15),
      ),
      throwsA(isA<AppointmentConflictException>()),
    );
    expect(
      await db.updateAppointment(
        id: id,
        startsAt: DateTime(2026, 10, 28, 11),
      ),
      isTrue,
    );

    // Back-to-back is allowed (end == next start).
    await db.insertAppointment(
      clientId: a,
      startsAt: DateTime(2026, 10, 28, 10),
      endsAt: DateTime(2026, 10, 28, 11),
    );

    // Different practitioner, different client: allowed.
    await db.insertAppointment(
      clientId: b,
      practitionerUid: 'other-physio',
      startsAt: DateTime(2026, 10, 28, 9),
    );

    // Same client, other practitioner: blocked.
    await expectLater(
      db.insertAppointment(
        clientId: a,
        practitionerUid: 'other-physio',
        startsAt: DateTime(2026, 10, 28, 9),
      ),
      throwsA(isA<AppointmentConflictException>()),
    );

    // Cancelled does not block that practitioner's next booking.
    await db.insertAppointment(
      clientId: b,
      practitionerUid: 'other-physio',
      startsAt: DateTime(2026, 10, 28, 15),
      status: AppointmentStatus.cancelled,
    );
    await db.insertAppointment(
      clientId: b,
      practitionerUid: 'other-physio',
      startsAt: DateTime(2026, 10, 28, 15),
    );
  });

  test('moving a 45-minute visit does not overlap the slot it only touches', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    final a = await db.insertClient(firstName: 'Ada', lastName: 'Lovelace');
    final b = await db.insertClient(firstName: 'Grace', lastName: 'Hopper');
    await db.insertAppointment(
      clientId: a,
      startsAt: DateTime(2026, 10, 28, 10, 45),
      endsAt: DateTime(2026, 10, 28, 11, 30),
    );

    // Old end is before the new start, so a stale endsAt must not fall back to 60.
    final early = await db.insertAppointment(
      clientId: b,
      startsAt: DateTime(2026, 10, 28, 9),
      endsAt: DateTime(2026, 10, 28, 9, 45),
    );
    expect(
      await db.updateAppointment(
        id: early,
        startsAt: DateTime(2026, 10, 28, 10),
      ),
      isTrue,
    );
    expect(
      (await db.getAppointment(early))!.endsAt,
      DateTime(2026, 10, 28, 10, 45),
    );
    expect(
      await db.updateAppointment(
        id: early,
        startsAt: DateTime(2026, 10, 28, 8),
      ),
      isTrue,
    );

    // Old end is still after 10:00; length stays 45, it does not keep 12:45.
    final later = await db.insertAppointment(
      clientId: b,
      startsAt: DateTime(2026, 10, 28, 12),
      endsAt: DateTime(2026, 10, 28, 12, 45),
    );
    expect(
      await db.updateAppointment(
        id: later,
        startsAt: DateTime(2026, 10, 28, 10),
      ),
      isTrue,
    );
    expect(
      (await db.getAppointment(later))!.endsAt,
      DateTime(2026, 10, 28, 10, 45),
    );

    // 10:15–11:00 still overlaps the 10:45 booking.
    await expectLater(
      db.updateAppointment(
        id: later,
        startsAt: DateTime(2026, 10, 28, 10, 15),
      ),
      throwsA(isA<AppointmentConflictException>()),
    );
  });

  test('deleteAppointment soft-deletes row and unlinks note', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(firstName: 'Ada', lastName: 'L');
    final apptId = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 9),
    );
    final note = await db.getOrCreateNoteForAppointment(
      appointmentId: apptId,
      clientId: clientId,
      noteDate: DateTime(2026, 10, 28, 9),
    );

    await db.deleteAppointment(apptId);
    final tombstone = await db.getAppointment(apptId);
    expect(tombstone, isNotNull);
    expect(tombstone!.deletedAt, isNotNull);
    expect(tombstone.syncStatus, RowSyncStatus.pending);
    final kept = await db.getNote(note.id);
    expect(kept, isNotNull);
    expect(kept!.appointmentId, isNull);
  });

  test('deleteAppointment notifies Google Calendar with event id', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(firstName: 'Ada', lastName: 'L');
    final apptId = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 9),
    );
    await db.setAppointmentGoogleEventId(apptId, 'gcal-evt-1');

    int? notifiedId;
    String? notifiedDeleteId;
    db.onAppointmentChanged = (id, {deleteGoogleEventId}) {
      notifiedId = id;
      notifiedDeleteId = deleteGoogleEventId;
    };

    await db.deleteAppointment(apptId);
    expect(notifiedId, apptId);
    expect(notifiedDeleteId, 'gcal-evt-1');
  });

  testWidgets('profile appointment tap opens edit, not SOAP', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 9, 30),
    );

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: ClientProfileScreen(clientId: clientId),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Open note'), findsNothing);
    expect(find.text('Client profile'), findsOneWidget);
    expect(find.text('AI CLIENT SUMMARY'), findsOneWidget);
    await tester.tap(find.text(formatNoteDate(DateTime(2026, 10, 28, 9, 30))));
    await tester.pumpAndSettle();

    expect(find.text('Edit appointment'), findsOneWidget);
    expect(find.text('Create SOAP note'), findsOneWidget);
    expect(find.text('Book again'), findsOneWidget);
    expect(find.text('Save changes'), findsNothing);
    expect(find.text('Delete appointment'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('agenda row tap opens edit, not SOAP', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final apptId = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 29, 10, 0),
    );
    final appt = await db.getAppointment(apptId);
    final client = await db.getClient(clientId);

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: Scaffold(
            body: AppointmentAgendaRow(
              appointment: appt!,
              client: client!,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('Ada Lovelace'));
    await tester.pumpAndSettle();

    expect(find.text('Edit appointment'), findsOneWidget);
    expect(find.text('Create SOAP note'), findsOneWidget);
    expect(find.text('Book again'), findsOneWidget);
    expect(find.text('Save changes'), findsNothing);
    expect(find.text('Subjective'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('edit appointment: book again under title, delete in footer',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final apptId = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 29, 10, 0),
      endsAt: DateTime(2026, 10, 29, 11, 0),
      practitionerUid: 'prac-1',
      notes: 'keep',
    );
    final appt = (await db.getAppointment(apptId))!;

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: AppointmentFormScreen(existing: appt),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Create SOAP note'), findsOneWidget);
    expect(find.text('Book again'), findsOneWidget);
    expect(find.byIcon(Icons.event_repeat), findsOneWidget);
    expect(find.text('DURATION'), findsOneWidget);
    expect(find.text('60 min'), findsOneWidget);
    expect(find.text('STATUS'), findsNothing);
    expect(find.text('Delete appointment'), findsOneWidget);
    expect(find.text('Save changes'), findsNothing);
    expect(find.byIcon(Icons.more_horiz), findsNothing);

    final bookAgainY = tester.getTopLeft(find.text('Book again')).dy;
    final clientLabelY = tester.getTopLeft(find.text('CLIENT')).dy;
    final soapY = tester.getTopLeft(find.text('Create SOAP note')).dy;
    final deleteY = tester.getTopLeft(find.text('Delete appointment')).dy;
    expect(bookAgainY, lessThan(clientLabelY));
    expect(soapY, lessThan(deleteY));

    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == 'Enter optional booking details…',
      ),
      'changed notes',
    );
    await tester.pump();
    expect(find.text('Save changes'), findsOneWidget);

    await tester.tap(find.text('Book again'));
    await tester.pumpAndSettle();
    expect(find.text('New appointment'), findsOneWidget);
    final createForm = find.ancestor(
      of: find.text('New appointment'),
      matching: find.byType(AppointmentFormScreen),
    );
    expect(
      find.descendant(of: createForm, matching: find.text('60 min')),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('edit appointment duration saves and keeps a non-choice length',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final apptId = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 29, 10, 0),
      endsAt: DateTime(2026, 10, 29, 10, 50),
      practitionerUid: 'prac-1',
    );

    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('root')),
        ),
      ),
    );

    Future<void> open() async {
      final appt = (await db.getAppointment(apptId))!;
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => AppointmentFormScreen(existing: appt),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.text('45 min'), findsOneWidget);
    expect(find.text('Save changes'), findsNothing);

    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.hintText == 'Enter optional booking details…',
      ),
      'note only',
    );
    await tester.pump();
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    var saved = (await db.getAppointment(apptId))!;
    expect(saved.endsAt, DateTime(2026, 10, 29, 10, 50));
    expect(saved.notes, 'note only');

    await open();
    await tester.tap(find.text('45 min'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('90 min'));
    await tester.pumpAndSettle();
    expect(find.text('Save changes'), findsOneWidget);
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    saved = (await db.getAppointment(apptId))!;
    expect(saved.endsAt, DateTime(2026, 10, 29, 11, 30));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  test('phone or email match finds the existing client', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
      phone: '+852 5555 0101',
      email: 'Ada@Example.com',
    );
    final byPhone = await db.findDuplicateClient(phone: '85255550101');
    final byEmail = await db.findDuplicateClient(email: 'ada@example.com');
    expect(byPhone?.lastName, 'Lovelace');
    expect(byEmail?.id, byPhone?.id);
    expect(await db.findDuplicateClient(phone: '000'), isNull);
    expect(
      AppDatabase.normalizePhone('11234951'),
      AppDatabase.normalizePhone('+85211234951'),
    );
    expect(
      await db.findDuplicateClient(phone: '85255550101', excludeId: byPhone!.id),
      isNull,
    );
  });

  test('legacy book migrates only for Peter with clinical rows and no org', () {
    expect(
      shouldMigrateLegacyBook(
        email: 'PeterKWKWan@gmail.com',
        hasMembership: false,
        hasClinical: true,
      ),
      isTrue,
    );
    expect(
      shouldMigrateLegacyBook(
        email: platformAdminEmail,
        hasMembership: true,
        hasClinical: true,
      ),
      isFalse,
    );
    expect(
      shouldMigrateLegacyBook(
        email: platformAdminEmail,
        hasMembership: false,
        hasClinical: false,
      ),
      isFalse,
    );
    expect(
      shouldMigrateLegacyBook(
        email: 'clinic@example.com',
        hasMembership: false,
        hasClinical: true,
      ),
      isFalse,
    );
    expect(
      inviteStillOpen(
        now: DateTime.utc(2026, 11, 10),
        expiresAt: DateTime.utc(2026, 11, 24),
        accepted: false,
        revoked: false,
      ),
      isTrue,
    );
    expect(
      inviteStillOpen(
        now: DateTime.utc(2026, 11, 25),
        expiresAt: DateTime.utc(2026, 11, 24),
        accepted: false,
        revoked: false,
      ),
      isFalse,
    );
  });

  testWidgets('first-run asks clinic name when clinic unnamed', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.setSetting(AppDatabase.activeOrgIdKey, 'org-test');
    await db.setSetting(AppDatabase.activeOrgRolesKey, 'owner,practitioner');

    await tester.pumpWidget(
      PelviApp(
        database: db,
        signedInOverride: Stream.value(true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('NotesOnly'), findsOneWidget);
    expect(find.text('What should we call this clinic?'), findsOneWidget);
    expect(find.text('Continue'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('first-run asks display name for joining practitioner',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.setSetting(AppDatabase.activeOrgIdKey, 'org-test');
    await db.setSetting(AppDatabase.activeOrgRolesKey, 'practitioner');
    await db.setClinicName('Amber Health');

    await tester.pumpWidget(
      PelviApp(
        database: db,
        signedInOverride: Stream.value(true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('What should we call you?'), findsOneWidget);
    expect(find.text('Shown to colleagues in this clinic.'), findsOneWidget);
    expect(find.text('Today'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('waiting screen when signed in with no clinic', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());

    await tester.pumpWidget(
      PelviApp(
        database: db,
        signedInOverride: Stream.value(true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Waiting for a clinic'), findsOneWidget);
    expect(find.text('Accept invite'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
    expect(find.text('Today'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('shell skips first-run when display name set after wipe',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.setSetting(AppDatabase.syncBoundUidKey, 'uid-test');
    await db.setSetting(AppDatabase.activeOrgIdKey, 'org-test');
    await db.setSetting(AppDatabase.activeOrgRolesKey, 'practitioner');
    await db.setClinicName('Amber Health');
    await db.setPractitionerName('Peter Kwan');
    await db.clearLocalClinicForAccountSwitch();
    // Re-bind after wipe the way sync does on the next sign-in.
    await db.setSetting(AppDatabase.syncBoundUidKey, 'uid-test');
    await db.setSetting(AppDatabase.activeOrgIdKey, 'org-test');
    await db.setSetting(AppDatabase.activeOrgRolesKey, 'practitioner');
    await db.setClinicName('Amber Health');
    await db.rehydratePractitionerNameForUid('uid-test');

    await tester.pumpWidget(
      PelviApp(
        database: db,
        signedInOverride: Stream.value(true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('What should we call you?'), findsNothing);
    expect(find.text('What should we call this clinic?'), findsNothing);
    expect(find.text('Today'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('shell opens when clinic name is set', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.setSetting(AppDatabase.activeOrgIdKey, 'org-test');
    await db.setClinicName('Test Clinic');
    await db.setPractitionerName('Test Practitioner');

    await tester.pumpWidget(
      PelviApp(
        database: db,
        signedInOverride: Stream.value(true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Today'), findsWidgets);
    expect(find.text('Calendar'), findsWidgets);
    expect(find.text('Clients'), findsWidgets);
    expect(find.text('More'), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('signed-out shows Google sign-in gate', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await db.setClinicName('Test Clinic');
    await tester.binding.setSurfaceSize(const Size(412, 892));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      PelviApp(
        database: db,
        signedInOverride: Stream.value(false),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('NotesOnly'), findsOneWidget);
    expect(find.textContaining('A little less admin'), findsOneWidget);
    expect(find.text('Today'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  test('client and appointment round-trip in memory db', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
      phone: '123',
      email: 'ada@example.com',
      emergencyContact: 'Lord Byron',
      emergencyContactPhone: '555',
      notes: 'prefers mornings',
      diagnosisCurrent: 'stress UI',
      diagnosisPast: 'pregnancy-related PGP',
    );
    final client = await db.getClient(clientId);
    expect(client?.firstName, 'Ada');
    expect(client?.phone, '123');
    expect(client?.emergencyContact, 'Lord Byron');
    expect(client?.emergencyContactPhone, '555');
    expect(client?.notes, 'prefers mornings');
    expect(client?.diagnosisCurrent, 'stress UI');
    expect(client?.diagnosisPast, 'pregnancy-related PGP');

    await db.updateClient(
      id: clientId,
      firstName: 'Ada',
      lastName: 'Lovelace',
      phone: '123',
      email: 'ada@example.com',
      emergencyContact: 'Lord Byron',
      emergencyContactPhone: '556',
      notes: 'updated note',
      diagnosisCurrent: 'overactive pelvic floor',
      diagnosisPast: 'pregnancy-related PGP',
    );
    final updated = await db.getClient(clientId);
    expect(updated?.notes, 'updated note');
    expect(updated?.emergencyContactPhone, '556');
    expect(updated?.diagnosisCurrent, 'overactive pelvic floor');
    expect(updated?.diagnosisPast, 'pregnancy-related PGP');

    final starts = DateTime(2026, 10, 28, 9, 30);
    await db.insertAppointment(clientId: clientId, startsAt: starts);

    final forClient = await db.watchAppointmentsForClient(clientId).first;
    expect(forClient, hasLength(1));
    expect(forClient.first.status, AppointmentStatus.scheduled);

    final today = await db.watchAppointmentsWithClientOnDay(starts).first;
    expect(today, hasLength(1));
    expect(today.first.client.lastName, 'Lovelace');
  });

  test('month appointment counts group by local day', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 9),
    );
    await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 14),
    );
    await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 29, 10),
    );
    await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 11, 1, 10),
    );

    final counts =
        await db.watchAppointmentCountsForMonth(DateTime(2026, 10)).first;
    expect(counts[DateTime(2026, 10, 28)], 2);
    expect(counts[DateTime(2026, 10, 29)], 1);
    expect(counts.containsKey(DateTime(2026, 11, 1)), isFalse);
  });

  testWidgets('Calendar tab shows month grid and day list', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final now = DateTime.now();
    await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(now.year, now.month, now.day, 10),
    );

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: const MaterialApp(home: CalendarScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Tap a day to see appointments'), findsOneWidget);
    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('Calendar empty-day well opens create for selected day',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: const MaterialApp(home: CalendarScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('No appointments this day.'), findsOneWidget);
    expect(find.text('Add'), findsOneWidget);

    // Tap the message (not the CTA) — whole well is the hit target.
    await tester.tap(find.text('No appointments this day.'));
    await tester.pumpAndSettle();

    expect(find.text('New appointment'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  test('SOAP stays editable; copy last is same-client only', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final otherId = await db.insertClient(
      firstName: 'Other',
      lastName: 'Client',
    );
    final appt1 = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 1, 10),
    );
    final appt2 = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 10),
    );
    final otherAppt = await db.insertAppointment(
      clientId: otherId,
      startsAt: DateTime(2026, 10, 27, 10),
    );

    final first = await db.getOrCreateNoteForAppointment(
      appointmentId: appt1,
      clientId: clientId,
      noteDate: DateTime(2026, 10, 1, 10),
    );
    await db.updateNoteSoap(
      id: first.id,
      subjective: 'pain',
      objective: 'ROM limited',
      assessment: 'strain',
      plan: 'ice',
    );

    // Always editable after the fact.
    await db.updateNoteSoap(
      id: first.id,
      subjective: 'rewritten',
      objective: 'ROM limited',
      assessment: 'strain',
      plan: 'ice',
    );
    expect((await db.getNote(first.id))?.subjective, 'rewritten');

    final otherNote = await db.getOrCreateNoteForAppointment(
      appointmentId: otherAppt,
      clientId: otherId,
      noteDate: DateTime(2026, 10, 27, 10),
    );
    await db.updateNoteSoap(
      id: otherNote.id,
      subjective: 'other client',
      objective: 'x',
      assessment: 'x',
      plan: 'x',
    );

    final second = await db.getOrCreateNoteForAppointment(
      appointmentId: appt2,
      clientId: clientId,
      noteDate: DateTime(2026, 10, 28, 10),
    );
    // Empty draft between visits must not win "copy last".
    final emptyAppt = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 20, 10),
    );
    await db.getOrCreateNoteForAppointment(
      appointmentId: emptyAppt,
      clientId: clientId,
      noteDate: DateTime(2026, 10, 20, 10),
    );
    final last = await db.getLastNoteForClient(
      clientId,
      exceptNoteId: second.id,
    );
    expect(last?.id, first.id);
    expect(last?.subjective, 'rewritten');

    expect(
      await db.copySoapIntoNote(targetId: second.id, source: last!),
      isTrue,
    );
    final copied = await db.getNote(second.id);
    expect(copied?.subjective, 'rewritten');
    expect(copied?.plan, 'ice');

    final again = await db.getOrCreateNoteForAppointment(
      appointmentId: appt2,
      clientId: clientId,
    );
    expect(again.id, second.id);

    final history = await db.watchNotesForClient(clientId).first;
    expect(history, hasLength(3));
  });

  test('recall due uses window; cancelled ignored; notes count as visit', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();
    expect(await db.getRecallDays(), 30);

    final now = DateTime(2026, 10, 28, 12);
    final stale = await db.insertClient(firstName: 'Stale', lastName: 'Client');
    final fresh = await db.insertClient(firstName: 'Fresh', lastName: 'Client');
    final never = await db.insertClient(firstName: 'Never', lastName: 'Seen');
    final cancelledOnly =
        await db.insertClient(firstName: 'Cancel', lastName: 'Only');

    await db.insertAppointment(
      clientId: stale,
      startsAt: now.subtract(const Duration(days: 40)),
      status: AppointmentStatus.completed,
    );
    await db.insertAppointment(
      clientId: fresh,
      startsAt: now.subtract(const Duration(days: 5)),
    );
    await db.insertAppointment(
      clientId: cancelledOnly,
      startsAt: now.subtract(const Duration(days: 2)),
      status: AppointmentStatus.cancelled,
    );

    var due = await db.getRecallDueClients(now: now);
    // Never-seen + cancelled-only stay out; only stale (seen, past window).
    expect(due.map((e) => e.client.id), [stale]);
    expect(due.map((e) => e.client.id), isNot(contains(fresh)));
    expect(due.map((e) => e.client.id), isNot(contains(never)));
    expect(due.map((e) => e.client.id), isNot(contains(cancelledOnly)));

    // First non-cancelled appt + recent note → no longer due.
    final appt = await db.insertAppointment(
      clientId: never,
      startsAt: now.subtract(const Duration(days: 60)),
      status: AppointmentStatus.completed,
    );
    await db.getOrCreateNoteForAppointment(
      appointmentId: appt,
      clientId: never,
      noteDate: now.subtract(const Duration(days: 3)),
    );
    due = await db.getRecallDueClients(now: now);
    expect(due.map((e) => e.client.id), isNot(contains(never)));

    await db.setRecallDays(0);
    expect(await db.getRecallDays(), 0);
    due = await db.getRecallDueClients(now: now);
    expect(due, isEmpty);
    expect(
      computeRecallDue(
        clients: await db.watchClients().first,
        appointments: await db.select(db.appointments).get(),
        notes: await db.select(db.notes).get(),
        recallDays: 0,
        now: now,
      ),
      isEmpty,
    );

    await db.setRecallDays(7);
    expect(await db.getRecallDays(), 7);
    due = await db.getRecallDueClients(now: now);
    // Fresh at 5 days is still inside a 7-day window.
    expect(due.map((e) => e.client.id), isNot(contains(fresh)));
    final weekPlus =
        await db.insertClient(firstName: 'Week', lastName: 'Plus');
    await db.insertAppointment(
      clientId: weekPlus,
      startsAt: now.subtract(const Duration(days: 10)),
      status: AppointmentStatus.completed,
    );
    due = await db.getRecallDueClients(now: now);
    expect(due.map((e) => e.client.id), contains(weekPlus));

    expect(
      computeRecallDue(
        clients: await db.watchClients().first,
        appointments: [],
        notes: [],
        recallDays: 30,
        now: now,
      ),
      isEmpty,
    );
    expect(formatLastSeenCaption(null, now), 'Never seen');
    expect(
      formatLastSeenCaption(now.subtract(const Duration(days: 12)), now),
      'Last seen 12 days ago',
    );

    // Mute hides from Due; Clear only from inbox.
    await db.setRecallMuted(stale, true);
    expect(await db.isRecallMuted(stale), isTrue);
    due = await db.getRecallDueClients(now: now);
    expect(due.map((e) => e.client.id), isNot(contains(stale)));
    expect(
      computeRecallDue(
        clients: await db.watchClients().first,
        appointments: await db.select(db.appointments).get(),
        notes: await db.select(db.notes).get(),
        recallDays: 7,
        now: now,
        mutedClientIds: {stale},
      ).map((e) => e.client.id),
      isNot(contains(stale)),
    );

    await db.setRecallMuted(stale, false);
    await db.clearRecallInboxItem(stale);
    due = await db.getRecallDueClients(now: now);
    expect(due.map((e) => e.client.id), contains(stale));
    final inbox = await db.getRecallInboxClients(now: now);
    expect(inbox.map((e) => e.client.id), isNot(contains(stale)));
  });

  test('client search matches name phone email; recent order + cap', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final ada = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
      phone: '9123 4567',
      email: 'ada@example.com',
    );
    final grace = await db.insertClient(
      firstName: 'Grace',
      lastName: 'Hopper',
      phone: '555',
      email: 'grace@navy.mil',
    );
    final all = await db.watchClients().first;

    expect(filterClients(all, 'lovelace').single.id, ada);
    expect(filterClients(all, '9123').single.id, ada);
    expect(filterClients(all, 'navy.mil').single.id, grace);
    expect(filterClients(all, 'zzz'), isEmpty);

    await db.touchRecentClient(ada);
    await db.touchRecentClient(grace);
    await db.touchRecentClient(ada);
    expect(await db.watchRecentClientIds().first, [ada, grace]);

    for (var i = 0; i < AppDatabase.recentClientLimit + 2; i++) {
      final id = await db.insertClient(
        firstName: 'C$i',
        lastName: 'Client',
      );
      await db.touchRecentClient(id);
    }
    final recent = await db.watchRecentClientIds().first;
    expect(recent, hasLength(AppDatabase.recentClientLimit));
    expect(clientsInIdOrder(await db.watchClients().first, recent), hasLength(AppDatabase.recentClientLimit));
  });

  test('stickyLetterAtOffset returns one letter, never a stack', () {
    const sections = [
      (letter: 'B', count: 1),
      (letter: 'C', count: 1),
      (letter: 'J', count: 2),
    ];
    final bEnd = kAlphaLetterHeaderHeight + kAlphaClientRowHeight;
    final cEnd = bEnd + kAlphaLetterHeaderHeight + kAlphaClientRowHeight;
    expect(stickyLetterAtOffset(sections, 0), 'B');
    expect(stickyLetterAtOffset(sections, bEnd - 0.1), 'B');
    expect(stickyLetterAtOffset(sections, bEnd), 'C');
    expect(stickyLetterAtOffset(sections, cEnd), 'J');
    expect(stickyLetterAtOffset(sections, cEnd + 50), 'J');
  });

  test('stickyLetterAtOffset treats Pinned as one leading section', () {
    const sections = [
      (letter: kPinnedSectionLabel, count: 2),
      (letter: 'H', count: 1),
      (letter: 'L', count: 1),
    ];
    final pinnedEnd = kAlphaLetterHeaderHeight +
        2 * kAlphaClientRowHeight +
        kAlphaClientDividerHeight;
    expect(stickyLetterAtOffset(sections, 0), kPinnedSectionLabel);
    expect(stickyLetterAtOffset(sections, pinnedEnd - 0.1), kPinnedSectionLabel);
    expect(stickyLetterAtOffset(sections, pinnedEnd), 'H');
  });

  test('pin clients + letter groups + deleteClient scrub', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final ada = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final grace = await db.insertClient(
      firstName: 'Grace',
      lastName: 'Hopper',
    );
    final zed = await db.insertClient(
      firstName: 'Zed',
      lastName: '9nine',
    );

    final sorted = await db.watchClients().first;
    final groups = groupClientsByLetter(sorted);
    expect(groups.map((g) => g.letter), ['#', 'H', 'L']);
    expect(clientSectionLetter(sorted.firstWhere((c) => c.id == zed)), '#');

    final sections = [
      for (final g in groups) (letter: g.letter, count: g.clients.length),
    ];
    // One letter at a time — past `#` (1 client) lands on H, not a B/C/J stack.
    final afterHash = kAlphaLetterHeaderHeight + kAlphaClientRowHeight;
    expect(stickyLetterAtOffset(sections, 0), '#');
    expect(stickyLetterAtOffset(sections, afterHash), 'H');
    expect(
      stickyLetterAtOffset(
        sections,
        afterHash +
            kAlphaLetterHeaderHeight +
            kAlphaClientRowHeight,
      ),
      'L',
    );

    await db.setClientsPinned([ada, grace], true);
    expect(await db.getPinnedClientIds(), [grace, ada]);
    await db.setClientsPinned([ada], false);
    expect(await db.getPinnedClientIds(), [grace]);

    await db.touchRecentClient(grace);
    await db.setRecallMuted(grace, true);
    await db.insertAppointment(
      clientId: grace,
      startsAt: DateTime(2026, 1, 1, 10),
    );
    await db.deleteClient(grace);
    final gone = await db.getClient(grace);
    expect(gone?.deletedAt, isNotNull);
    expect(await db.watchClients().first, isNot(contains(gone)));
    expect(await db.getPinnedClientIds(), isEmpty);
    expect(await db.watchRecentClientIds().first, isEmpty);
    expect(await db.getRecallMutedIds(), isEmpty);
    final appts = await db.select(db.appointments).get();
    expect(appts, hasLength(1));
    expect(appts.single.deletedAt, isNotNull);
  });

  testWidgets('Clients tab search, recent, pinned section, letter headers', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final ada = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
      phone: '111',
    );
    await db.insertClient(firstName: 'Grace', lastName: 'Hopper');
    await db.touchRecentClient(ada);
    await db.setClientsPinned([ada], true);

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: const MaterialApp(home: ClientsScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Search name, phone, or email'), findsOneWidget);
    expect(find.text('All'), findsOneWidget);
    expect(find.textContaining('Due'), findsOneWidget);
    expect(find.text('RECENT'), findsOneWidget);
    expect(find.text(kPinnedSectionLabel), findsOneWidget);
    expect(find.text('PINNED'), findsOneWidget);
    expect(find.byIcon(Icons.push_pin), findsOneWidget);
    expect(find.text('AL'), findsWidgets); // Ada Lovelace initials avatar
    // In-list A–Z letters only (one scroll sticky overlay, not N pinned headers).
    expect(find.text('H'), findsOneWidget);
    expect(find.text('L'), findsOneWidget);
    // Recent chip + pinned row + A–Z row (not three full A–Z copies).
    expect(find.text('Ada Lovelace'), findsNWidgets(3));

    await tester.enterText(find.byType(TextField), 'hopper');
    await tester.pump();
    expect(find.text('RECENT'), findsNothing);
    expect(find.text(kPinnedSectionLabel), findsNothing);
    expect(find.text('Grace Hopper'), findsOneWidget);
    expect(find.text('Ada Lovelace'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  test('dark mode setting persists via Drift prefs', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    expect(await db.getDarkModeEnabled(), isFalse);
    await db.setDarkModeEnabled(true);
    expect(await db.getDarkModeEnabled(), isTrue);
    expect(await db.watchDarkModeEnabled().first, isTrue);
    await db.setDarkModeEnabled(false);
    expect(await db.getDarkModeEnabled(), isFalse);
    // Device-local — must not ride org settings sync onto other clients.
    expect(AppDatabase.isCloudSyncedSetting(AppDatabase.themeModeKey), isFalse);
  });

  test('timezoneLabel appends standard GMT offset', () {
    expect(
      AppDatabase.timezoneLabel('Asia/Hong_Kong'),
      'Asia/Hong Kong +8:00 GMT',
    );
    expect(AppDatabase.timezoneLabel('UTC'), 'UTC +0:00 GMT');
    expect(
      AppDatabase.timezoneLabel('America/Los_Angeles'),
      'America/Los Angeles -8:00 GMT',
    );
    expect(AppDatabase.timezoneLabel('Etc/Unknown'), 'Etc/Unknown');
  });

  test('default appointment minutes normalize to allowed set', () async {
    expect(AppDatabase.normalizeAppointmentMinutes(30), 30);
    expect(AppDatabase.normalizeAppointmentMinutes(45), 45);
    expect(AppDatabase.normalizeAppointmentMinutes(60), 60);
    expect(AppDatabase.normalizeAppointmentMinutes(90), 90);
    expect(AppDatabase.normalizeAppointmentMinutes(120), 120);
    expect(AppDatabase.normalizeAppointmentMinutes(75), 60);
    expect(AppDatabase.normalizeAppointmentMinutes(0), 30);

    expect(AppDatabase.snapAppointmentDuration(30), 30);
    expect(AppDatabase.snapAppointmentDuration(45), 45);
    expect(AppDatabase.snapAppointmentDuration(60), 60);
    expect(AppDatabase.snapAppointmentDuration(90), 90);
    expect(AppDatabase.snapAppointmentDuration(120), 120);
    expect(AppDatabase.snapAppointmentDuration(75), 60);
    expect(AppDatabase.snapAppointmentDuration(100), 90);
    expect(AppDatabase.snapAppointmentDuration(0), 30);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.setSetting(AppDatabase.defaultAppointmentMinutesKey, '15');
    await db.ensureDefaults();
    expect(await db.getSetting(AppDatabase.defaultAppointmentMinutesKey), '30');
    expect(await db.getDefaultAppointmentMinutes(), 30);
  });

  test('settings defaults + backup JSON round-trip', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    expect(await db.getDefaultAppointmentMinutes(), 60);
    expect(await db.getClinicHoursStart(), '09:00');
    expect(await db.getClinicHoursEnd(), '18:00');
    expect(await db.getTimezone(), 'Asia/Hong_Kong');
    expect(await db.getRecallNotificationsEnabled(), isTrue);
    expect(await db.getApricotSyncEnabled(), isTrue);
    expect(await db.getDarkModeEnabled(), isFalse);

    await db.setClinicName('Pelvi Clinic');
    await db.setPractitionerName('Ada Practitioner');
    await db.setDefaultAppointmentMinutes(45);
    await db.setClinicHoursStart('08:30');
    await db.setClinicHoursEnd('17:00');
    await db.setTimezone('America/Toronto');
    await db.setRecallNotificationsEnabled(false);
    await db.setApricotSyncEnabled(false);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
      phone: '123',
    );
    final apptId = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 9),
    );
    final note = await db.getOrCreateNoteForAppointment(
      appointmentId: apptId,
      clientId: clientId,
      noteDate: DateTime(2026, 10, 28, 9),
    );
    await db.updateNoteSoap(
      id: note.id,
      subjective: 'pain',
      objective: 'rom',
      assessment: 'strain',
      plan: 'ice',
    );

    final json = encodeBackupJson(await buildBackupMap(db));
    final csv = await buildBackupCsv(db);
    expect(csv.clients, contains('Ada'));
    expect(csv.appointments, contains('$clientId'));
    expect(csv.notes, contains('pain'));

    // Wipe and restore into a fresh db.
    final other = AppDatabase(NativeDatabase.memory());
    addTearDown(other.close);
    await other.ensureDefaults();
    await other.setClinicName('Temp');
    await other.setPractitionerName('Temp');
    await other.insertClient(firstName: 'Temp', lastName: 'Client');

    await restoreBackupMap(other, decodeBackupJson(json));
    expect(await other.getClinicName(), 'Pelvi Clinic');
    expect(await other.getPractitionerName(), 'Ada Practitioner');
    expect(await other.getDefaultAppointmentMinutes(), 45);
    expect(await other.getClinicHoursStart(), '08:30');
    expect(await other.getTimezone(), 'America/Toronto');
    expect(await other.getRecallNotificationsEnabled(), isFalse);
    expect(await other.getApricotSyncEnabled(), isFalse);

    final clients = await other.watchClients().first;
    expect(clients, hasLength(1));
    expect(clients.first.firstName, 'Ada');
    expect(clients.first.id, clientId);

    final appts = await other.watchAppointmentsForClient(clientId).first;
    expect(appts, hasLength(1));
    expect(appts.first.id, apptId);

    final notes = await other.watchNotesForClient(clientId).first;
    expect(notes, hasLength(1));
    expect(notes.first.subjective, 'pain');

    expect(
      () => decodeBackupJson('{"format":"nope","version":1}'),
      throwsFormatException,
    );
  });

  testWidgets('note editor leaves loading after open', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Peter',
      lastName: 'Kwan',
    );
    final apptId = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 13, 50),
    );
    final note = await db.getOrCreateNoteForAppointment(
      appointmentId: apptId,
      clientId: clientId,
      noteDate: DateTime(2026, 10, 28, 13, 50),
    );

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: NoteEditorScreen(noteId: note.id),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Peter Kwan'), findsOneWidget);
    expect(find.text('Wed, 28 Oct 2026'), findsOneWidget);
    expect(find.text('Copy last note'), findsOneWidget);
    expect(find.byIcon(Icons.content_copy_outlined), findsOneWidget);
    expect(find.text('Blank'), findsOneWidget);
    expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
    expect(find.byTooltip('Choose template'), findsOneWidget);
    expect(find.text('Template'), findsNothing);
    expect(find.textContaining('Template:'), findsNothing);
    expect(find.text('Go to client profile'), findsNothing);
    expect(find.byTooltip('Client profile'), findsOneWidget);
    expect(find.byTooltip('Dictate'), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byType(OutlinedButton), findsOneWidget);
    expect(find.byType(FilledButton), findsOneWidget);

    await db.saveOrgTemplate(
      name: 'Evening review',
      description: 'Shared',
      fieldsJson: encodeTemplateFields([
        TemplateField(
          id: 'f1',
          section: SoapSection.subjective,
          label: 'Concerns',
        ),
      ]),
      createdBy: 'uid-a',
      createdByName: 'Ada',
    );
    await tester.tap(find.byTooltip('Choose template'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Evening review'), findsOneWidget);
    expect(find.text('Postnatal Check'), findsOneWidget);
    await tester.tap(find.text('Blank').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('profile appointments multi-delete mode', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final clientId = await db.insertClient(
      firstName: 'Ada',
      lastName: 'Lovelace',
    );
    final a1 = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 28, 9, 30),
    );
    final a2 = await db.insertAppointment(
      clientId: clientId,
      startsAt: DateTime(2026, 10, 29, 10),
    );

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: ClientProfileScreen(clientId: clientId),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.longPress(
      find.text(formatNoteDate(DateTime(2026, 10, 28, 9, 30))),
    );
    await tester.pumpAndSettle();

    expect(find.text('1 selected'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);

    await tester.tap(find.text(formatNoteDate(DateTime(2026, 10, 29, 10))));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 appointments?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Delete').last);
    await tester.pumpAndSettle();

    expect((await db.getAppointment(a1))?.deletedAt, isNotNull);
    expect((await db.getAppointment(a2))?.deletedAt, isNotNull);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('Edit details'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  test('recall due stream seeds late listeners', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    // First listener warms the cached broadcast (AppShell / Today).
    final first = await db.watchRecallDueClients().first;
    expect(first, isEmpty);

    // Second listener (notifications sheet) must not hang waiting for a
    // non-replaying broadcast emission.
    final second = await db
        .watchRecallDueClients()
        .timeout(const Duration(seconds: 2))
        .first;
    expect(second, isEmpty);
  });

  testWidgets('notifications sheet leaves loading after open', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    // Warm cached broadcast (AppShell), then open sheet as a late listener.
    db.watchRecallDueClients().listen((_) {}).cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          theme: pelviLightTheme(),
          home: Builder(
            builder: (context) {
              return Scaffold(
                body: TextButton(
                  onPressed: () => showNotificationsSheet(context),
                  child: const Text('Bell'),
                ),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('Bell'));
    await tester.pump(); // sheet route
    await tester.pump(); // microtask seed
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('No recalls due.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('notifications sheet shows bordered recall card + initials', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.ensureDefaults();

    final now = DateTime(2026, 11, 7, 12);
    final clientId = await db.insertClient(
      firstName: 'Susie',
      lastName: 'Rose',
    );
    await db.insertAppointment(
      clientId: clientId,
      startsAt: now.subtract(const Duration(days: 92)),
      status: AppointmentStatus.completed,
    );

    db.watchRecallDueClients().listen((_) {}).cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          theme: pelviLightTheme(),
          home: Builder(
            builder: (context) {
              return Scaffold(
                body: TextButton(
                  onPressed: () => showNotificationsSheet(context),
                  child: const Text('Bell'),
                ),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('Bell'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Recall · Susie Rose'), findsOneWidget);
    expect(find.text('SR'), findsOneWidget);
    expect(find.textContaining('Last seen'), findsOneWidget);
    final client = await db.getClient(clientId);
    expect(client, isNotNull);
    expect(clientInitials(client!), 'SR');

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('web profile edits client details in place', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1440, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final clientId = await db.insertClient(
      firstName: 'Stewie',
      lastName: 'Brown',
      phone: '11234951',
      email: 'peopeeep1@gmail.com',
      emergencyContact: 'Becca Chambers',
      notes: 'hello',
    );

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: ClientProfileScreen(clientId: clientId),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Edit Profile'), findsOneWidget);
    expect(find.text('Edit details'), findsOneWidget);
    expect(find.text('Stewie Brown'), findsWidgets);
    expect(find.text('New appointment'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    final readHeading =
        tester.getSize(find.byKey(const Key('client-profile-heading'))).height;
    final readCard =
        tester.getSize(find.byKey(const Key('client-identity-card'))).height;

    await tester.tap(find.text('Edit details'));
    await tester.pump();

    expect(
      tester.getSize(find.byKey(const Key('client-profile-heading'))).height,
      readHeading,
    );
    expect(
      tester.getSize(find.byKey(const Key('client-identity-card'))).height,
      readCard,
    );
    expect(find.textContaining('+852'), findsWidgets);

    expect(find.text('Edit client'), findsNothing);
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Save'), findsNWidgets(2));
    expect(find.text('New appointment'), findsOneWidget);
    expect(find.byType(PhoneField), findsOneWidget);
    expect(find.text('EMERGENCY PHONE'), findsOneWidget);
    expect(find.text('DIAGNOSIS (CURRENT)'), findsOneWidget);
    expect(find.text('DIAGNOSIS (PAST)'), findsOneWidget);
    expect(find.text('REMARKS'), findsOneWidget);
    expect(find.text('Appointments'), findsOneWidget);
    expect(find.text('Notes'), findsWidgets);
    expect(find.text('All history'), findsNothing);
    expect(find.text('Appointment and Notes'), findsNothing);
    expect(find.byType(TextField), findsNWidgets(9));

    await tester.enterText(find.byType(TextField).at(0), 'Stewart');
    await tester.tap(find.text('Cancel'));
    await tester.pump();

    expect(find.text('Edit details'), findsOneWidget);
    expect(find.text('Stewie Brown'), findsWidgets);
    expect((await db.getClient(clientId))!.firstName, 'Stewie');

    await tester.tap(find.text('Edit details'));
    await tester.pump();
    await tester.enterText(find.byType(TextField).at(0), '');
    await tester.tap(find.text('Save').first);
    await tester.pump();

    expect(find.text('Required'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect((await db.getClient(clientId))!.firstName, 'Stewie');

    await tester.enterText(find.byType(TextField).at(0), 'Stewart');
    await tester.enterText(find.byType(TextField).at(6), 'updated note');
    await tester.tap(find.text('Save').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Edit details'), findsOneWidget);
    expect(find.text('Stewart Brown'), findsWidgets);
    expect(find.text('updated note'), findsOneWidget);
    final saved = await db.getClient(clientId);
    expect(saved!.firstName, 'Stewart');
    expect(saved.notes, 'updated note');
    expect(saved.phone, '+85211234951');
    expect(saved.emergencyContact, 'Becca Chambers');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await db.close();
  });

  testWidgets('web profile appointment tap selects, edit opens from panel',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1440, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final clientId = await db.insertClient(
      firstName: 'Stewie',
      lastName: 'Brown',
    );
    final first = DateTime(2026, 11, 9, 14);
    final second = DateTime(2026, 10, 28, 16);
    await db.insertAppointment(clientId: clientId, startsAt: first);
    await db.insertAppointment(clientId: clientId, startsAt: second);

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: ClientProfileScreen(clientId: clientId),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('All history'), findsNothing);
    expect(find.text('Appointments'), findsOneWidget);
    expect(find.text('Appointment and Notes'), findsOneWidget);
    expect(find.text('Edit appointment'), findsOneWidget);
    expect(find.text('Selected'), findsOneWidget);
    expect(find.text('Save changes'), findsNothing);

    await tester.tap(find.text(formatNoteDate(second)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Save changes'), findsNothing);
    expect(find.text('Appointment and Notes'), findsOneWidget);
    expect(find.text('Edit appointment'), findsOneWidget);
    expect(find.text('Selected'), findsOneWidget);
    expect(
      find.textContaining(formatApptTime(second)),
      findsWidgets,
    );

    await tester.tap(find.text('Edit appointment'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Save changes'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await db.close();
  });

  testWidgets('template builder saves an org template once', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.setSetting(AppDatabase.syncBoundUidKey, 'uid-me');
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var backTaps = 0;
    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: MaterialApp(
          home: WebTemplateBuilder(
            initialName: 'Evening review',
            initialDescription: 'Short',
            seedPostnatal: false,
            onBackToLibrary: () => backTaps += 1,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Templates'), findsOneWidget);
    expect(find.text('Evening review'), findsWidgets);
    expect(find.text('Template builder'), findsOneWidget);
    expect(find.text('Draft'), findsOneWidget);
    expect(find.text('Save draft'), findsOneWidget);
    expect(find.text('Publish'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_left), findsNothing);
    await tester.tap(find.text('Templates'));
    await tester.pump();
    expect(backTaps, 1);
    expect(find.text('Sections'), findsOneWidget);
    expect(find.text('Add question'), findsNothing);
    expect(find.text('Preview'), findsNothing);
    expect(find.text('One prompt per SOAP section.'), findsOneWidget);
    expect(find.text('OUTLINE'), findsNothing);

    await tester.enterText(
      find.byType(TextField).at(1),
      'Evening concerns',
    );
    await tester.tap(find.text('Save draft'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Save draft'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final rows = await db.listOrgTemplates();
    expect(rows, hasLength(1));
    expect(rows.single.name, 'Evening review');
    expect(rows.single.description, 'Short');
    expect(rows.single.createdBy, 'uid-me');
    expect(rows.single.published, isFalse);
    expect(rows.single.syncStatus, RowSyncStatus.pending);
    expect(decodeTemplateFields(rows.single.fieldsJson), isNotEmpty);
    expect(find.text('Draft saved.'), findsOneWidget);

    await tester.tap(find.text('Publish'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect((await db.listOrgTemplates()).single.published, isTrue);
    // Chip flips to Published (desktop snack text is overlay-timing flaky here).
    expect(find.text('Published'), findsOneWidget);
    expect(find.text('Draft'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('template tabs separate own library from team copies',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.setSetting(AppDatabase.syncBoundUidKey, 'uid-me');
    await db.saveOrgTemplate(
      name: 'My review',
      description: 'Mine desc',
      fieldsJson: encodeTemplateFields([
        TemplateField(
          id: 'f1',
          section: SoapSection.subjective,
          label: 'Concerns',
        ),
      ]),
      createdBy: 'uid-me',
      createdByName: 'Ada',
      published: true,
    );
    await db.saveOrgTemplate(
      name: 'Their review',
      description: 'Theirs',
      fieldsJson: encodeTemplateFields([
        TemplateField(
          id: 'f2',
          section: SoapSection.plan,
          label: 'Plan',
        ),
      ]),
      createdBy: 'uid-other',
      createdByName: 'Bea',
      published: true,
    );
    await db.saveOrgTemplate(
      name: 'Their draft',
      description: 'Hidden from team',
      fieldsJson: encodeTemplateFields([
        TemplateField(
          id: 'f3',
          section: SoapSection.assessment,
          label: 'Secret',
        ),
      ]),
      createdBy: 'uid-other',
      createdByName: 'Bea',
      published: false,
    );
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      AppDatabaseProvider(
        database: db,
        syncEngine: const StubSyncEngine(),
        child: const MaterialApp(
          home: Scaffold(body: WebSoapTemplatesLibrary()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('All (5)'), findsOneWidget);
    expect(find.text('Published (4)'), findsOneWidget);
    expect(find.text('Drafts (1)'), findsOneWidget);
    expect(find.text("Your team's templates (1)"), findsOneWidget);
    expect(find.text('My review'), findsOneWidget);
    expect(find.text('Their review'), findsNothing);
    expect(find.text('Their draft'), findsNothing);
    expect(find.textContaining('Created by'), findsNothing);
    expect(find.text('Edit'), findsWidgets);
    expect(find.text('Edit draft'), findsNothing);
    // Own library: 4 builtins + 1 org row, all deletable.
    expect(find.text('Delete'), findsNWidgets(5));
    expect(find.text('Duplicate'), findsNothing);
    expect(find.text('Version 1'), findsNothing);
    final myRow = (await db.listOrgTemplates())
        .firstWhere((t) => t.name == 'My review');
    expect(
      find.text(
        'Last updated: ${formatNoteDate(myRow.updatedAt.toLocal())}',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('rename-${orgTemplateChoiceId(myRow.remoteId)}')),
      findsOneWidget,
    );

    await tester.tap(find.text('Drafts (1)'));
    await tester.pump();
    expect(find.text('DRAM'), findsOneWidget);
    expect(find.text('Postnatal Check'), findsNothing);
    expect(find.text('Published'), findsNothing);
    expect(find.text('Draft'), findsOneWidget);
    expect(find.text('Edit draft'), findsNothing);
    expect(find.text('Edit'), findsOneWidget);

    await tester.tap(find.text("Your team's templates (1)"));
    await tester.pump();

    expect(find.text('Their review'), findsOneWidget);
    expect(find.text('Their draft'), findsNothing);
    expect(find.text('My review'), findsNothing);
    expect(find.textContaining('Created by'), findsNothing);
    expect(find.text('Add'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(
      find.byKey(
        ValueKey(
          'rename-${orgTemplateChoiceId((await db.listOrgTemplates()).firstWhere((t) => t.name == 'Their review').remoteId)}',
        ),
      ),
      findsNothing,
    );

    await tester.tap(find.text('Add'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Added to your templates.'), findsOneWidget);
    final rows = await db.listOrgTemplates();
    expect(rows, hasLength(4));
    expect(
      rows.where((r) => r.createdBy == 'uid-me').map((r) => r.name),
      containsAll(['My review', 'Their review']),
    );
    expect(
      rows.where((r) => r.name == 'Their review' && r.createdBy == 'uid-me').single.published,
      isTrue,
    );

    await tester.tap(find.text('Published (5)'));
    await tester.pump();
    expect(find.text('Their review'), findsOneWidget);
    expect(find.text('My review'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

}
