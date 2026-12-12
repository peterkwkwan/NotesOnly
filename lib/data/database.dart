import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import 'appointment_overlap.dart';
import 'auth.dart';
import 'org.dart';
import 'recall.dart';
import 'remote_id.dart';
import 'sync.dart';

export 'recall.dart';

part 'database.g.dart';

/// Working draft overlay stored on a published [Template] row.
class TemplateDraftOverlay {
  const TemplateDraftOverlay({
    required this.name,
    required this.description,
    required this.fieldsJson,
  });

  final String name;
  final String description;
  final String fieldsJson;
}

String encodeTemplateDraftOverlay({
  required String name,
  required String description,
  required String fieldsJson,
}) {
  return jsonEncode({
    'name': name,
    'description': description,
    'fieldsJson': fieldsJson,
  });
}

TemplateDraftOverlay? decodeTemplateDraftOverlay(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) return null;
    return TemplateDraftOverlay(
      name: decoded['name']?.toString() ?? '',
      description: decoded['description']?.toString() ?? '',
      fieldsJson: decoded['fieldsJson']?.toString() ?? '[]',
    );
  } catch (_) {
    return null;
  }
}

bool templateHasPendingDraft(Template row) =>
    row.draftOverlayJson.trim().isNotEmpty;

/// Draft overlay when present; otherwise the live published / never-published body.
TemplateDraftOverlay templateWorkingCopy(Template row) {
  return decodeTemplateDraftOverlay(row.draftOverlayJson) ??
      TemplateDraftOverlay(
        name: row.name,
        description: row.description,
        fieldsJson: row.fieldsJson,
      );
}

/// Thrown when a create/update would overlap another appointment.
class AppointmentConflictException implements Exception {
  AppointmentConflictException(this.appointment, this.client);

  final Appointment appointment;
  final Client client;

  @override
  String toString() => 'AppointmentConflictException';
}

/// SQLite `trim(x, chars)` with Dart [String.trim] whitespace.
class _DartTrim extends Expression<String> {
  _DartTrim(this.expr);

  final Expression<String> expr;

  @override
  void writeInto(GenerationContext context) {
    context.buffer.write('trim(');
    expr.writeInto(context);
    context.buffer.write(', ');
    const Constant(AppDatabase._dartTrimChars).writeInto(context);
    context.buffer.write(')');
  }
}

Expression<bool> _sqlBlank(Expression<String> column) =>
    _DartTrim(column).equals('');

bool _sameDraftRows(
  List<({Note note, Client client})> a,
  List<({Note note, Client client})> b,
) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].note != b[i].note || a[i].client != b[i].client) return false;
  }
  return true;
}

/// Appointment lifecycle statuses for MVP.
enum AppointmentStatus {
  scheduled,
  completed,
  cancelled,
  noShow,
}

/// Live note lifecycle: draft working copy vs published snapshot marker.
enum NoteStatus {
  draft,
  published, // was finalized (same index)
}

/// Why a note_revisions row was created (intentional Save draft / Publish only).
enum NoteRevisionReason {
  saveDraft,
  publish,
}

/// Result of [AppDatabase.publishNote].
enum PublishNoteResult {
  published,
  noop,
  empty,
  missing,
}

/// Per-row cloud sync flag (Drift ↔ Firestore).
enum RowSyncStatus {
  synced,
  pending,
  error,
}

class Clients extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get remoteId => text().withDefault(const Constant(''))();
  TextColumn get firstName => text().withLength(min: 1, max: 120)();
  TextColumn get lastName => text().withLength(min: 1, max: 120)();
  TextColumn get phone => text().nullable()();
  TextColumn get email => text().nullable()();
  DateTimeColumn get joinDate => dateTime().nullable()();
  DateTimeColumn get birthday => dateTime().nullable()();
  TextColumn get emergencyContact => text().nullable()();
  TextColumn get emergencyContactPhone => text().nullable()();
  TextColumn get notes => text().nullable()();
  TextColumn get diagnosisCurrent => text().nullable()();
  TextColumn get diagnosisPast => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get syncStatus => intEnum<RowSyncStatus>()
      .withDefault(Constant(RowSyncStatus.pending.index))();
  DateTimeColumn get deletedAt => dateTime().nullable()();
}

class Appointments extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get remoteId => text().withDefault(const Constant(''))();
  IntColumn get clientId => integer().references(Clients, #id)();
  /// Booked practitioner. Empty until sync backfill on a pre-org row.
  TextColumn get practitionerUid => text().withDefault(const Constant(''))();
  DateTimeColumn get startsAt => dateTime()();
  DateTimeColumn get endsAt => dateTime().nullable()();
  IntColumn get status => intEnum<AppointmentStatus>()
      .withDefault(Constant(AppointmentStatus.scheduled.index))();
  TextColumn get notes => text().nullable()();
  /// Optional. Presets live in the form; empty stays null.
  TextColumn get visitReason => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get syncStatus => intEnum<RowSyncStatus>()
      .withDefault(Constant(RowSyncStatus.pending.index))();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  /// Google Calendar primary event id (one-way push). Null when unsynced.
  TextColumn get googleEventId => text().nullable()();
}

class Notes extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get remoteId => text().withDefault(const Constant(''))();
  IntColumn get clientId => integer().references(Clients, #id)();
  IntColumn get appointmentId =>
      integer().nullable().references(Appointments, #id)();
  /// Booked practitioner copied from the appointment (SOAP rules).
  TextColumn get practitionerUid => text().withDefault(const Constant(''))();
  DateTimeColumn get noteDate => dateTime()();
  TextColumn get subjective => text().withDefault(const Constant(''))();
  TextColumn get objective => text().withDefault(const Constant(''))();
  TextColumn get assessment => text().withDefault(const Constant(''))();
  TextColumn get plan => text().withDefault(const Constant(''))();
  /// Typed template answers envelope JSON (fields + answers). Empty for free-text notes.
  TextColumn get addendum => text().withDefault(const Constant(''))();
  /// Draft vs published (live note badge).
  IntColumn get status =>
      intEnum<NoteStatus>().withDefault(Constant(NoteStatus.draft.index))();
  /// Last publish time (product: publishedAt). Column name kept for sync.
  DateTimeColumn get finalizedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get syncStatus => intEnum<RowSyncStatus>()
      .withDefault(Constant(RowSyncStatus.pending.index))();
  DateTimeColumn get deletedAt => dateTime().nullable()();
}

/// Intentional SOAP snapshots (Save draft / Publish). Cap 5 live rows per note.
class NoteRevisions extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get remoteId => text().withDefault(const Constant(''))();
  /// Parent note Firestore id (stable across devices).
  TextColumn get noteRemoteId => text()();
  IntColumn get noteId => integer().references(Notes, #id)();
  /// Denormalized for Firestore rules (Admin cannot read SOAP).
  TextColumn get practitionerUid => text().withDefault(const Constant(''))();
  TextColumn get subjective => text().withDefault(const Constant(''))();
  TextColumn get objective => text().withDefault(const Constant(''))();
  TextColumn get assessment => text().withDefault(const Constant(''))();
  TextColumn get plan => text().withDefault(const Constant(''))();
  IntColumn get reason => intEnum<NoteRevisionReason>()();
  TextColumn get createdByUid => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  /// Equals createdAt on insert; bump on soft-delete for sync cursor.
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get syncStatus => intEnum<RowSyncStatus>()
      .withDefault(Constant(RowSyncStatus.pending.index))();
  DateTimeColumn get deletedAt => dateTime().nullable()();
}

/// Key/value settings (practitioner name, recall days, …).
class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get syncStatus => intEnum<RowSyncStatus>()
      .withDefault(Constant(RowSyncStatus.synced.index))();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

/// Clinic SOAP template. Shared with the org; [createdBy] is the author uid.
class Templates extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get remoteId => text().withDefault(const Constant(''))();
  TextColumn get name => text()();
  TextColumn get description => text().withDefault(const Constant(''))();

  /// JSON list of builder fields. Opaque to sync.
  TextColumn get fieldsJson => text().withDefault(const Constant('[]'))();
  TextColumn get createdBy => text().withDefault(const Constant(''))();

  /// shortcut: display name frozen at save, upgrade when memberships store names
  TextColumn get createdByName => text().withDefault(const Constant(''))();

  /// Teammates only see published templates; creator keeps drafts in own tabs.
  BoolColumn get published =>
      boolean().withDefault(const Constant(false))();

  /// Unpublished draft overlay on a published row. Empty = none.
  /// JSON: `{name, description, fieldsJson}`. Never-published drafts use the
  /// main columns instead; Save draft of published updates this in place.
  TextColumn get draftOverlayJson =>
      text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  IntColumn get syncStatus => intEnum<RowSyncStatus>()
      .withDefault(Constant(RowSyncStatus.pending.index))();
  DateTimeColumn get deletedAt => dateTime().nullable()();
}

@DriftDatabase(
  tables: [Clients, Appointments, Notes, NoteRevisions, Settings, Templates],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
      : super(executor ?? _openConnection());

  /// Fired after a local mutation that may need a cloud push.
  void Function()? onLocalChange;

  /// Fired after an appointment insert/update/delete for Google Calendar push.
  void Function(int appointmentId, {String? deleteGoogleEventId})?
      onAppointmentChanged;

  void _notifyDirty() => onLocalChange?.call();

  void _notifyAppointment(int id, {String? deleteGoogleEventId}) =>
      onAppointmentChanged?.call(id, deleteGoogleEventId: deleteGoogleEventId);

  @override
  int get schemaVersion => 14;

  /// True if [table] exists (half-applied migrate / never-created templates).
  Future<bool> hasSqliteTable(String table) async {
    final name = table.replaceAll('"', '');
    final rows = await customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = '$name'",
    ).get();
    return rows.isNotEmpty;
  }

  /// CREATE TABLE when [table] is not already there (half-applied migrate).
  Future<void> createTableIfMissing(
    Migrator m,
    TableInfo<Table, dynamic> table,
  ) async {
    if (await hasSqliteTable(table.actualTableName)) return;
    await m.createTable(table);
  }

  /// True if [column] already exists on [table] (for idempotent migrations).
  Future<bool> hasSqliteColumn(String table, String column) async {
    final rows = await customSelect('PRAGMA table_info("$table")').get();
    return rows.any((r) => r.read<String>('name') == column);
  }

  Future<void> _addColumnIfMissing(
    Migrator m,
    TableInfo<Table, dynamic> table,
    GeneratedColumn<Object> column,
  ) async {
    if (await hasSqliteColumn(table.actualTableName, column.name)) return;
    await m.addColumn(table, column);
  }

  /// ADD COLUMN for a Drift `dateTime().withDefault(currentDateAndTime)`.
  ///
  /// SQLite rejects non-constant defaults on ALTER TABLE ADD COLUMN, so we
  /// bake a literal unix-seconds default then stamp rows.
  Future<void> addDateTimeColumnConstDefault({
    required String table,
    required String column,
  }) async {
    if (await hasSqliteColumn(table, column)) return;
    final seconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    await customStatement(
      'ALTER TABLE "$table" ADD COLUMN "$column" INTEGER NOT NULL DEFAULT $seconds',
    );
    await customStatement('UPDATE "$table" SET "$column" = $seconds');
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) => m.createAll(),
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await _addColumnIfMissing(m, notes, notes.addendum);
          }
          if (from < 3) {
            await _addColumnIfMissing(m, clients, clients.notes);
          }
          if (from < 4) {
            await _addColumnIfMissing(
              m,
              clients,
              clients.emergencyContactPhone,
            );
          }
          if (from < 5) {
            // Idempotent: a crashed prior run may have added some columns
            // without bumping user_version.
            await _addColumnIfMissing(m, clients, clients.remoteId);
            await _addColumnIfMissing(m, clients, clients.syncStatus);
            await _addColumnIfMissing(m, clients, clients.deletedAt);
            await _addColumnIfMissing(m, appointments, appointments.remoteId);
            await _addColumnIfMissing(m, appointments, appointments.syncStatus);
            await _addColumnIfMissing(m, appointments, appointments.deletedAt);
            await _addColumnIfMissing(m, notes, notes.remoteId);
            await _addColumnIfMissing(m, notes, notes.syncStatus);
            await _addColumnIfMissing(m, notes, notes.deletedAt);
            // Not m.addColumn: currentDateAndTime is non-constant (SQLite forbid).
            await addDateTimeColumnConstDefault(
              table: 'settings',
              column: 'updated_at',
            );
            await _addColumnIfMissing(m, settings, settings.syncStatus);
            await _addColumnIfMissing(m, settings, settings.deletedAt);

            final now = DateTime.now();
            for (final c in await select(clients).get()) {
              if (c.remoteId.isNotEmpty) continue;
              await (update(clients)..where((t) => t.id.equals(c.id))).write(
                ClientsCompanion(
                  remoteId: Value(newRemoteId()),
                  syncStatus: const Value(RowSyncStatus.pending),
                  updatedAt: Value(now),
                ),
              );
            }
            for (final a in await select(appointments).get()) {
              if (a.remoteId.isNotEmpty) continue;
              await (update(appointments)..where((t) => t.id.equals(a.id)))
                  .write(
                AppointmentsCompanion(
                  remoteId: Value(newRemoteId()),
                  syncStatus: const Value(RowSyncStatus.pending),
                  updatedAt: Value(now),
                ),
              );
            }
            for (final n in await select(notes).get()) {
              if (n.remoteId.isNotEmpty) continue;
              await (update(notes)..where((t) => t.id.equals(n.id))).write(
                NotesCompanion(
                  remoteId: Value(newRemoteId()),
                  syncStatus: const Value(RowSyncStatus.pending),
                  updatedAt: Value(now),
                ),
              );
            }
            for (final s in await select(settings).get()) {
              // Re-mark cloud settings pending only when still default-synced
              // after a half-applied migrate; skip if already pending/error.
              if (s.syncStatus != RowSyncStatus.synced) continue;
              if (!isCloudSyncedSetting(s.key)) continue;
              await (update(settings)..where((t) => t.key.equals(s.key))).write(
                SettingsCompanion(
                  updatedAt: Value(now),
                  syncStatus: const Value(RowSyncStatus.pending),
                ),
              );
            }
          }
          if (from < 6) {
            await _addColumnIfMissing(
              m,
              appointments,
              appointments.practitionerUid,
            );
            await _addColumnIfMissing(m, notes, notes.practitionerUid);
          }
          if (from < 7) {
            await createTableIfMissing(m, templates);
          }
          if (from < 8) {
            // Local Drift ints → remoteIds so org settings can mirror pins.
            await rewritePinnedClientIdsToRemoteIds();
          }
          if (from < 9) {
            await _addColumnIfMissing(
              m,
              appointments,
              appointments.googleEventId,
            );
          }
          if (from < 10) {
            await createTableIfMissing(m, noteRevisions);
          }
          if (from < 11) {
            await _addColumnIfMissing(m, templates, templates.published);
            // Existing org templates were clinic-visible; keep them published.
            await customStatement(
              'UPDATE templates SET published = 1 WHERE deleted_at IS NULL',
            );
          }
          if (from < 12) {
            await _addColumnIfMissing(
              m,
              templates,
              templates.draftOverlayJson,
            );
          }
          if (from < 13) {
            await _addColumnIfMissing(m, clients, clients.diagnosisCurrent);
            await _addColumnIfMissing(m, clients, clients.diagnosisPast);
          }
          if (from < 14) {
            await _addColumnIfMissing(m, appointments, appointments.visitReason);
          }
        },
      );

  /// Org clinic label (Practice settings). Cloud-synced; owner/admin also push orgs.name.
  static const clinicNameKey = 'clinic_name';
  /// Signed-in user's display name (Account settings). Session copy, local-only.
  /// Also written under [practitionerNameKeyFor] (wipe-surviving + cloud-synced).
  static const practitionerNameKey = 'practitioner_name';
  /// Per-uid display name: kept across clinic wipe and mirrored to org settings.
  static String practitionerNameKeyFor(String uid) => 'practitioner_name__$uid';
  static bool isPractitionerNameSetting(String key) =>
      key == practitionerNameKey || key.startsWith('practitioner_name__');
  static const recallDaysKey = 'recall_days';
  static const defaultRecallDays = '30';
  static const defaultAppointmentMinutesKey = 'default_appointment_minutes';
  /// Per-uid default duration (cloud-synced); org key is fallback only.
  static String defaultAppointmentMinutesKeyFor(String uid) =>
      'default_appointment_minutes__$uid';
  static const defaultAppointmentMinutes = '60';
  /// Allowed practice-default appointment lengths (minutes).
  static const allowedAppointmentMinutes = <int>[30, 45, 60, 90, 120];
  /// Per-appointment duration choices on New/Edit booking forms.
  static const appointmentDurationChoices = <int>[30, 45, 60, 90, 120];
  /// Clinic visit-reason names and prices. Owner/admin edit.
  static const visitReasonTemplatesKey = 'visit_reason_templates';
  /// Org-wide practitioner payout as % of visit billable (0–100).
  /// Unset/empty → 100 so calendar totals match full billable.
  static const practitionerPayoutPercentKey = 'practitioner_payout_percent';
  static const defaultPractitionerPayoutPercent = 100;
  static const clinicHoursStartKey = 'clinic_hours_start';
  static const clinicHoursEndKey = 'clinic_hours_end';
  static const defaultClinicHoursStart = '09:00';
  static const defaultClinicHoursEnd = '18:00';
  static const timezoneKey = 'timezone';
  /// Display/label only — wall clock still uses device local.
  static const defaultTimezone = 'Asia/Hong_Kong';
  /// Common clinic cities/regions for the timezone dropdown.
  static const commonTimezones = <String>[
    'Asia/Hong_Kong',
    'Asia/Macau',
    'Asia/Shanghai',
    'Asia/Singapore',
    'Asia/Tokyo',
    'Asia/Seoul',
    'Australia/Sydney',
    'Pacific/Auckland',
    'Europe/London',
    'Europe/Paris',
    'America/New_York',
    'America/Toronto',
    'America/Chicago',
    'America/Denver',
    'America/Los_Angeles',
    'America/Vancouver',
    'UTC',
  ];

  // shortcut: standard (non-DST) offsets only; add timezone package if labels must track DST
  static const _timezoneOffsets = <String, Duration>{
    'Asia/Hong_Kong': Duration(hours: 8),
    'Asia/Macau': Duration(hours: 8),
    'Asia/Shanghai': Duration(hours: 8),
    'Asia/Singapore': Duration(hours: 8),
    'Asia/Tokyo': Duration(hours: 9),
    'Asia/Seoul': Duration(hours: 9),
    'Australia/Sydney': Duration(hours: 10),
    'Pacific/Auckland': Duration(hours: 12),
    'Europe/London': Duration.zero,
    'Europe/Paris': Duration(hours: 1),
    'America/New_York': Duration(hours: -5),
    'America/Toronto': Duration(hours: -5),
    'America/Chicago': Duration(hours: -6),
    'America/Denver': Duration(hours: -7),
    'America/Los_Angeles': Duration(hours: -8),
    'America/Vancouver': Duration(hours: -8),
    'UTC': Duration.zero,
  };

  /// Dropdown label for an IANA id (stored value unchanged). e.g. `Asia/Hong Kong +8:00 GMT`.
  static String timezoneLabel(String iana) {
    final name = iana.replaceAll('_', ' ');
    final offset = _timezoneOffsets[iana];
    if (offset == null) return name;
    final total = offset.inMinutes;
    final sign = total >= 0 ? '+' : '-';
    final abs = total.abs();
    final h = abs ~/ 60;
    final m = abs % 60;
    return '$name $sign$h:${m.toString().padLeft(2, '0')} GMT';
  }

  /// Nearest value in [allowed] (ties → 60 when present, else first).
  static int snapToAllowedMinutes(int minutes, List<int> allowed) {
    if (allowed.contains(minutes)) return minutes;
    var best = allowed.contains(60) ? 60 : allowed.first;
    var bestDist = 1 << 30;
    for (final option in allowed) {
      final d = (option - minutes).abs();
      if (d < bestDist || (d == bestDist && option == 60)) {
        bestDist = d;
        best = option;
      }
    }
    return best;
  }

  /// Maps any stored minutes value onto [allowedAppointmentMinutes] (nearest; ties → 60).
  static int normalizeAppointmentMinutes(int minutes) =>
      snapToAllowedMinutes(minutes, allowedAppointmentMinutes);

  /// Maps a length onto [appointmentDurationChoices] (nearest; ties → 60).
  static int snapAppointmentDuration(int minutes) =>
      snapToAllowedMinutes(minutes, appointmentDurationChoices);
  static const recallNotificationsKey = 'recall_notifications_enabled';
  static const defaultRecallNotifications = '1';
  /// Amber Health: push appointments/notes to Apricot. Unset → on.
  static const apricotSyncEnabledKey = 'apricot_sync_enabled';
  static const defaultApricotSyncEnabled = '1';
  /// `light` | `dark` — Account Settings toggle; default light.
  static const themeModeKey = 'theme_mode';
  static const defaultThemeMode = 'light';
  /// Comma-separated client ids with recalls muted (hidden from Due + bell).
  static const recallMutedIdsKey = 'recall_muted_client_ids';
  /// Comma-separated client ids cleared from the notifications inbox.
  static const recallClearedIdsKey = 'recall_cleared_client_ids';
  /// Comma-separated client ids, most recently opened first.
  static const recentClientIdsKey = 'recent_client_ids';
  static const recentClientLimit = 8;
  /// Comma-separated built-in SOAP template ids removed from the library.
  static const hiddenBuiltinTemplateIdsKey = 'hidden_builtin_template_ids';
  /// Comma-separated pinned client [Clients.remoteId]s (most recently pinned
  /// first). Cloud-synced via org settings so desktop ↔ mobile share pins.
  /// Legacy local Drift ints are still accepted on read and rewritten on write.
  static const pinnedClientIdsKey = 'pinned_client_ids';

  /// Firebase Auth uid this local book is bound to (account-switch guard).
  static const syncBoundUidKey = 'sync_bound_uid';
  static const syncLastSuccessKey = 'sync_last_success';
  /// Active clinic. Local-only; the whole Drift file is that org.
  static const activeOrgIdKey = 'sync_active_org_id';
  /// Comma-separated [OrgRole] names for the signed-in member.
  static const activeOrgRolesKey = 'sync_org_roles';
  /// One-shot copy from `users/{uid}` into the org.
  static const legacyImportedKey = 'sync_legacy_imported';
  /// One-shot clear of [syncCursorKey](`clients`) after the shared-import
  /// `updatedAt > cursor` stall (many rows, one timestamp).
  /// Value is [syncPullMarker] once the catch-up has been scheduled.
  static const clientsCursorResetV1Key = 'sync_clients_cursor_reset_v1';
  static String syncCursorKey(String collection) => 'sync_cursor_$collection';

  /// Opt-in: push my appointments to Google primary calendar (device-local).
  static const googleCalendarSyncEnabledKey = 'sync_google_calendar_enabled';
  /// `connected` | `needs_permission` | `error` | empty.
  static const googleCalendarSyncStatusKey = 'sync_google_calendar_status';
  static const googleCalendarLastOkKey = 'sync_google_calendar_last_ok';
  static const googleCalendarLastErrorKey = 'sync_google_calendar_last_error';
  /// JSON outbox: `[{remoteId,op,attempts,nextAttemptAt,googleEventId?}]`.
  static const googleCalendarOutboxKey = 'sync_google_calendar_outbox';

  /// Settings that mirror to Firestore (excludes device-local id lists + sync meta).
  static bool isCloudSyncedSetting(String key) {
    if (key.startsWith('sync_')) return false;
    // Session copy stays device-local; per-uid key mirrors to org settings so
    // the home gate can skip “What should we call you?” after wipe / new device.
    if (key == practitionerNameKey) return false;
    const localOnly = {
      recentClientIdsKey,
      recallMutedIdsKey,
      recallClearedIdsKey,
      // Device chrome — not an org preference (sync was flipping other devices).
      themeModeKey,
    };
    return !localOnly.contains(key);
  }

  static QueryExecutor _openConnection() {
    return driftDatabase(
      name: 'pelvi_crm',
      web: DriftWebOptions(
        sqlite3Wasm: Uri.parse('sqlite3.wasm'),
        driftWorker: Uri.parse('drift_worker.js'),
      ),
    );
  }

  Future<String?> getSetting(String key) async {
    final row = await (select(settings)..where((t) => t.key.equals(key)))
        .getSingleOrNull();
    return row?.value;
  }

  Stream<String?> watchSetting(String key) {
    return (select(settings)..where((t) => t.key.equals(key)))
        .watch()
        .map((rows) => rows.isEmpty ? null : rows.first.value);
  }

  Future<void> setSetting(String key, String value) async {
    final cloud = isCloudSyncedSetting(key);
    await into(settings).insertOnConflictUpdate(
      SettingsCompanion.insert(
        key: key,
        value: value,
        updatedAt: Value(DateTime.now()),
        syncStatus: Value(
          cloud ? RowSyncStatus.pending : RowSyncStatus.synced,
        ),
      ),
    );
    if (cloud) _notifyDirty();
  }

  Future<String?> getClinicName() => getSetting(clinicNameKey);

  Future<void> setClinicName(String name) =>
      setSetting(clinicNameKey, name.trim());

  Stream<String?> watchClinicName() {
    return (select(settings)..where((t) => t.key.equals(clinicNameKey)))
        .watch()
        .map((rows) => rows.isEmpty ? null : rows.first.value);
  }

  /// Prefer the per-uid copy; fall back to the session [practitionerNameKey]
  /// only when resolving the signed-in practitioner (or when [uid] is omitted).
  /// Pass [uid] when [syncBoundUidKey] may not be set yet (post sign-in gate).
  Future<String?> getPractitionerName({String? uid}) async {
    final bound = await getSetting(syncBoundUidKey);
    final explicit = uid != null && uid.isNotEmpty;
    final id = explicit ? uid : bound;
    if (id != null && id.isNotEmpty) {
      final scoped = (await getSetting(practitionerNameKeyFor(id)))?.trim();
      if (scoped != null && scoped.isNotEmpty) return scoped;
    }
    // Session key is the signed-in name only — never another practitioner's.
    final lookingUpSelf =
        !explicit || (bound != null && bound.isNotEmpty && uid == bound);
    if (!lookingUpSelf) return null;
    final legacy = (await getSetting(practitionerNameKey))?.trim();
    if (legacy == null || legacy.isEmpty) return null;
    return legacy;
  }

  /// Writes the session key and, when a uid is known, the wipe-surviving copy.
  Future<void> setPractitionerName(String name, {String? uid}) async {
    final trimmed = name.trim();
    final id = (uid != null && uid.isNotEmpty)
        ? uid
        : await getSetting(syncBoundUidKey);
    if (id != null && id.isNotEmpty) {
      await setSetting(practitionerNameKeyFor(id), trimmed);
    }
    await setSetting(practitionerNameKey, trimmed);
  }

  /// After sign-in, copy the wipe-surviving / cloud-pulled name into the session key.
  Future<void> rehydratePractitionerNameForUid(String uid) async {
    if (uid.isEmpty) return;
    final scoped = (await getSetting(practitionerNameKeyFor(uid)))?.trim() ?? '';
    if (scoped.isEmpty) return;
    final session = (await getSetting(practitionerNameKey))?.trim() ?? '';
    if (session == scoped) return;
    await setSetting(practitionerNameKey, scoped);
  }

  /// One-shot: queue a pre-cloud local per-uid name for Firestore push.
  Future<void> mirrorPractitionerNameToCloudOnce(String uid) async {
    if (uid.isEmpty) return;
    final marker = 'sync_practitioner_name_cloud_v1__$uid';
    if (await getSetting(marker) == '1') return;
    final key = practitionerNameKeyFor(uid);
    final row = await (select(settings)..where((t) => t.key.equals(key)))
        .getSingleOrNull();
    if (row != null &&
        row.value.trim().isNotEmpty &&
        row.syncStatus != RowSyncStatus.pending.index) {
      await (update(settings)..where((t) => t.key.equals(key))).write(
        const SettingsCompanion(syncStatus: Value(RowSyncStatus.pending)),
      );
      _notifyDirty();
    }
    await setSetting(marker, '1');
  }

  Future<int> getRecallDays() async {
    final raw = await getSetting(recallDaysKey);
    return int.tryParse(raw ?? defaultRecallDays) ?? 30;
  }

  /// [days] `0` = Never (recalls off). Positive = window length.
  Future<void> setRecallDays(int days) async {
    final clamped = days < 0 ? 0 : days;
    await setSetting(recallDaysKey, '$clamped');
  }

  /// Practitioner share of billable (0–100). Unset → 100.
  static int parsePractitionerPayoutPercent(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return defaultPractitionerPayoutPercent;
    final n = int.tryParse(trimmed);
    if (n == null) return defaultPractitionerPayoutPercent;
    if (n < 0) return 0;
    if (n > 100) return 100;
    return n;
  }

  Future<int> getPractitionerPayoutPercent() async {
    return parsePractitionerPayoutPercent(
      await getSetting(practitionerPayoutPercentKey),
    );
  }

  Future<void> setPractitionerPayoutPercent(int percent) async {
    final clamped = percent < 0 ? 0 : (percent > 100 ? 100 : percent);
    await setSetting(practitionerPayoutPercentKey, '$clamped');
  }

  Stream<int> watchPractitionerPayoutPercent() {
    return watchSetting(practitionerPayoutPercentKey)
        .map(parsePractitionerPayoutPercent);
  }

  Stream<int>? _recallDaysStream;

  Stream<int> watchRecallDays() {
    return _recallDaysStream ??= (select(settings)
          ..where((t) => t.key.equals(recallDaysKey)))
        .watch()
        .map((rows) {
          final raw = rows.isEmpty ? null : rows.first.value;
          return int.tryParse(raw ?? defaultRecallDays) ?? 30;
        })
        .asBroadcastStream();
  }

  Stream<List<RecallDueEntry>>? _recallDueStream;
  List<RecallDueEntry>? _lastRecallDue;
  final _recallDueSubs = <StreamSubscription<Object?>>[];

  /// Seen clients with no non-cancelled appointment/note inside the recall window.
  ///
  /// Cached broadcast that seeds each new listener with the latest list —
  /// a plain broadcast (no replay) left the Today bell sheet spinning forever.
  Stream<List<RecallDueEntry>> watchRecallDueClients() {
    if (_recallDueStream != null) return _recallDueStream!;
    final controller = StreamController<List<RecallDueEntry>>.broadcast();
    var emitting = false;
    var queued = false;

    Future<void> emit() async {
      if (emitting) {
        queued = true;
        return;
      }
      emitting = true;
      do {
        queued = false;
        try {
          final due = await getRecallDueClients();
          _lastRecallDue = due;
          if (!controller.isClosed) controller.add(due);
        } catch (e, st) {
          if (!controller.isClosed) controller.addError(e, st);
        }
      } while (queued);
      emitting = false;
    }

    void ping() => emit();
    _recallDueSubs.addAll([
      select(clients).watch().listen((_) => ping()),
      select(appointments).watch().listen((_) => ping()),
      select(notes).watch().listen((_) => ping()),
      (select(settings)..where((t) => t.key.equals(recallDaysKey)))
          .watch()
          .listen((_) => ping()),
      (select(settings)..where((t) => t.key.equals(recallMutedIdsKey)))
          .watch()
          .listen((_) => ping()),
      (select(settings)..where((t) => t.key.equals(recallClearedIdsKey)))
          .watch()
          .listen((_) => ping()),
    ]);

    _recallDueStream = Stream<List<RecallDueEntry>>.multi((multi) {
      final last = _lastRecallDue;
      if (last != null) {
        // Microtask: sync add during StreamBuilder.subscribe → setState-in-build.
        scheduleMicrotask(() {
          if (!multi.isClosed) multi.add(last);
        });
      } else {
        emit();
      }
      final sub = controller.stream.listen(
        multi.add,
        onError: multi.addError,
        onDone: multi.close,
      );
      multi.onCancel = sub.cancel;
    }, isBroadcast: true);
    return _recallDueStream!;
  }

  Future<List<RecallDueEntry>> getRecallDueClients({DateTime? now}) async {
    final clientsList = await (select(clients)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([
            (t) => OrderingTerm.asc(t.lastName),
            (t) => OrderingTerm.asc(t.firstName),
          ]))
        .get();
    final appts =
        await (select(appointments)..where((t) => t.deletedAt.isNull())).get();
    final notesList =
        await (select(notes)..where((t) => t.deletedAt.isNull())).get();
    final days = await getRecallDays();
    final muted = await getRecallMutedIds();
    return computeRecallDue(
      clients: clientsList,
      appointments: appts,
      notes: notesList,
      recallDays: days,
      now: now ?? DateTime.now(),
      mutedClientIds: muted,
    );
  }

  /// Due recalls minus cleared inbox items (Today bell + Notifications sheet).
  Future<List<RecallDueEntry>> getRecallInboxClients({DateTime? now}) async {
    final due = await getRecallDueClients(now: now);
    final cleared = await getRecallClearedIds();
    if (cleared.isEmpty) return due;
    return [for (final e in due) if (!cleared.contains(e.client.id)) e];
  }

  /// Inbox list; replays via [watchRecallDueClients] (cleared key also pings due).
  Stream<List<RecallDueEntry>> watchRecallInboxClients() {
    return watchRecallDueClients().asyncMap((due) async {
      final cleared = await getRecallClearedIds();
      if (cleared.isEmpty) return due;
      return [for (final e in due) if (!cleared.contains(e.client.id)) e];
    });
  }

  static Set<int> parseIdSet(String? raw) =>
      parseRecentClientIds(raw).toSet();

  Future<Set<int>> getRecallMutedIds() async =>
      parseIdSet(await getSetting(recallMutedIdsKey));

  Future<Set<int>> getRecallClearedIds() async =>
      parseIdSet(await getSetting(recallClearedIdsKey));

  Future<bool> isRecallMuted(int clientId) async =>
      (await getRecallMutedIds()).contains(clientId);

  Stream<bool> watchRecallMuted(int clientId) {
    return (select(settings)..where((t) => t.key.equals(recallMutedIdsKey)))
        .watch()
        .map((rows) {
          final raw = rows.isEmpty ? null : rows.first.value;
          return parseIdSet(raw).contains(clientId);
        });
  }

  Stream<Set<int>> watchRecallMutedIds() {
    return (select(settings)..where((t) => t.key.equals(recallMutedIdsKey)))
        .watch()
        .map((rows) {
          final raw = rows.isEmpty ? null : rows.first.value;
          return parseIdSet(raw);
        });
  }

  Future<void> setRecallMuted(int clientId, bool muted) async {
    final ids = Set<int>.of(await getRecallMutedIds());
    if (muted) {
      ids.add(clientId);
    } else {
      ids.remove(clientId);
    }
    await setSetting(recallMutedIdsKey, ids.join(','));
  }

  static Set<String> parseStringIdSet(String? raw) {
    if (raw == null || raw.isEmpty) return {};
    return {
      for (final part in raw.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    };
  }

  Future<Set<String>> getHiddenBuiltinTemplateIds() async =>
      parseStringIdSet(await getSetting(hiddenBuiltinTemplateIdsKey));

  Stream<Set<String>> watchHiddenBuiltinTemplateIds() {
    return (select(settings)
          ..where((t) => t.key.equals(hiddenBuiltinTemplateIdsKey)))
        .watch()
        .map((rows) {
          final raw = rows.isEmpty ? null : rows.first.value;
          return parseStringIdSet(raw);
        });
  }

  Future<void> hideBuiltinTemplate(String id) async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return;
    final ids = Set<String>.of(await getHiddenBuiltinTemplateIds())..add(trimmed);
    await setSetting(hiddenBuiltinTemplateIdsKey, ids.join(','));
  }

  /// Hide one due recall from the notifications inbox / bell (not Due tab).
  ///
  /// shortcut: cleared id stays forever, upgrade when re-notify after clear is needed
  Future<void> clearRecallInboxItem(int clientId) async {
    final ids = Set<int>.of(await getRecallClearedIds())..add(clientId);
    await setSetting(recallClearedIdsKey, ids.join(','));
  }

  @override
  Future<void> close() async {
    for (final s in _recallDueSubs) {
      await s.cancel();
    }
    _recallDueSubs.clear();
    _lastRecallDue = null;
    _recallDueStream = null;
    _recallDaysStream = null;
    await super.close();
  }

  /// Prefer per-uid; fall back to org [defaultAppointmentMinutesKey], then 60.
  Future<int> getDefaultAppointmentMinutes({String? uid}) async {
    final id = (uid != null && uid.isNotEmpty)
        ? uid
        : await getSetting(syncBoundUidKey);
    if (id != null && id.isNotEmpty) {
      final scoped = await getSetting(defaultAppointmentMinutesKeyFor(id));
      if (scoped != null) {
        final parsed = int.tryParse(scoped) ?? 60;
        return normalizeAppointmentMinutes(parsed);
      }
    }
    final raw = await getSetting(defaultAppointmentMinutesKey);
    final parsed = int.tryParse(raw ?? defaultAppointmentMinutes) ?? 60;
    return normalizeAppointmentMinutes(parsed);
  }

  /// Writes the per-uid key when a uid is known; otherwise the legacy org key.
  Future<void> setDefaultAppointmentMinutes(int minutes, {String? uid}) async {
    final normalized = normalizeAppointmentMinutes(minutes);
    final id = (uid != null && uid.isNotEmpty)
        ? uid
        : await getSetting(syncBoundUidKey);
    if (id != null && id.isNotEmpty) {
      await setSetting(defaultAppointmentMinutesKeyFor(id), '$normalized');
      return;
    }
    await setSetting(defaultAppointmentMinutesKey, '$normalized');
  }

  Stream<int> watchDefaultAppointmentMinutes({String? uid}) {
    // distinct: unrelated settings writes must not rebuild calendar listeners.
    return (select(settings)
          ..where((t) =>
              t.key.equals(defaultAppointmentMinutesKey) |
              t.key.equals(syncBoundUidKey) |
              t.key.like('default_appointment_minutes__%')))
        .watch()
        .asyncMap((_) => getDefaultAppointmentMinutes(uid: uid))
        .distinct();
  }

  Future<String> getClinicHoursStart() async =>
      await getSetting(clinicHoursStartKey) ?? defaultClinicHoursStart;

  Future<void> setClinicHoursStart(String hhmm) =>
      setSetting(clinicHoursStartKey, hhmm);

  Future<String> getClinicHoursEnd() async =>
      await getSetting(clinicHoursEndKey) ?? defaultClinicHoursEnd;

  Future<void> setClinicHoursEnd(String hhmm) =>
      setSetting(clinicHoursEndKey, hhmm);

  Stream<(String, String)> watchClinicHours() {
    return (select(settings)
          ..where((t) =>
              t.key.equals(clinicHoursStartKey) |
              t.key.equals(clinicHoursEndKey)))
        .watch()
        .asyncMap((_) async {
          return (await getClinicHoursStart(), await getClinicHoursEnd());
        })
        .distinct();
  }

  Future<String> getTimezone() async =>
      await getSetting(timezoneKey) ?? defaultTimezone;

  Future<void> setTimezone(String iana) => setSetting(timezoneKey, iana);

  Stream<String> watchTimezone() {
    return (select(settings)..where((t) => t.key.equals(timezoneKey)))
        .watch()
        .map((rows) {
          if (rows.isEmpty) return defaultTimezone;
          return rows.first.value;
        })
        .distinct();
  }

  Future<bool> getRecallNotificationsEnabled() async {
    final raw = await getSetting(recallNotificationsKey);
    return (raw ?? defaultRecallNotifications) != '0';
  }

  Future<void> setRecallNotificationsEnabled(bool enabled) =>
      setSetting(recallNotificationsKey, enabled ? '1' : '0');

  Stream<bool> watchRecallNotificationsEnabled() {
    return (select(settings)
          ..where((t) => t.key.equals(recallNotificationsKey)))
        .watch()
        .map((rows) {
          final raw = rows.isEmpty ? null : rows.first.value;
          return (raw ?? defaultRecallNotifications) != '0';
        });
  }

  Future<bool> getApricotSyncEnabled() async {
    final raw = await getSetting(apricotSyncEnabledKey);
    return (raw ?? defaultApricotSyncEnabled) != '0';
  }

  Future<void> setApricotSyncEnabled(bool enabled) =>
      setSetting(apricotSyncEnabledKey, enabled ? '1' : '0');

  Stream<bool> watchApricotSyncEnabled() {
    return (select(settings)
          ..where((t) => t.key.equals(apricotSyncEnabledKey)))
        .watch()
        .map((rows) {
          final raw = rows.isEmpty ? null : rows.first.value;
          return (raw ?? defaultApricotSyncEnabled) != '0';
        });
  }

  Future<bool> getDarkModeEnabled() async {
    final raw = await getSetting(themeModeKey);
    return (raw ?? defaultThemeMode) == 'dark';
  }

  Future<void> setDarkModeEnabled(bool enabled) =>
      setSetting(themeModeKey, enabled ? 'dark' : 'light');

  Stream<bool> watchDarkModeEnabled() {
    return (select(settings)..where((t) => t.key.equals(themeModeKey)))
        .watch()
        .map((rows) {
          final raw = rows.isEmpty ? null : rows.first.value;
          return (raw ?? defaultThemeMode) == 'dark';
        });
  }

  Future<bool> getGoogleCalendarSyncEnabled() async {
    final raw = await getSetting(googleCalendarSyncEnabledKey);
    return raw == '1';
  }

  Future<void> setGoogleCalendarSyncEnabled(bool enabled) =>
      setSetting(googleCalendarSyncEnabledKey, enabled ? '1' : '0');

  Stream<bool> watchGoogleCalendarSyncEnabled() {
    return (select(settings)
          ..where((t) => t.key.equals(googleCalendarSyncEnabledKey)))
        .watch()
        .map((rows) => rows.isNotEmpty && rows.first.value == '1');
  }

  Future<String> getGoogleCalendarSyncStatus() async =>
      await getSetting(googleCalendarSyncStatusKey) ?? '';

  Future<void> setGoogleCalendarSyncStatus(String status) =>
      setSetting(googleCalendarSyncStatusKey, status);

  Stream<String> watchGoogleCalendarSyncStatus() {
    return (select(settings)
          ..where((t) => t.key.equals(googleCalendarSyncStatusKey)))
        .watch()
        .map((rows) => rows.isEmpty ? '' : rows.first.value);
  }

  Stream<String?> watchPractitionerName({String? uid}) {
    return (select(settings)
          ..where((t) =>
              t.key.equals(practitionerNameKey) |
              t.key.equals(syncBoundUidKey) |
              t.key.like('practitioner_name__%')))
        .watch()
        .asyncMap((_) => getPractitionerName(uid: uid))
        .distinct();
  }

  Future<void> ensureDefaults() async {
    final existing = await getSetting(recallDaysKey);
    if (existing == null) {
      await setSetting(recallDaysKey, defaultRecallDays);
    }
    final duration = await getSetting(defaultAppointmentMinutesKey);
    if (duration == null) {
      await setSetting(
        defaultAppointmentMinutesKey,
        defaultAppointmentMinutes,
      );
    } else {
      final parsed = int.tryParse(duration);
      if (parsed == null ||
          !allowedAppointmentMinutes.contains(parsed)) {
        final normalized = normalizeAppointmentMinutes(parsed ?? 60);
        await setSetting(defaultAppointmentMinutesKey, '$normalized');
      }
    }
    if (await getSetting(clinicHoursStartKey) == null) {
      await setSetting(clinicHoursStartKey, defaultClinicHoursStart);
    }
    if (await getSetting(clinicHoursEndKey) == null) {
      await setSetting(clinicHoursEndKey, defaultClinicHoursEnd);
    }
    if (await getSetting(timezoneKey) == null) {
      await setSetting(timezoneKey, defaultTimezone);
    }
    if (await getSetting(recallNotificationsKey) == null) {
      await setSetting(recallNotificationsKey, defaultRecallNotifications);
    }
    if (await getSetting(themeModeKey) == null) {
      await setSetting(themeModeKey, defaultThemeMode);
    }
    await _migrateClinicNameFromPractitioner();
  }

  /// Pre-split books stored the clinic label in [practitionerNameKey].
  Future<void> _migrateClinicNameFromPractitioner() async {
    final clinic = (await getSetting(clinicNameKey))?.trim() ?? '';
    if (clinic.isNotEmpty) return;
    final legacy = (await getSetting(practitionerNameKey))?.trim() ?? '';
    if (legacy.isEmpty) return;
    await setClinicName(legacy);
  }

  /// Any clinical row, including tombstones. Settings defaults are not a book.
  Future<bool> hasClinicalRows() async {
    if ((await (select(clients)..limit(1)).get()).isNotEmpty) return true;
    if ((await (select(appointments)..limit(1)).get()).isNotEmpty) return true;
    return (await (select(notes)..limit(1)).get()).isNotEmpty;
  }

  /// Wipe clinic rows and settings so another Google account starts clean.
  /// Keeps [themeModeKey], per-uid [practitionerNameKeyFor], and per-uid
  /// [defaultAppointmentMinutesKeyFor] keys.
  ///
  /// Skips [templates] when the table was never migrated (e.g. web Incognito
  /// half-applied schema) so sign-out still succeeds.
  Future<void> clearLocalClinicForAccountSwitch() async {
    await transaction(() async {
      await delete(clients).go();
      await delete(appointments).go();
      await delete(notes).go();
      if (await hasSqliteTable('templates')) {
        await delete(templates).go();
      }
      final rows = await select(settings).get();
      for (final row in rows) {
        if (row.key == themeModeKey) continue;
        // Keep personal display names so the same Google account skips
        // “What should we call you?” after sign-out / re-sign-in.
        if (row.key.startsWith('practitioner_name__')) continue;
        // Keep personal default duration across sign-out / re-sign-in.
        if (row.key.startsWith('default_appointment_minutes__')) continue;
        await (delete(settings)..where((t) => t.key.equals(row.key))).go();
      }
    });
    await ensureDefaults();
  }

  static String? normalizePhone(String? raw) {
    if (raw == null) return null;
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.isEmpty) return null;
    // shortcut: HK numbers are 8 digits, so a local number matches its +852 form.
    // Upgrade when a clinic outside HK needs its own national length.
    if (digits.length == 8) return '852$digits';
    return digits;
  }

  static String? normalizeEmail(String? raw) {
    final trimmed = raw?.trim().toLowerCase();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  /// First live client with the same phone digits or email, if any.
  ///
  /// shortcut: scans the org book, upgrade when a clinic is large
  Future<Client?> findDuplicateClient({
    String? phone,
    String? email,
    int? excludeId,
  }) async {
    final phoneKey = normalizePhone(phone);
    final emailKey = normalizeEmail(email);
    if (phoneKey == null && emailKey == null) return null;
    final rows = await (select(clients)..where((t) => t.deletedAt.isNull())).get();
    for (final client in rows) {
      if (excludeId != null && client.id == excludeId) continue;
      final samePhone =
          phoneKey != null && normalizePhone(client.phone) == phoneKey;
      final sameEmail =
          emailKey != null && normalizeEmail(client.email) == emailKey;
      if (samePhone || sameEmail) return client;
    }
    return null;
  }

  /// Stamp empty practitioner ids so a solo book can sync onto an org.
  Future<void> backfillPractitionerUid(String uid) async {
    if (uid.isEmpty) return;
    final now = DateTime.now();
    final appts = await (select(appointments)
          ..where((t) => t.practitionerUid.equals('')))
        .get();
    for (final row in appts) {
      await (update(appointments)..where((t) => t.id.equals(row.id))).write(
        AppointmentsCompanion(
          practitionerUid: Value(uid),
          updatedAt: Value(now),
          syncStatus: const Value(RowSyncStatus.pending),
        ),
      );
    }
    final noteRows = await (select(notes)
          ..where((t) => t.practitionerUid.equals('')))
        .get();
    for (final row in noteRows) {
      await (update(notes)..where((t) => t.id.equals(row.id))).write(
        NotesCompanion(
          practitionerUid: Value(uid),
          updatedAt: Value(now),
          syncStatus: const Value(RowSyncStatus.pending),
        ),
      );
    }
    if (appts.isNotEmpty || noteRows.isNotEmpty) _notifyDirty();
  }

  /// Re-queue the whole book for the first push onto an org path.
  Future<void> markClinicalPending() async {
    const pending = Value(RowSyncStatus.pending);
    await update(clients).write(const ClientsCompanion(syncStatus: pending));
    await update(appointments)
        .write(const AppointmentsCompanion(syncStatus: pending));
    await update(notes).write(const NotesCompanion(syncStatus: pending));
    await update(templates).write(const TemplatesCompanion(syncStatus: pending));
    final settingRows = await select(settings).get();
    for (final row in settingRows) {
      if (!isCloudSyncedSetting(row.key)) continue;
      await (update(settings)..where((t) => t.key.equals(row.key))).write(
        const SettingsCompanion(syncStatus: pending),
      );
    }
  }

  Stream<List<Client>> watchClients() {
    return (select(clients)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([
            (t) => OrderingTerm.asc(t.lastName),
            (t) => OrderingTerm.asc(t.firstName),
          ]))
        .watch();
  }

  Future<Client?> getClient(int id) {
    return (select(clients)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Stream<Client?> watchClient(int id) {
    return (select(clients)
          ..where((t) => t.id.equals(id) & t.deletedAt.isNull()))
        .watch()
        .map((rows) => rows.isEmpty ? null : rows.first);
  }

  static List<int> parseRecentClientIds(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    return [
      for (final part in raw.split(','))
        if (int.tryParse(part.trim()) != null) int.parse(part.trim()),
    ];
  }

  Stream<List<int>> watchRecentClientIds() {
    return (select(settings)
          ..where((t) => t.key.equals(recentClientIdsKey)))
        .watch()
        .map(
          (rows) => parseRecentClientIds(
            rows.isEmpty ? null : rows.first.value,
          ),
        );
  }

  /// Record a profile open for the Clients recent strip.
  Future<void> touchRecentClient(int id) async {
    final current = List<int>.of(
      parseRecentClientIds(await getSetting(recentClientIdsKey)),
    );
    current.remove(id);
    current.insert(0, id);
    if (current.length > recentClientLimit) {
      current.removeRange(recentClientLimit, current.length);
    }
    await setSetting(recentClientIdsKey, current.join(','));
  }

  static List<String> parsePinnedTokens(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    return [
      for (final part in raw.split(','))
        if (part.trim().isNotEmpty) part.trim(),
    ];
  }

  /// Local client ids for the pin list (order preserved). Resolves remoteIds
  /// and legacy local ints; skips tokens with no live local client yet.
  Future<List<int>> getPinnedClientIds() async {
    final tokens = parsePinnedTokens(await getSetting(pinnedClientIdsKey));
    if (tokens.isEmpty) return const [];
    final rows = await (select(clients)..where((t) => t.deletedAt.isNull())).get();
    final byRemote = <String, int>{
      for (final c in rows)
        if (c.remoteId.isNotEmpty) c.remoteId: c.id,
    };
    final liveLocal = {for (final c in rows) c.id};
    final out = <int>[];
    final seen = <int>{};
    for (final token in tokens) {
      final asInt = int.tryParse(token);
      final localId = (asInt != null && liveLocal.contains(asInt))
          ? asInt
          : byRemote[token];
      if (localId != null && seen.add(localId)) out.add(localId);
    }
    return out;
  }

  Stream<List<int>> watchPinnedClientIds() {
    // Settings + clients: remoteIds may land before client rows on first pull.
    return Stream.multi((multi) {
      var closed = false;
      Future<void> emit() async {
        final ids = await getPinnedClientIds();
        if (!closed && !multi.isClosed) multi.add(ids);
      }

      final subs = <StreamSubscription<dynamic>>[
        (select(settings)..where((t) => t.key.equals(pinnedClientIdsKey)))
            .watch()
            .listen((_) => emit()),
        (select(clients)..where((t) => t.deletedAt.isNull()))
            .watch()
            .listen((_) => emit()),
      ];
      multi.onCancel = () async {
        closed = true;
        for (final sub in subs) {
          await sub.cancel();
        }
      };
    });
  }

  Future<void> setClientsPinned(Iterable<int> ids, bool pinned) async {
    final current = List<int>.of(await getPinnedClientIds());
    for (final id in ids) {
      current.remove(id);
      if (pinned) current.insert(0, id);
    }
    await persistPinnedLocalIds(current);
  }

  /// Write pins as [Clients.remoteId]s (cloud-stable across devices).
  Future<void> persistPinnedLocalIds(List<int> localIds) async {
    if (localIds.isEmpty) {
      await setSetting(pinnedClientIdsKey, '');
      return;
    }
    final remotes = <String>[];
    for (final id in localIds) {
      final c = await getClient(id);
      if (c == null || c.deletedAt != null || c.remoteId.isEmpty) continue;
      remotes.add(c.remoteId);
    }
    await setSetting(pinnedClientIdsKey, remotes.join(','));
  }

  /// Rewrite legacy local-int pin lists to remoteIds and queue a cloud push.
  Future<void> rewritePinnedClientIdsToRemoteIds() async {
    final raw = await getSetting(pinnedClientIdsKey);
    if (raw == null || raw.isEmpty) return;
    await persistPinnedLocalIds(await getPinnedClientIds());
  }

  /// Soft-delete client and owned appointments/notes; scrub id from settings lists.
  Future<void> deleteClient(int id) async {
    final now = DateTime.now();
    final clientNotes = await (select(notes)
          ..where((t) => t.clientId.equals(id)))
        .get();
    final noteIds = clientNotes.map((n) => n.id).toList();
    if (noteIds.isNotEmpty) {
      await (update(noteRevisions)..where((t) => t.noteId.isIn(noteIds)))
          .write(
        NoteRevisionsCompanion(
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(RowSyncStatus.pending),
        ),
      );
    }
    await (update(notes)..where((t) => t.clientId.equals(id))).write(
      NotesCompanion(
        deletedAt: Value(now),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    await (update(appointments)..where((t) => t.clientId.equals(id))).write(
      AppointmentsCompanion(
        deletedAt: Value(now),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    await (update(clients)..where((t) => t.id.equals(id))).write(
      ClientsCompanion(
        deletedAt: Value(now),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    await _scrubClientIdFromSettings(id);
    _notifyDirty();
  }

  Future<void> _scrubClientIdFromSettings(int id) async {
    final remoteId = (await getClient(id))?.remoteId;
    for (final key in [
      recentClientIdsKey,
      recallMutedIdsKey,
      recallClearedIdsKey,
    ]) {
      final ids = List<int>.of(parseRecentClientIds(await getSetting(key)))
        ..remove(id);
      await setSetting(key, ids.join(','));
    }
    final pinned = parsePinnedTokens(await getSetting(pinnedClientIdsKey));
    if (pinned.isEmpty) return;
    final next = [
      for (final token in pinned)
        if (token != id.toString() && token != remoteId) token,
    ];
    if (next.length != pinned.length) {
      await setSetting(pinnedClientIdsKey, next.join(','));
    }
  }

  Future<int> insertClient({
    required String firstName,
    required String lastName,
    String? phone,
    String? email,
    String? emergencyContact,
    String? emergencyContactPhone,
    String? notes,
    String? diagnosisCurrent,
    String? diagnosisPast,
  }) async {
    final id = await into(clients).insert(
      ClientsCompanion.insert(
        remoteId: Value(newRemoteId()),
        firstName: firstName.trim(),
        lastName: lastName.trim(),
        phone: Value(_blankToNull(phone)),
        email: Value(_blankToNull(email)),
        emergencyContact: Value(_blankToNull(emergencyContact)),
        emergencyContactPhone: Value(_blankToNull(emergencyContactPhone)),
        notes: Value(_blankToNull(notes)),
        diagnosisCurrent: Value(_blankToNull(diagnosisCurrent)),
        diagnosisPast: Value(_blankToNull(diagnosisPast)),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    return id;
  }

  Future<bool> updateClient({
    required int id,
    required String firstName,
    required String lastName,
    String? phone,
    String? email,
    String? emergencyContact,
    String? emergencyContactPhone,
    String? notes,
    String? diagnosisCurrent,
    String? diagnosisPast,
  }) async {
    final n = await (update(clients)..where((t) => t.id.equals(id))).write(
      ClientsCompanion(
        firstName: Value(firstName.trim()),
        lastName: Value(lastName.trim()),
        phone: Value(_blankToNull(phone)),
        email: Value(_blankToNull(email)),
        emergencyContact: Value(_blankToNull(emergencyContact)),
        emergencyContactPhone: Value(_blankToNull(emergencyContactPhone)),
        notes: Value(_blankToNull(notes)),
        diagnosisCurrent: Value(_blankToNull(diagnosisCurrent)),
        diagnosisPast: Value(_blankToNull(diagnosisPast)),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    if (n > 0) _notifyDirty();
    return n > 0;
  }

  Stream<List<Appointment>> watchAppointmentsForClient(int clientId) {
    return (select(appointments)
          ..where((t) => t.clientId.equals(clientId) & t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.desc(t.startsAt)]))
        .watch();
  }

  /// Appointments whose [Appointments.startsAt] falls on [day] (local date).
  ///
  /// When [practitionerUid] is set (Today “Your agenda”), only that member’s
  /// bookings. Omit for Calendar (filter applied in the UI).
  Stream<List<({Appointment appointment, Client client})>>
      watchAppointmentsWithClientOnDay(
    DateTime day, {
    String? practitionerUid,
  }) {
    final start = DateTime(day.year, day.month, day.day);
    final end = start.add(const Duration(days: 1));
    return watchAppointmentsWithClientInRange(
      start,
      end,
      practitionerUid: practitionerUid,
    );
  }

  /// Appointments in [[start], [end]) with client (local datetimes).
  Stream<List<({Appointment appointment, Client client})>>
      watchAppointmentsWithClientInRange(
    DateTime start,
    DateTime end, {
    String? practitionerUid,
  }) {
    var where = appointments.startsAt.isBiggerOrEqualValue(start) &
        appointments.startsAt.isSmallerThanValue(end) &
        appointments.deletedAt.isNull() &
        clients.deletedAt.isNull();
    if (practitionerUid != null) {
      where = where & appointments.practitionerUid.equals(practitionerUid);
    }
    final query = select(appointments).join([
      innerJoin(clients, clients.id.equalsExp(appointments.clientId)),
    ])
      ..where(where)
      ..orderBy([OrderingTerm.asc(appointments.startsAt)]);
    return query.watch().map(
          (rows) => [
            for (final row in rows)
              (
                appointment: row.readTable(appointments),
                client: row.readTable(clients),
              ),
          ],
        );
  }

  /// Per-day appointment counts for [month] (any day in that calendar month).
  Stream<Map<DateTime, int>> watchAppointmentCountsForMonth(DateTime month) {
    final start = DateTime(month.year, month.month);
    final end = DateTime(month.year, month.month + 1);
    return (select(appointments)
          ..where(
            (t) =>
                t.startsAt.isBiggerOrEqualValue(start) &
                t.startsAt.isSmallerThanValue(end) &
                t.deletedAt.isNull(),
          ))
        .watch()
        .map((rows) {
          final counts = <DateTime, int>{};
          for (final a in rows) {
            final d = DateTime(a.startsAt.year, a.startsAt.month, a.startsAt.day);
            counts[d] = (counts[d] ?? 0) + 1;
          }
          return counts;
        });
  }

  /// Overlap for this practitioner with any client, or this client with anyone.
  ///
  /// Cancelled rows are ignored. End equal to the next start is allowed.
  ///
  /// shortcut: scans all rows, upgrade when diary is large
  Future<({Appointment appointment, Client client})?>
      findOverlappingAppointment({
    required DateTime startsAt,
    DateTime? endsAt,
    required int clientId,
    String practitionerUid = '',
    int? excludeId,
  }) async {
    final minutes = await getDefaultAppointmentMinutes();
    final newEnd = appointmentEffectiveEnd(startsAt, endsAt, minutes);
    final query = select(appointments).join([
      innerJoin(clients, clients.id.equalsExp(appointments.clientId)),
    ])
      ..where(appointments.deletedAt.isNull() & clients.deletedAt.isNull());
    final rows = await query.get();
    for (final row in rows) {
      final other = row.readTable(appointments);
      if (excludeId != null && other.id == excludeId) continue;
      if (other.status == AppointmentStatus.cancelled) continue;
      final samePractitioner = other.practitionerUid == practitionerUid;
      final sameClient = other.clientId == clientId;
      if (!samePractitioner && !sameClient) continue;
      final otherEnd =
          appointmentEffectiveEnd(other.startsAt, other.endsAt, minutes);
      if (appointmentsOverlap(
        startsAt,
        newEnd,
        other.startsAt,
        otherEnd,
      )) {
        return (
          appointment: other,
          client: row.readTable(clients),
        );
      }
    }
    return null;
  }

  Future<int> insertAppointment({
    required int clientId,
    required DateTime startsAt,
    DateTime? endsAt,
    AppointmentStatus status = AppointmentStatus.scheduled,
    String? notes,
    String? visitReason,
    String? practitionerUid,
  }) async {
    final self = NotesAuth.currentUser?.uid ?? '';
    final uid = (practitionerUid == null || practitionerUid.isEmpty)
        ? self
        : practitionerUid;
    if (self.isNotEmpty && uid != self) {
      final roles = parseOrgRoles(await getSetting(activeOrgRolesKey));
      if (!mayReassignBooking(roles)) {
        throw StateError('Bookings are on your own calendar');
      }
    }
    if (status != AppointmentStatus.cancelled) {
      final conflict = await findOverlappingAppointment(
        startsAt: startsAt,
        endsAt: endsAt,
        clientId: clientId,
        practitionerUid: uid,
      );
      if (conflict != null) {
        throw AppointmentConflictException(
          conflict.appointment,
          conflict.client,
        );
      }
    }
    final id = await into(appointments).insert(
      AppointmentsCompanion.insert(
        remoteId: Value(newRemoteId()),
        clientId: clientId,
        practitionerUid: Value(uid),
        startsAt: startsAt,
        endsAt: Value(endsAt),
        status: Value(status),
        notes: Value(_blankToNull(notes)),
        visitReason: Value(_blankToNull(visitReason)),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    _notifyAppointment(id);
    return id;
  }

  Future<bool> updateAppointment({
    required int id,
    required DateTime startsAt,
    DateTime? endsAt,
    AppointmentStatus? status,
    String? notes,
    String? visitReason,
    String? practitionerUid,
    int? clientId,
  }) async {
    final existing = await getAppointment(id);
    if (existing == null) return false;
    final self = NotesAuth.currentUser?.uid ?? '';
    final roles = self.isEmpty
        ? const <OrgRole>[]
        : parseOrgRoles(await getSetting(activeOrgRolesKey));
    if (self.isNotEmpty &&
        !mayMutateBooking(
          actor: roles,
          selfUid: self,
          practitionerUid: existing.practitionerUid,
        )) {
      throw StateError(
        'Only an owner or admin can change another practitioner\'s booking',
      );
    }
    final nextUid = (practitionerUid == null || practitionerUid.isEmpty)
        ? existing.practitionerUid
        : practitionerUid;
    if (nextUid != existing.practitionerUid &&
        self.isNotEmpty &&
        !mayReassignBooking(roles)) {
      throw StateError('Only an owner or admin can reassign a booking');
    }
    final nextClientId = clientId ?? existing.clientId;
    final clientChanged = nextClientId != existing.clientId;
    final nextStatus = status ?? existing.status;
    // Omitted endsAt keeps this visit's length. The old absolute end is not
    // a duration: once it is no longer after the new start, the overlap check
    // would substitute the clinic default (60) and treat 10:00–10:45 as 10:00–11:00.
    final storedEnd = existing.endsAt;
    final carriedDuration =
        storedEnd != null && storedEnd.isAfter(existing.startsAt)
            ? storedEnd.difference(existing.startsAt)
            : null;
    final DateTime? nextEndsAt = endsAt ??
        (carriedDuration == null ? null : startsAt.add(carriedDuration));
    if (nextStatus != AppointmentStatus.cancelled) {
      final conflict = await findOverlappingAppointment(
        startsAt: startsAt,
        endsAt: nextEndsAt,
        clientId: nextClientId,
        practitionerUid: nextUid,
        excludeId: id,
      );
      if (conflict != null) {
        throw AppointmentConflictException(
          conflict.appointment,
          conflict.client,
        );
      }
    }
    final reassigned = nextUid != existing.practitionerUid;
    final oldEventId = existing.googleEventId;
    // shortcut: note practitionerUid stays with the author, upgrade when rules let an admin move SOAP
    final n = await (update(appointments)..where((t) => t.id.equals(id))).write(
      AppointmentsCompanion(
        startsAt: Value(startsAt),
        endsAt: nextEndsAt == null ? const Value.absent() : Value(nextEndsAt),
        status: status == null ? const Value.absent() : Value(status),
        notes: notes == null
            ? const Value.absent()
            : Value(_blankToNull(notes)),
        visitReason: visitReason == null
            ? const Value.absent()
            : Value(_blankToNull(visitReason)),
        clientId: clientChanged ? Value(nextClientId) : const Value.absent(),
        practitionerUid: reassigned ? Value(nextUid) : const Value.absent(),
        // Reassign: clear id so new owner does not patch old owner's event.
        googleEventId: reassigned ? const Value(null) : const Value.absent(),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    if (n > 0 && clientChanged) {
      // `notes` param shadows the table getter.
      await (update(this.notes)
            ..where(
              (t) => t.appointmentId.equals(id) & t.deletedAt.isNull(),
            ))
          .write(
        NotesCompanion(
          clientId: Value(nextClientId),
          updatedAt: Value(DateTime.now()),
          syncStatus: const Value(RowSyncStatus.pending),
        ),
      );
    }
    if (n > 0) {
      _notifyDirty();
      final self = NotesAuth.currentUser?.uid ?? '';
      final deleteId = reassigned &&
              oldEventId != null &&
              oldEventId.isNotEmpty &&
              (existing.practitionerUid.isEmpty ||
                  existing.practitionerUid == self)
          ? oldEventId
          : null;
      _notifyAppointment(id, deleteGoogleEventId: deleteId);
    }
    return n > 0;
  }

  /// Persist Google Calendar event id without changing appointment updatedAt
  /// ownership semantics more than needed for Firestore mirror.
  Future<void> setAppointmentGoogleEventId(int id, String? eventId) async {
    await (update(appointments)..where((t) => t.id.equals(id))).write(
      AppointmentsCompanion(
        googleEventId: Value(eventId),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
  }

  /// My non-deleted appointments missing a Google event id (backfill).
  ///
  /// Ownership matches [GoogleCalendarSync.enqueueForAppointment]: empty
  /// [Appointment.practitionerUid] counts as the signed-in user. Empty-string
  /// event ids are treated as missing (same as null).
  Future<List<Appointment>> myAppointmentsNeedingGoogleEvent(String uid) async {
    if (uid.isEmpty) return const [];
    final rows =
        await (select(appointments)..where((t) => t.deletedAt.isNull())).get();
    return rows.where((a) {
      if (a.status == AppointmentStatus.cancelled) return false;
      final owner =
          a.practitionerUid.isEmpty ? uid : a.practitionerUid;
      if (owner != uid) return false;
      final gid = a.googleEventId;
      return gid == null || gid.isEmpty;
    }).toList();
  }

  Future<Appointment?> getAppointment(int id) {
    return (select(appointments)..where((t) => t.id.equals(id)))
        .getSingleOrNull();
  }

  /// Soft-deletes the appointment; unlinks any SOAP note (note kept).
  Future<void> deleteAppointment(int id) async {
    final existing = await getAppointment(id);
    if (existing != null) {
      final self = NotesAuth.currentUser?.uid ?? '';
      if (self.isNotEmpty) {
        final roles = parseOrgRoles(await getSetting(activeOrgRolesKey));
        if (!mayMutateBooking(
          actor: roles,
          selfUid: self,
          practitionerUid: existing.practitionerUid,
        )) {
          throw StateError(
            'Only an owner or admin can change another practitioner\'s booking',
          );
        }
      }
    }
    final now = DateTime.now();
    await (update(notes)..where((t) => t.appointmentId.equals(id))).write(
      NotesCompanion(
        appointmentId: const Value(null),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    await (update(appointments)..where((t) => t.id.equals(id))).write(
      AppointmentsCompanion(
        deletedAt: Value(now),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    _notifyAppointment(
      id,
      deleteGoogleEventId: existing?.googleEventId,
    );
  }

  Stream<Note?> watchNote(int id) {
    return (select(notes)
          ..where((t) => t.id.equals(id) & t.deletedAt.isNull()))
        .watch()
        .map((rows) => rows.isEmpty ? null : rows.first);
  }

  Future<Note?> getNote(int id) {
    return (select(notes)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<Note?> getNoteForAppointment(int appointmentId) {
    return (select(notes)
          ..where(
            (t) =>
                t.appointmentId.equals(appointmentId) & t.deletedAt.isNull(),
          ))
        .getSingleOrNull();
  }

  /// Visit history: notes for a client, newest first.
  Stream<List<Note>> watchNotesForClient(int clientId) {
    return (select(notes)
          ..where((t) => t.clientId.equals(clientId) & t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.desc(t.noteDate)]))
        .watch();
  }

  /// Most recent note with clinical text for [clientId], excluding
  /// [exceptNoteId] when set. Skips empty S/O/A/P drafts (opened but never
  /// written) so "Copy last note" does not paste blanks then toast success.
  Future<Note?> getLastNoteForClient(int clientId, {int? exceptNoteId}) async {
    final query = select(notes)
      ..where((t) => t.clientId.equals(clientId) & t.deletedAt.isNull())
      ..orderBy([(t) => OrderingTerm.desc(t.noteDate)]);
    final rows = await query.get();
    for (final n in rows) {
      if (exceptNoteId != null && n.id == exceptNoteId) continue;
      if (_noteIsEmptyDraft(n)) continue;
      return n;
    }
    return null;
  }

  /// Open existing note for the appointment, or create a draft.
  Future<Note> getOrCreateNoteForAppointment({
    required int appointmentId,
    required int clientId,
    DateTime? noteDate,
  }) async {
    final existing = await getNoteForAppointment(appointmentId);
    if (existing != null) return existing;
    final appt = await getAppointment(appointmentId);
    final id = await into(notes).insert(
      NotesCompanion.insert(
        remoteId: Value(newRemoteId()),
        clientId: clientId,
        appointmentId: Value(appointmentId),
        practitionerUid: Value(appt?.practitionerUid ?? ''),
        noteDate: noteDate ?? DateTime.now(),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    return (await getNote(id))!;
  }

  /// Autosave path: body only, no revision. Published → draft on persist.
  Future<void> updateNoteSoap({
    required int id,
    required String subjective,
    required String objective,
    required String assessment,
    required String plan,
    String? addendum,
  }) async {
    final note = await getNote(id);
    if (note == null) return;
    await (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(
        subjective: Value(subjective),
        objective: Value(objective),
        assessment: Value(assessment),
        plan: Value(plan),
        addendum: addendum == null ? const Value.absent() : Value(addendum),
        status: note.status == NoteStatus.published
            ? const Value(NoteStatus.draft)
            : const Value.absent(),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
  }

  /// Explicit Save draft: flush body + optional revision (dedup vs newest).
  /// Skips blank snapshots (empty new notes).
  Future<bool> saveDraftWithRevision({
    required int id,
    required String subjective,
    required String objective,
    required String assessment,
    required String plan,
    String? addendum,
  }) async {
    final note = await getNote(id);
    if (note == null) return false;
    final now = DateTime.now();
    await (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(
        subjective: Value(subjective),
        objective: Value(objective),
        assessment: Value(assessment),
        plan: Value(plan),
        addendum: addendum == null ? const Value.absent() : Value(addendum),
        status: const Value(NoteStatus.draft),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    var created = false;
    if (!_soapTextEmpty(subjective, objective, assessment, plan)) {
      created = await _maybeInsertRevision(
        note: note,
        subjective: subjective,
        objective: objective,
        assessment: assessment,
        plan: plan,
        reason: NoteRevisionReason.saveDraft,
        at: now,
      );
    }
    _notifyDirty();
    return created;
  }

  /// Publish: set published + optional revision. No-op if already published
  /// with identical body to the newest revision.
  Future<PublishNoteResult> publishNote({
    required int id,
    required String subjective,
    required String objective,
    required String assessment,
    required String plan,
    String? addendum,
  }) async {
    final note = await getNote(id);
    if (note == null) return PublishNoteResult.missing;
    if (_soapTextEmpty(subjective, objective, assessment, plan)) {
      return PublishNoteResult.empty;
    }
    final identicalLiveBody = _soapExactEquals(
      note.subjective,
      note.objective,
      note.assessment,
      note.plan,
      subjective,
      objective,
      assessment,
      plan,
    );
    if (note.status == NoteStatus.published && identicalLiveBody) {
      return PublishNoteResult.noop;
    }
    final newest = await _newestRevisionForNote(note.id);
    final sameAsNewest = newest != null &&
        _soapExactEquals(
          newest.subjective,
          newest.objective,
          newest.assessment,
          newest.plan,
          subjective,
          objective,
          assessment,
          plan,
        );
    final now = DateTime.now();
    await (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(
        subjective: Value(subjective),
        objective: Value(objective),
        assessment: Value(assessment),
        plan: Value(plan),
        addendum: addendum == null ? const Value.absent() : Value(addendum),
        status: const Value(NoteStatus.published),
        finalizedAt: Value(now),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    if (!sameAsNewest) {
      await _maybeInsertRevision(
        note: note,
        subjective: subjective,
        objective: objective,
        assessment: assessment,
        plan: plan,
        reason: NoteRevisionReason.publish,
        at: now,
        force: true,
      );
    }
    _notifyDirty();
    return PublishNoteResult.published;
  }

  /// Last 5 live revisions for [noteId], newest first.
  Stream<List<NoteRevision>> watchNoteRevisions(int noteId) {
    return (select(noteRevisions)
          ..where(
            (t) => t.noteId.equals(noteId) & t.deletedAt.isNull(),
          )
          ..orderBy([
            (t) => OrderingTerm.desc(t.createdAt),
            (t) => OrderingTerm.desc(t.id),
          ])
          ..limit(5))
        .watch();
  }

  Future<List<NoteRevision>> listNoteRevisions(int noteId) {
    return (select(noteRevisions)
          ..where(
            (t) => t.noteId.equals(noteId) & t.deletedAt.isNull(),
          )
          ..orderBy([
            (t) => OrderingTerm.desc(t.createdAt),
            (t) => OrderingTerm.desc(t.id),
          ])
          ..limit(5))
        .get();
  }

  /// Restore revision into live note as draft. Does not create a revision.
  Future<bool> restoreNoteRevision({
    required int noteId,
    required int revisionId,
  }) async {
    final note = await getNote(noteId);
    if (note == null || note.deletedAt != null) return false;
    final rev = await (select(noteRevisions)
          ..where(
            (t) =>
                t.id.equals(revisionId) &
                t.noteId.equals(noteId) &
                t.deletedAt.isNull(),
          ))
        .getSingleOrNull();
    if (rev == null) return false;
    await (update(notes)..where((t) => t.id.equals(noteId))).write(
      NotesCompanion(
        subjective: Value(rev.subjective),
        objective: Value(rev.objective),
        assessment: Value(rev.assessment),
        plan: Value(rev.plan),
        status: const Value(NoteStatus.draft),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    return true;
  }

  Future<NoteRevision?> _newestRevisionForNote(int noteId) {
    return (select(noteRevisions)
          ..where(
            (t) => t.noteId.equals(noteId) & t.deletedAt.isNull(),
          )
          ..orderBy([
            (t) => OrderingTerm.desc(t.createdAt),
            (t) => OrderingTerm.desc(t.id),
          ])
          ..limit(1))
        .getSingleOrNull();
  }

  /// Insert revision when content differs from newest (unless [force]).
  /// Returns true when a row was inserted. Cap 5 via soft-delete prune.
  Future<bool> _maybeInsertRevision({
    required Note note,
    required String subjective,
    required String objective,
    required String assessment,
    required String plan,
    required NoteRevisionReason reason,
    required DateTime at,
    bool force = false,
  }) async {
    if (!force) {
      final newest = await _newestRevisionForNote(note.id);
      if (newest != null &&
          _soapExactEquals(
            newest.subjective,
            newest.objective,
            newest.assessment,
            newest.plan,
            subjective,
            objective,
            assessment,
            plan,
          )) {
        return false;
      }
    }
    final uid = NotesAuth.currentUser?.uid ?? '';
    var practitioner = note.practitionerUid;
    if (practitioner.isEmpty) practitioner = uid;
    await into(noteRevisions).insert(
      NoteRevisionsCompanion.insert(
        remoteId: Value(newRemoteId()),
        noteRemoteId: note.remoteId,
        noteId: note.id,
        practitionerUid: Value(practitioner),
        subjective: Value(subjective),
        objective: Value(objective),
        assessment: Value(assessment),
        plan: Value(plan),
        reason: reason,
        createdByUid: Value(uid),
        createdAt: Value(at),
        updatedAt: Value(at),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    await _pruneNoteRevisionsToFive(note.id);
    return true;
  }

  Future<void> _pruneNoteRevisionsToFive(int noteId) async {
    final rows = await (select(noteRevisions)
          ..where(
            (t) => t.noteId.equals(noteId) & t.deletedAt.isNull(),
          )
          ..orderBy([
            (t) => OrderingTerm.desc(t.createdAt),
            (t) => OrderingTerm.desc(t.id),
          ]))
        .get();
    if (rows.length <= 5) return;
    final now = DateTime.now();
    for (final old in rows.skip(5)) {
      await (update(noteRevisions)..where((t) => t.id.equals(old.id))).write(
        NoteRevisionsCompanion(
          deletedAt: Value(now),
          updatedAt: Value(now),
          syncStatus: const Value(RowSyncStatus.pending),
        ),
      );
    }
  }

  static bool _soapTextEmpty(
    String subjective,
    String objective,
    String assessment,
    String plan,
  ) {
    return subjective.trim().isEmpty &&
        objective.trim().isEmpty &&
        assessment.trim().isEmpty &&
        plan.trim().isEmpty;
  }

  static bool _soapExactEquals(
    String aS,
    String aO,
    String aA,
    String aP,
    String bS,
    String bO,
    String bA,
    String bP,
  ) {
    return aS == bS && aO == bO && aA == bA && aP == bP;
  }

  /// Empty S/O/A/P notes (web Today “Open SOAP drafts”), newest first.
  ///
  /// SQL trim uses the same whitespace set as [String.trim], so a filled note
  /// save does not pull every SOAP body into Dart.
  Stream<List<({Note note, Client client})>> watchOpenSoapDrafts({
    int limit = 20,
  }) {
    final query = select(notes).join([
      innerJoin(clients, clients.id.equalsExp(notes.clientId)),
    ])
      ..where(
        notes.deletedAt.isNull() &
            clients.deletedAt.isNull() &
            _sqlBlank(notes.subjective) &
            _sqlBlank(notes.objective) &
            _sqlBlank(notes.assessment) &
            _sqlBlank(notes.plan),
      )
      ..orderBy([OrderingTerm.desc(notes.updatedAt)]);
    return query.watch().map((rows) {
      final out = <({Note note, Client client})>[];
      for (final row in rows) {
        final note = row.readTable(notes);
        if (!_noteIsEmptyDraft(note)) continue;
        out.add((note: note, client: row.readTable(clients)));
        if (out.length >= limit) break;
      }
      return out;
    }).distinct(_sameDraftRows);
  }

  /// Next non-cancelled appointment for [practitionerUid] on/after [day]
  /// midnight (Today “Up next”). Defaults to the signed-in member.
  Stream<({Appointment appointment, Client client})?>
      watchNextAppointmentOnOrAfter(
    DateTime day, {
    String? practitionerUid,
  }) {
    final uid = practitionerUid ?? NotesAuth.currentUser?.uid ?? '';
    final start = DateTime(day.year, day.month, day.day);
    final query = select(appointments).join([
      innerJoin(clients, clients.id.equalsExp(appointments.clientId)),
    ])
      ..where(
        appointments.startsAt.isBiggerOrEqualValue(start) &
            appointments.deletedAt.isNull() &
            clients.deletedAt.isNull() &
            appointments.practitionerUid.equals(uid) &
            appointments.status
                .equals(AppointmentStatus.cancelled.index)
                .not(),
      )
      ..orderBy([OrderingTerm.asc(appointments.startsAt)])
      ..limit(1);
    return query.watch().map((rows) {
      if (rows.isEmpty) return null;
      final row = rows.first;
      return (
        appointment: row.readTable(appointments),
        client: row.readTable(clients),
      );
    });
  }

  static bool _noteIsEmptyDraft(Note note) {
    return note.subjective.trim().isEmpty &&
        note.objective.trim().isEmpty &&
        note.assessment.trim().isEmpty &&
        note.plan.trim().isEmpty;
  }

  /// Dart [String.trim] whitespace plus BOM. SQLite `trim(x)` only strips
  /// U+0020, which would drop newline-only drafts from [watchOpenSoapDrafts].
  static const _dartTrimChars =
      '\u0009\u000A\u000B\u000C\u000D\u0020\u0085\u00A0\u1680'
      '\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200A'
      '\u2028\u2029\u202F\u205F\u3000\uFEFF';


  /// Copy S/O/A/P (+ typed answers envelope) from [source] into [targetId].
  Future<bool> copySoapIntoNote({
    required int targetId,
    required Note source,
  }) async {
    final target = await getNote(targetId);
    if (target == null) return false;
    await (update(notes)..where((t) => t.id.equals(targetId))).write(
      NotesCompanion(
        subjective: Value(source.subjective),
        objective: Value(source.objective),
        assessment: Value(source.assessment),
        plan: Value(source.plan),
        addendum: Value(source.addendum),
        status: target.status == NoteStatus.published
            ? const Value(NoteStatus.draft)
            : const Value.absent(),
        updatedAt: Value(DateTime.now()),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    return true;
  }

  Stream<List<Template>> watchOrgTemplates() {
    return (select(templates)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .watch();
  }

  Future<List<Template>> listOrgTemplates() {
    return (select(templates)
          ..where((t) => t.deletedAt.isNull())
          ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
        .get();
  }

  /// Insert, or update the row with [remoteId]. [createdBy] is set only on insert.
  /// Updates require the caller to be the stored creator when one is set.
  ///
  /// One card per template: Save draft of a published row writes
  /// [draftOverlayJson] in place (keeps [published] true + live body). Publish
  /// promotes the working body to the live columns and clears the overlay.
  Future<Template> saveOrgTemplate({
    String? remoteId,
    required String name,
    required String description,
    required String fieldsJson,
    required String createdBy,
    String createdByName = '',
    bool published = false,
  }) async {
    final now = DateTime.now();
    final trimmed = name.trim().isEmpty ? 'Untitled template' : name.trim();
    if (remoteId != null && remoteId.isNotEmpty) {
      final existing = await (select(templates)
            ..where((t) => t.remoteId.equals(remoteId)))
          .getSingleOrNull();
      if (existing != null) {
        if (existing.createdBy.isNotEmpty && existing.createdBy != createdBy) {
          throw StateError('Only the template creator can edit it.');
        }
        final fillName = existing.createdByName.trim().isEmpty &&
            existing.createdBy.isNotEmpty &&
            existing.createdBy == createdBy &&
            createdByName.trim().isNotEmpty;
        final TemplatesCompanion companion;
        if (published) {
          companion = TemplatesCompanion(
            name: Value(trimmed),
            description: Value(description),
            fieldsJson: Value(fieldsJson),
            published: const Value(true),
            draftOverlayJson: const Value(''),
            createdByName: fillName
                ? Value(createdByName.trim())
                : const Value.absent(),
            updatedAt: Value(now),
            syncStatus: const Value(RowSyncStatus.pending),
          );
        } else if (existing.published) {
          companion = TemplatesCompanion(
            draftOverlayJson: Value(
              encodeTemplateDraftOverlay(
                name: trimmed,
                description: description,
                fieldsJson: fieldsJson,
              ),
            ),
            createdByName: fillName
                ? Value(createdByName.trim())
                : const Value.absent(),
            updatedAt: Value(now),
            syncStatus: const Value(RowSyncStatus.pending),
          );
        } else {
          companion = TemplatesCompanion(
            name: Value(trimmed),
            description: Value(description),
            fieldsJson: Value(fieldsJson),
            published: const Value(false),
            draftOverlayJson: const Value(''),
            createdByName: fillName
                ? Value(createdByName.trim())
                : const Value.absent(),
            updatedAt: Value(now),
            syncStatus: const Value(RowSyncStatus.pending),
          );
        }
        await (update(templates)..where((t) => t.id.equals(existing.id)))
            .write(companion);
        _notifyDirty();
        return (select(templates)..where((t) => t.id.equals(existing.id)))
            .getSingle();
      }
    }
    final id = (remoteId != null && remoteId.isNotEmpty)
        ? remoteId
        : newRemoteId();
    final localId = await into(templates).insert(
      TemplatesCompanion.insert(
        remoteId: Value(id),
        name: trimmed,
        description: Value(description),
        fieldsJson: Value(fieldsJson),
        createdBy: Value(createdBy),
        createdByName: Value(createdByName.trim()),
        published: Value(published),
        draftOverlayJson: const Value(''),
        createdAt: Value(now),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    return (select(templates)..where((t) => t.id.equals(localId))).getSingle();
  }

  /// Rename the live title. Creator-only when [createdBy] is set on the row.
  Future<Template> renameOrgTemplate({
    required String remoteId,
    required String name,
    required String renamedBy,
  }) async {
    final existing = await (select(templates)
          ..where((t) => t.remoteId.equals(remoteId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    if (existing == null) {
      throw StateError('Template not found.');
    }
    if (existing.createdBy.isNotEmpty && existing.createdBy != renamedBy) {
      throw StateError('Only the template creator can edit it.');
    }
    final trimmed = name.trim().isEmpty ? 'Untitled template' : name.trim();
    if (trimmed == existing.name) return existing;
    final now = DateTime.now();
    await (update(templates)..where((t) => t.id.equals(existing.id))).write(
      TemplatesCompanion(
        name: Value(trimmed),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
    return (select(templates)..where((t) => t.id.equals(existing.id)))
        .getSingle();
  }

  /// Soft-delete. Creator-only when [createdBy] is set on the row.
  Future<void> deleteOrgTemplate({
    required String remoteId,
    required String deletedBy,
  }) async {
    final existing = await (select(templates)
          ..where((t) => t.remoteId.equals(remoteId) & t.deletedAt.isNull()))
        .getSingleOrNull();
    if (existing == null) return;
    if (existing.createdBy.isNotEmpty && existing.createdBy != deletedBy) {
      throw StateError('Only the template creator can delete it.');
    }
    final now = DateTime.now();
    await (update(templates)..where((t) => t.id.equals(existing.id))).write(
      TemplatesCompanion(
        deletedAt: Value(now),
        updatedAt: Value(now),
        syncStatus: const Value(RowSyncStatus.pending),
      ),
    );
    _notifyDirty();
  }

  /// Stamp [uid] onto a row that was saved before we knew the author.
  /// Does not rewrite an author that is already set.
  Future<Template> ensureTemplateCreator(
    Template row, {
    required String uid,
    String name = '',
  }) async {
    if (uid.isEmpty || row.createdBy.isNotEmpty) return row;
    final byName =
        row.createdByName.trim().isNotEmpty ? row.createdByName : name.trim();
    await (update(templates)..where((t) => t.id.equals(row.id))).write(
      TemplatesCompanion(createdBy: Value(uid), createdByName: Value(byName)),
    );
    return (select(templates)..where((t) => t.id.equals(row.id))).getSingle();
  }

  /// Pull path. Keeps a stored [createdBy] so a later write cannot reassign it.
  Future<void> applyRemoteOrgTemplate({
    required String remoteId,
    required String name,
    required String description,
    required String fieldsJson,
    required String createdBy,
    required String createdByName,
    required DateTime createdAt,
    required DateTime updatedAt,
    DateTime? deletedAt,
    required bool pending,
    bool published = true,
    String draftOverlayJson = '',
  }) async {
    final existing = await (select(templates)
          ..where((t) => t.remoteId.equals(remoteId)))
        .getSingleOrNull();
    if (existing != null &&
        !remoteWinsLww(existing.updatedAt.toUtc(), updatedAt.toUtc())) {
      return;
    }
    final by = (existing != null && existing.createdBy.isNotEmpty)
        ? existing.createdBy
        : createdBy;
    final byName = (existing != null && existing.createdByName.isNotEmpty)
        ? existing.createdByName
        : createdByName;
    final companion = TemplatesCompanion(
      remoteId: Value(remoteId),
      name: Value(name.trim().isEmpty ? 'Untitled template' : name.trim()),
      description: Value(description),
      fieldsJson: Value(fieldsJson),
      createdBy: Value(by),
      createdByName: Value(byName),
      published: Value(published),
      draftOverlayJson: Value(draftOverlayJson),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: Value(deletedAt),
      syncStatus: Value(pending ? RowSyncStatus.pending : RowSyncStatus.synced),
    );
    if (existing == null) {
      await into(templates).insert(companion);
    } else {
      await (update(templates)..where((t) => t.id.equals(existing.id)))
          .write(companion);
    }
  }

  static String? _blankToNull(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }
}
