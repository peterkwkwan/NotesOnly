import 'package:flutter/material.dart';

import '../../data/appointment_overlap.dart';
import '../../data/apricot_link_snack.dart';
import '../../data/auth.dart';
import '../../data/calendar_billing.dart';
import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../data/org.dart';
import '../../data/org_directory.dart';
import '../../data/visit_reason_prices.dart';
import '../../theme/theme.dart';
import '../../widgets/picker_sheet.dart';
import '../../widgets/show_snack.dart';
import '../appointments/appointment_form_screen.dart';
import '../appointments/visit_reason_field.dart';
import '../clients/client_format.dart';
import '../notes/note_format.dart';
import '../notes/open_note.dart';
import '../shell/desktop_chrome.dart';
import 'calendar_practitioner_colors.dart';
import 'calendar_practitioner_filter.dart';

enum _CalView { day, week, month }

String _shortPersonName(String full) {
  final t = full.trim();
  if (t.isEmpty) return '?';
  if (t.contains('@')) {
    final local = t.split('@').first;
    final parts = local.split(RegExp(r'[._\-+]+'));
    final first = parts.isEmpty ? local : parts.first;
    if (first.isEmpty) return local;
    return '${first[0].toUpperCase()}${first.substring(1)}';
  }
  return t.split(RegExp(r'\s+')).first;
}

const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// Sunday-first (Google Calendar style). Index with `date.weekday % 7`.
const _weekdayShort = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Start of the week containing [d], Sunday through Saturday.
DateTime _sundayOf(DateTime d) {
  final day = _dateOnly(d);
  return day.subtract(Duration(days: day.weekday % 7));
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

int _parseHour(String hhmm) {
  final parts = hhmm.split(':');
  return int.tryParse(parts.first) ?? 9;
}

String _hhmm(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Snap a grid Y offset to the same 30-min slots as [_DayColumn] taps.
TimeOfDay _timeFromGridY(double dy, {required double hourH, int startHour = 0}) {
  final slot = (dy / (hourH / 2)).floor();
  final totalMins = (startHour * 60 + slot * 30).clamp(0, 24 * 60 - 30);
  return TimeOfDay(hour: totalMins ~/ 60, minute: totalMins % 60);
}

String _weekRangeLabel(DateTime sunday) {
  final saturday = sunday.add(const Duration(days: 6));
  if (sunday.month == saturday.month) {
    return '${sunday.day}–${saturday.day} ${_monthNames[sunday.month - 1]} ${sunday.year}';
  }
  if (sunday.year == saturday.year) {
    return '${sunday.day} ${_monthNames[sunday.month - 1]} – '
        '${saturday.day} ${_monthNames[saturday.month - 1]} ${sunday.year}';
  }
  return '${sunday.day} ${_monthNames[sunday.month - 1]} ${sunday.year} – '
      '${saturday.day} ${_monthNames[saturday.month - 1]} ${saturday.year}';
}

/// Grid equality. Sync metadata and unpainted client columns must not rebuild.
bool sameVisibleCalendarRows(
  List<({Appointment appointment, Client client})> a,
  List<({Appointment appointment, Client client})> b,
) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final ap = a[i].appointment;
    final bp = b[i].appointment;
    if (ap.id != bp.id ||
        ap.startsAt != bp.startsAt ||
        ap.endsAt != bp.endsAt ||
        ap.status != bp.status ||
        ap.practitionerUid != bp.practitionerUid ||
        ap.visitReason != bp.visitReason) {
      return false;
    }
    final ac = a[i].client;
    final bc = b[i].client;
    if (ac.id != bc.id ||
        ac.firstName != bc.firstName ||
        ac.lastName != bc.lastName) {
      return false;
    }
  }
  return true;
}

/// Create-panel picker. Diagnosis, notes, and sync status are not in the list.
bool _samePickerClients(List<Client> a, List<Client> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i];
    final y = b[i];
    if (x.id != y.id ||
        x.firstName != y.firstName ||
        x.lastName != y.lastName ||
        x.phone != y.phone) {
      return false;
    }
  }
  return true;
}

/// Figma `NotesOnly · Calendar` page body (desktop shell supplies chrome).
class WebCalendarPage extends StatefulWidget {
  const WebCalendarPage({super.key});

  @override
  State<WebCalendarPage> createState() => _WebCalendarPageState();
}

class _WebCalendarPageState extends State<WebCalendarPage> {
  late DateTime _anchor; // week Sunday for week view; day for day; month for month
  late DateTime _selected;
  _CalView _view = _CalView.week;
  bool _showBillableTotals = true;
  bool _panelOpen = false;
  late TimeOfDay _starts;
  late TimeOfDay _ends;
  int _durationMins = 60;
  int? _clientId;
  final _notesCtrl = TextEditingController();
  final _visitReasonCtrl = TextEditingController();
  bool _saving = false;
  bool? _hasNote;
  ({Appointment appointment, Client client})? _reassign;
  String? _reassignUid;
  /// Create-panel practitioner; Owner/Admin may change via picker.
  String _createPractitionerUid = '';
  List<OrgMember> _members = const [];
  List<OrgRole> _actorRoles = const [];
  bool _canReassign = false;
  bool _rosterStarted = false;
  String _selfUid = '';
  String _orgId = '';
  Set<String> _filterUids = {};
  Map<String, String> _memberNames = {};
  List<OrgMember>? _rosterMembers;
  String? _rosterSelf;
  List<String>? _rosterUidsCache;
  List<({Appointment appointment, Client client})>? _filteredSource;
  Set<String>? _filteredUidsSeen;
  List<({Appointment appointment, Client client})>? _filteredCache;

  /// Latest week/day grid geometry for drag-reschedule drops.
  final GlobalKey _scheduleGridKey = GlobalKey();
  List<DateTime> _gridDays = const [];
  double _gridColW = 0;
  // Held so StreamBuilder does not resubscribe (and rebuild the grid) on setState.
  AppDatabase? _streamDb;
  late Stream<String?> _nameStream;
  late Stream<int> _minsStream;
  late Stream<(String, String)> _hoursStream;
  late Stream<String> _tzStream;
  DateTime? _apptStart;
  DateTime? _apptEnd;
  Stream<List<({Appointment appointment, Client client})>>? _apptStream;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selected = _dateOnly(now);
    _anchor = _sundayOf(now);
    _starts = nextWholeHour(now);
    _ends = addMinutesToTimeOfDay(_starts, _durationMins);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _loadDefaultDuration());
  }

  Future<void> _loadDefaultDuration() async {
    final mins =
        await AppDatabaseProvider.of(context).getDefaultAppointmentMinutes();
    if (!mounted) return;
    setState(() {
      _durationMins = AppDatabase.snapAppointmentDuration(mins);
      if (_reassign == null) {
        _ends = addMinutesToTimeOfDay(_starts, _durationMins);
      }
    });
  }

  Future<void> _pickDuration() async {
    final picked = await showPelviPickerSheet<int>(
      context: context,
      title: 'Duration',
      selected: AppDatabase.appointmentDurationChoices.contains(_durationMins)
          ? _durationMins
          : AppDatabase.snapAppointmentDuration(_durationMins),
      options: [
        for (final m in AppDatabase.appointmentDurationChoices)
          PelviPickerOption(value: m, label: '$m min'),
      ],
    );
    if (picked == null) return;
    setState(() {
      _durationMins = picked;
      _ends = addMinutesToTimeOfDay(_starts, picked);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final db = AppDatabaseProvider.of(context);
    if (!identical(_streamDb, db)) {
      _streamDb = db;
      _nameStream = db.watchPractitionerName();
      _minsStream = db.watchDefaultAppointmentMinutes();
      _hoursStream = db.watchClinicHours();
      _tzStream = db.watchTimezone();
      _apptStart = null;
      _apptEnd = null;
      _apptStream = null;
    }
    if (_rosterStarted) return;
    _rosterStarted = true;
    _loadRoster();
  }

  /// Month shown in the billing summary (subtitle month).
  DateTime get _billingMonth {
    final ref = _view == _CalView.month ? _anchor : _selected;
    return DateTime(ref.year, ref.month);
  }

  Stream<List<({Appointment appointment, Client client})>> _appointments(
    AppDatabase db,
  ) {
    // Include the billing month so week/day views can total the full month.
    final billStart = _billingMonth;
    final billEnd = DateTime(billStart.year, billStart.month + 1);
    var start = _rangeStart;
    var end = _rangeEnd;
    if (billStart.isBefore(start)) start = billStart;
    if (billEnd.isAfter(end)) end = billEnd;
    final current = _apptStream;
    if (current != null && _apptStart == start && _apptEnd == end) {
      return current;
    }
    _apptStart = start;
    _apptEnd = end;
    return _apptStream = db
        .watchAppointmentsWithClientInRange(start, end)
        .distinct(sameVisibleCalendarRows);
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    _visitReasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRoster() async {
    try {
      final db = AppDatabaseProvider.of(context);
      final orgId = await db.getSetting(AppDatabase.activeOrgIdKey);
      final roles =
          parseOrgRoles(await db.getSetting(AppDatabase.activeOrgRolesKey));
      final self = NotesAuth.currentUser?.uid ?? '';
      if (!mounted) return;
      setState(() {
        _actorRoles = roles;
        _canReassign = mayReassignBooking(roles);
        _selfUid = self;
        _orgId = orgId ?? '';
      });
      if (orgId == null || orgId.isEmpty) {
        if (self.isNotEmpty && _filterUids.isEmpty) {
          setState(() => _filterUids = {self});
        }
        return;
      }
      final members = await OrgDirectory().listMembers(orgId);
      final bookable = [
        for (final m in members)
          if (isBookablePractitioner(m)) m,
      ];
      final names = <String, String>{};
      for (final m in bookable) {
        final stored = await db.getPractitionerName(uid: m.uid);
        final label = (stored != null && stored.trim().isNotEmpty)
            ? stored.trim()
            : memberLabel(m);
        names[m.uid] = label;
      }
      if (self.isNotEmpty) {
        final selfName = await db.getPractitionerName(uid: self);
        if (selfName != null && selfName.trim().isNotEmpty) {
          names[self] = selfName.trim();
        }
      }
      if (!mounted) return;
      final bookableUids = {for (final m in bookable) m.uid};
      var selected = <String>{};
      final raw =
          await db.getSetting(calendarFilterUidsKey(orgId, self));
      for (final uid in parseCalendarFilterUids(raw)) {
        if (bookableUids.contains(uid) || uid == self) selected.add(uid);
      }
      if (selected.isEmpty) {
        if (self.isNotEmpty &&
            (bookableUids.contains(self) || bookableUids.isEmpty)) {
          selected = {self};
        } else if (bookable.isNotEmpty) {
          selected = {bookable.first.uid};
        }
      }
      if (selected.length > maxCalendarPractitioners) {
        selected = selected.take(maxCalendarPractitioners).toSet();
      }
      setState(() {
        _members = members;
        _memberNames = names;
        _filterUids = selected;
        if (_createPractitionerUid.isEmpty && self.isNotEmpty) {
          _createPractitionerUid = self;
        }
      });
    } catch (_) {
      // Offline or signed out: the panel still shows the booked uid.
      final self = NotesAuth.currentUser?.uid ?? '';
      if (!mounted || self.isEmpty) return;
      setState(() {
        if (_filterUids.isEmpty) _filterUids = {self};
        if (_createPractitionerUid.isEmpty) _createPractitionerUid = self;
      });
    }
  }

  List<OrgMember> get _bookableMembers => [
        for (final m in _members)
          if (isBookablePractitioner(m)) m,
      ];

  List<String> get _rosterUids {
    final cached = _rosterUidsCache;
    if (cached != null &&
        identical(_rosterMembers, _members) &&
        _rosterSelf == _selfUid) {
      return cached;
    }
    _rosterMembers = _members;
    _rosterSelf = _selfUid;
    final uids = [for (final m in _bookableMembers) m.uid];
    if (_selfUid.isNotEmpty && !uids.contains(_selfUid)) {
      _rosterUidsCache = [_selfUid, ...uids];
    } else {
      _rosterUidsCache = uids;
    }
    return _rosterUidsCache!;
  }

  bool _matchesFilter(String practitionerUid) => matchesCalendarFilter(
        filterUids: _filterUids,
        practitionerUid: practitionerUid,
        selfUid: _selfUid,
      );

  bool _canMutateAppt(Appointment a) {
    // Match Drift: no signed-in uid → skip role gate (tests / pre-roster).
    if (_selfUid.isEmpty) return true;
    return mayMutateBooking(
      actor: _actorRoles,
      selfUid: _selfUid,
      practitionerUid: a.practitionerUid,
    );
  }

  List<({Appointment appointment, Client client})> _filteredRows(
    List<({Appointment appointment, Client client})> rows,
  ) {
    final cached = _filteredCache;
    if (cached != null &&
        identical(rows, _filteredSource) &&
        identical(_filterUids, _filteredUidsSeen)) {
      return cached;
    }
    _filteredSource = rows;
    _filteredUidsSeen = _filterUids;
    if (_filterUids.isEmpty) {
      _filteredCache = rows;
      return rows;
    }
    _filteredCache = [
      for (final r in rows)
        if (_matchesFilter(r.appointment.practitionerUid)) r,
    ];
    return _filteredCache!;
  }

  String _nameForUid(String uid) {
    final stored = _memberNames[uid];
    if (stored != null && stored.isNotEmpty) return stored;
    for (final m in _members) {
      if (m.uid == uid) return memberLabel(m);
    }
    return uid;
  }

  Future<void> _persistFilter() async {
    if (_orgId.isEmpty || _selfUid.isEmpty) return;
    try {
      final db = AppDatabaseProvider.of(context);
      await db.setSetting(
        calendarFilterUidsKey(_orgId, _selfUid),
        encodeCalendarFilterUids(_filterUids),
      );
    } catch (_) {}
  }

  void _toggleFilterUid(String uid) {
    final next = {..._filterUids};
    if (next.contains(uid)) {
      if (next.length <= 1) return;
      next.remove(uid);
    } else {
      if (next.length >= maxCalendarPractitioners) return;
      next.add(uid);
    }
    setState(() => _filterUids = next);
    _persistFilter();
  }

  void _filterOnlyMe() {
    final me = _selfUid.isNotEmpty
        ? _selfUid
        : (_bookableMembers.isNotEmpty ? _bookableMembers.first.uid : '');
    if (me.isEmpty) return;
    setState(() => _filterUids = {me});
    _persistFilter();
  }

  DateTime get _rangeStart {
    return switch (_view) {
      _CalView.day => _selected,
      _CalView.week => _sundayOf(_anchor),
      _CalView.month => DateTime(_anchor.year, _anchor.month),
    };
  }

  DateTime get _rangeEnd {
    return switch (_view) {
      _CalView.day => _selected.add(const Duration(days: 1)),
      _CalView.week => _sundayOf(_anchor).add(const Duration(days: 7)),
      _CalView.month => DateTime(_anchor.year, _anchor.month + 1),
    };
  }

  List<DateTime> get _visibleDays {
    return switch (_view) {
      _CalView.day => [_selected],
      _CalView.week => [
          for (var i = 0; i < 7; i++)
            _sundayOf(_anchor).add(Duration(days: i)),
        ],
      _CalView.month => const [],
    };
  }

  void _goToday() {
    final now = DateTime.now();
    setState(() {
      _selected = _dateOnly(now);
      _anchor = _view == _CalView.month
          ? DateTime(now.year, now.month)
          : _sundayOf(now);
      _starts = nextWholeHour(now);
      _ends = addMinutesToTimeOfDay(_starts, _durationMins);
    });
  }

  void _shift(int delta) {
    setState(() {
      switch (_view) {
        case _CalView.day:
          _selected = _selected.add(Duration(days: delta));
          _anchor = _sundayOf(_selected);
        case _CalView.week:
          _anchor = _sundayOf(_anchor).add(Duration(days: 7 * delta));
          _selected = _anchor;
        case _CalView.month:
          _anchor = DateTime(_anchor.year, _anchor.month + delta);
          _selected = DateTime(_anchor.year, _anchor.month, 1);
      }
    });
  }

  void _openPanel({DateTime? day, TimeOfDay? starts}) {
    final d = day ?? _selected;
    final s = starts ?? nextWholeHour();
    setState(() {
      _panelOpen = true;
      _reassign = null;
      _reassignUid = null;
      _createPractitionerUid = _selfUid;
      _hasNote = null;
      _selected = _dateOnly(d);
      _starts = s;
      _ends = addMinutesToTimeOfDay(s, _durationMins);
      _clientId = null;
      _notesCtrl.clear();
      _visitReasonCtrl.clear();
    });
  }

  void _openReassign(
    ({Appointment appointment, Client client}) row, {
    int defaultMins = 60,
  }) {
    final start = row.appointment.startsAt;
    final end = appointmentEffectiveEnd(
      start,
      row.appointment.endsAt,
      defaultMins,
    );
    final span = end.difference(start).inMinutes;
    setState(() {
      _reassign = row;
      _reassignUid = row.appointment.practitionerUid;
      _panelOpen = true;
      _selected = _dateOnly(start);
      _starts = TimeOfDay(hour: start.hour, minute: start.minute);
      _ends = TimeOfDay(hour: end.hour, minute: end.minute);
      _durationMins = AppDatabase.snapAppointmentDuration(
        span > 0 ? span : defaultMins,
      );
      _notesCtrl.text = row.appointment.notes ?? '';
      _visitReasonCtrl.text = row.appointment.visitReason ?? '';
      _hasNote = null;
      if (_view == _CalView.week) _anchor = _sundayOf(_selected);
    });
    _loadHasNote(row.appointment.id);
  }

  Future<void> _loadHasNote(int appointmentId) async {
    final note = await AppDatabaseProvider.of(context)
        .getNoteForAppointment(appointmentId);
    if (!mounted || _reassign?.appointment.id != appointmentId) return;
    setState(() => _hasNote = note != null);
  }

  void _closePanel() {
    setState(() {
      _panelOpen = false;
      _reassign = null;
      _reassignUid = null;
      _hasNote = null;
      _notesCtrl.clear();
      _visitReasonCtrl.clear();
    });
  }

  Future<void> _openSoapForReassign() async {
    final row = _reassign;
    if (row == null) return;
    final startsAt = DateTime(
      _selected.year,
      _selected.month,
      _selected.day,
      _starts.hour,
      _starts.minute,
    );
    await openNoteForAppointment(
      context,
      appointmentId: row.appointment.id,
      clientId: row.client.id,
      noteDate: startsAt,
    );
    if (!mounted) return;
    await _loadHasNote(row.appointment.id);
  }

  /// Same client / duration / practitioner; today + next whole hour; empty notes.
  void _bookAgainFromReassign(int defaultMins) {
    final row = _reassign;
    if (row == null || _saving) return;
    final appt = row.appointment;
    final end = appointmentEffectiveEnd(
      appt.startsAt,
      appt.endsAt,
      defaultMins,
    );
    final duration = AppDatabase.snapAppointmentDuration(
      end.difference(appt.startsAt).inMinutes,
    );
    final now = DateTime.now();
    final day = _dateOnly(now);
    final starts = nextWholeHour(now);
    setState(() {
      _reassign = null;
      _reassignUid = null;
      _hasNote = null;
      _panelOpen = true;
      _selected = day;
      _starts = starts;
      _durationMins = duration;
      _ends = addMinutesToTimeOfDay(starts, duration);
      _clientId = row.client.id;
      _createPractitionerUid =
          appt.practitionerUid.isNotEmpty ? appt.practitionerUid : _selfUid;
      _notesCtrl.clear();
      _visitReasonCtrl.clear();
      if (_view == _CalView.week) _anchor = _sundayOf(_selected);
    });
  }

  Future<void> _saveEdit(AppDatabase db, int defaultMins) async {
    final row = _reassign;
    if (row == null || _saving) return;
    if (_visitReasonCtrl.text.trim().isEmpty) {
      showPelviSnackBar(context, 'Enter a visit reason');
      return;
    }
    if (!_canMutateAppt(row.appointment)) {
      showPelviSnackBar(
        context,
        'Only an owner or admin can change another practitioner\'s booking',
      );
      return;
    }
    final uid = _reassignUid ?? row.appointment.practitionerUid;
    final pracChanged = uid != row.appointment.practitionerUid;
    if (pracChanged) {
      if (!_canReassign || uid.isEmpty) {
        showPelviSnackBar(context, 'Choose an active practitioner');
        return;
      }
      OrgMember? target;
      for (final member in _members) {
        if (member.uid == uid) target = member;
      }
      if (target == null || !isBookablePractitioner(target)) {
        showPelviSnackBar(context, 'Choose an active practitioner');
        return;
      }
    }
    final startsAt = DateTime(
      _selected.year,
      _selected.month,
      _selected.day,
      _starts.hour,
      _starts.minute,
    );
    var endsAt = DateTime(
      _selected.year,
      _selected.month,
      _selected.day,
      _ends.hour,
      _ends.minute,
    );
    if (!endsAt.isAfter(startsAt)) {
      endsAt = startsAt.add(Duration(minutes: defaultMins));
    }
    setState(() => _saving = true);
    try {
      await db.updateAppointment(
        id: row.appointment.id,
        startsAt: startsAt,
        endsAt: endsAt,
        notes: _notesCtrl.text,
        visitReason: _visitReasonCtrl.text,
        practitionerUid: pracChanged ? uid : null,
      );
      watchApricotAfterSave(db, row.appointment.id);
      if (!mounted) return;
      setState(() {
        _reassign = null;
        _reassignUid = null;
        _hasNote = null;
        _panelOpen = false;
        _notesCtrl.clear();
        _visitReasonCtrl.clear();
      });
      showPelviSnackBar(context, 'Appointment saved');
    } on AppointmentConflictException catch (e) {
      if (!mounted) return;
      showPelviSnackBar(
        context,
        appointmentConflictCopy(
          clientName: clientDisplayName(e.client),
          startsAt: e.appointment.startsAt,
        ),
      );
    } catch (e) {
      if (mounted) showPelviSnackBar(context, 'Could not save: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _rescheduleByDrag(
    AppDatabase db,
    ({Appointment appointment, Client client}) row,
    DateTime newStartsAt,
    int defaultMins,
  ) async {
    final old = row.appointment;
    if (!_canMutateAppt(old)) {
      showPelviSnackBar(
        context,
        'Only an owner or admin can change another practitioner\'s booking',
      );
      return;
    }
    final oldEnd = appointmentEffectiveEnd(old.startsAt, old.endsAt, defaultMins);
    final duration = oldEnd.difference(old.startsAt);
    final newEndsAt = newStartsAt.add(duration);
    if (newStartsAt.isAtSameMomentAs(old.startsAt)) return;
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await db.updateAppointment(
        id: old.id,
        startsAt: newStartsAt,
        endsAt: newEndsAt,
      );
      watchApricotAfterSave(db, old.id);
      if (!mounted) return;
      if (_reassign?.appointment.id == old.id) {
        setState(() {
          _selected = _dateOnly(newStartsAt);
          _starts =
              TimeOfDay(hour: newStartsAt.hour, minute: newStartsAt.minute);
          _ends = TimeOfDay(hour: newEndsAt.hour, minute: newEndsAt.minute);
          if (_view == _CalView.week) _anchor = _sundayOf(_selected);
        });
      }
    } on AppointmentConflictException catch (e) {
      if (!mounted) return;
      showPelviSnackBar(
        context,
        appointmentConflictCopy(
          clientName: clientDisplayName(e.client),
          startsAt: e.appointment.startsAt,
        ),
      );
    } catch (e) {
      if (mounted) showPelviSnackBar(context, 'Could not reschedule: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _onAppointmentDragEnd(
    AppDatabase db,
    ({Appointment appointment, Client client}) row,
    DraggableDetails details,
    int defaultMins,
  ) {
    final gridCtx = _scheduleGridKey.currentContext;
    if (gridCtx == null || _gridDays.isEmpty || _gridColW <= 0) {
      _openReassign(row, defaultMins: defaultMins);
      return;
    }
    final box = gridCtx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) {
      _openReassign(row, defaultMins: defaultMins);
      return;
    }
    final local = box.globalToLocal(details.offset);
    final start = row.appointment.startsAt;
    final originDay = _gridDays.indexWhere((d) => _sameDay(d, start));
    if (originDay < 0) {
      _openReassign(row, defaultMins: defaultMins);
      return;
    }
    final originX = _WeekSchedule._gutter + originDay * _gridColW + 4;
    final originY =
        (start.hour * 60 + start.minute) / 60.0 * _WeekSchedule._hourH;
    // Click / tiny drag: open panel (avoid snapping mid-card to a new slot).
    if ((local.dx - originX).abs() < 12 && (local.dy - originY).abs() < 12) {
      _openReassign(row, defaultMins: defaultMins);
      return;
    }
    final x = local.dx - _WeekSchedule._gutter;
    if (x < 0 || local.dy < 0 || local.dy > box.size.height) {
      _openReassign(row, defaultMins: defaultMins);
      return;
    }
    final dayIndex = (x / _gridColW).floor().clamp(0, _gridDays.length - 1);
    final time = _timeFromGridY(local.dy, hourH: _WeekSchedule._hourH);
    final day = _gridDays[dayIndex];
    final newStartsAt = DateTime(
      day.year,
      day.month,
      day.day,
      time.hour,
      time.minute,
    );
    if (newStartsAt.isAtSameMomentAs(start)) {
      _openReassign(row, defaultMins: defaultMins);
      return;
    }
    _rescheduleByDrag(db, row, newStartsAt, defaultMins);
  }

  Future<void> _deleteAppointment(AppDatabase db) async {
    final row = _reassign;
    if (row == null || _saving || !_canMutateAppt(row.appointment)) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this appointment?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(
              foregroundColor: PelviColors.of(context).danger,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await db.deleteAppointment(row.appointment.id);
      watchApricotAfterSave(db, row.appointment.id);
      if (!mounted) return;
      setState(() {
        _reassign = null;
        _reassignUid = null;
        _hasNote = null;
        _panelOpen = false;
      });
      showPelviSnackBar(context, 'Appointment deleted');
    } catch (e) {
      if (mounted) showPelviSnackBar(context, 'Could not delete: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _save(AppDatabase db, int defaultMins) async {
    final clientId = _clientId;
    if (clientId == null || _saving) return;
    if (_visitReasonCtrl.text.trim().isEmpty) {
      showPelviSnackBar(context, 'Enter a visit reason');
      return;
    }
    final startsAt = DateTime(
      _selected.year,
      _selected.month,
      _selected.day,
      _starts.hour,
      _starts.minute,
    );
    var endsAt = DateTime(
      _selected.year,
      _selected.month,
      _selected.day,
      _ends.hour,
      _ends.minute,
    );
    if (!endsAt.isAfter(startsAt)) {
      endsAt = startsAt.add(Duration(minutes: defaultMins));
    }
    setState(() => _saving = true);
    try {
      final uid = _canReassign && _createPractitionerUid.isNotEmpty
          ? _createPractitionerUid
          : _selfUid;
      final id = await db.insertAppointment(
        clientId: clientId,
        startsAt: startsAt,
        endsAt: endsAt,
        notes: _notesCtrl.text,
        visitReason: _visitReasonCtrl.text,
        practitionerUid: uid.isEmpty ? null : uid,
      );
      watchApricotAfterSave(db, id);
      if (!mounted) return;
      setState(() {
        _panelOpen = false;
        _clientId = null;
        _notesCtrl.clear();
        _visitReasonCtrl.clear();
        _createPractitionerUid = _selfUid;
      });
    } on AppointmentConflictException catch (e) {
      if (!mounted) return;
      showPelviSnackBar(
        context,
        appointmentConflictCopy(
          clientName: clientDisplayName(e.client),
          startsAt: e.appointment.startsAt,
        ),
      );
    } on StateError catch (e) {
      if (!mounted) return;
      showPelviSnackBar(context, e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final db = AppDatabaseProvider.of(context);
    final c = PelviColors.of(context);

    return ColoredBox(
      color: c.canvas,
      child: StreamBuilder<String?>(
        stream: _nameStream,
        builder: (context, nameSnap) {
          return StreamBuilder<int>(
            stream: _minsStream,
            builder: (context, minsSnap) {
              return StreamBuilder<(String, String)>(
                stream: _hoursStream,
                builder: (context, hoursSnap) {
                  return StreamBuilder<String>(
                    stream: _tzStream,
                    builder: (context, tzSnap) {
                      return StreamBuilder<String?>(
                        stream: db.watchSetting(
                          AppDatabase.visitReasonTemplatesKey,
                        ),
                        builder: (context, catalogSnap) {
                          return StreamBuilder<int>(
                            stream: db.watchPractitionerPayoutPercent(),
                            builder: (context, payoutSnap) {
                          return StreamBuilder(
                            stream: _appointments(db),
                            builder: (context, apptSnap) {
                          final practitioner =
                              (nameSnap.data ?? '').trim();
                          final defaultMins = minsSnap.data ?? 60;
                          final hours = hoursSnap.data ??
                              (
                                AppDatabase.defaultClinicHoursStart,
                                AppDatabase.defaultClinicHoursEnd,
                              );
                          final tz = (tzSnap.data ?? 'Asia/Hong_Kong')
                              .trim();
                          final startHour = _parseHour(hours.$1);
                          final endHour = _parseHour(hours.$2);
                          final rows = _filteredRows(
                            apptSnap.data ?? const [],
                          );
                          final catalog =
                              parseVisitReasonCatalog(catalogSnap.data);
                          final payoutPercent = payoutSnap.data ??
                              AppDatabase.defaultPractitionerPayoutPercent;
                          final now = DateTime.now();
                          final monthAppts = [
                            for (final row in rows) row.appointment,
                          ];
                          final billables = billableAppointmentsInMonth(
                            appointments: monthAppts,
                            catalog: catalog,
                            month: _billingMonth,
                            defaultMinutes: defaultMins,
                          );
                          final billing = computeMonthBillingTotals(
                            billables: billables,
                            month: _billingMonth,
                            now: now,
                            payoutPercent: payoutPercent,
                          );
                          // Daily strip covers visible days even when a week
                          // spans two months (month card stays on billing month).
                          final dailySource = <BillableAppointment>[];
                          for (final appt in monthAppts) {
                            final amount = appointmentBillableAmount(
                              appt,
                              catalog,
                              defaultMinutes: defaultMins,
                            );
                            if (amount == null) continue;
                            dailySource.add(
                              BillableAppointment(
                                startsAt: appt.startsAt,
                                amount: amount,
                                status: appt.status,
                              ),
                            );
                          }
                          final dailyBilled = dailyBilledTotals(
                            billables: dailySource,
                            now: now,
                            payoutPercent: payoutPercent,
                          );
                          final draft = _panelOpen && _reassign == null
                              ? (
                                  day: _selected,
                                  starts: _starts,
                                  durationMins: _durationMins,
                                )
                              : null;

                          return LayoutBuilder(
                            builder: (context, constraints) {
                              return SingleChildScrollView(
                                padding: const EdgeInsets.all(32),
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: constraints.maxHeight - 64,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      _Header(
                                        subtitleMonth:
                                            _view == _CalView.month
                                                ? _anchor
                                                : _selected,
                                        onToday: _goToday,
                                        onAdd: () =>
                                            _openPanel(day: _selected),
                                        showSave: _reassign == null &&
                                            _panelOpen &&
                                            _clientId != null,
                                        canSave:
                                            _clientId != null && !_saving,
                                        saving: _saving,
                                        onSave: () =>
                                            _save(db, defaultMins),
                                      ),
                                      const SizedBox(height: 26),
                                      _Controls(
                                        navLabel: switch (_view) {
                                          _CalView.day =>
                                            formatNoteDate(_selected),
                                          _CalView.week =>
                                            _weekRangeLabel(
                                                _sundayOf(_anchor)),
                                          _CalView.month =>
                                            '${_monthNames[_anchor.month - 1]} ${_anchor.year}',
                                        },
                                        view: _view,
                                        showBillableTotals:
                                            _showBillableTotals,
                                        onShowBillableTotals: (v) =>
                                            setState(() =>
                                                _showBillableTotals = v),
                                        onPrev: () => _shift(-1),
                                        onNext: () => _shift(1),
                                        onView: (v) => setState(() {
                                          _view = v;
                                          if (v == _CalView.week) {
                                            _anchor = _sundayOf(_selected);
                                          } else if (v == _CalView.month) {
                                            _anchor = DateTime(
                                              _selected.year,
                                              _selected.month,
                                            );
                                          }
                                        }),
                                        filter: _PractitionerFilter(
                                          members: _bookableMembers,
                                          selfUid: _selfUid,
                                          selfName: practitioner.isEmpty
                                              ? 'Practitioner'
                                              : practitioner,
                                          memberNames: _memberNames,
                                          selectedUids: _filterUids,
                                          rosterUids: _rosterUids,
                                          onToggle: _toggleFilterUid,
                                          onOnlyMe: _filterOnlyMe,
                                        ),
                                      ),
                                      if (_showBillableTotals) ...[
                                        const SizedBox(height: 26),
                                        _BillingSummary(
                                          month: _billingMonth,
                                          currency: catalog.currency,
                                          billed: billing.billed,
                                          projected: billing.projected,
                                        ),
                                      ],
                                      const SizedBox(height: 26),
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: _StableGrid(
                                              version: (
                                                _view,
                                                _anchor,
                                                _selected,
                                                startHour,
                                                endHour,
                                                defaultMins,
                                                _selfUid,
                                                draft,
                                                _filterUids,
                                                _rosterUids,
                                                _memberNames,
                                                rows,
                                                _showBillableTotals,
                                                catalog.currency,
                                                billing.billed,
                                                billing.projected,
                                                dailyBilled,
                                              ),
                                              builder: (context) => _view ==
                                                      _CalView.month
                                                  ? _MonthPanel(
                                                      month: _anchor,
                                                      selected: _selected,
                                                      rows: rows,
                                                      onSelect: (day) {
                                                        setState(() {
                                                          _selected = day;
                                                          _view = _CalView.day;
                                                          _anchor =
                                                              _sundayOf(day);
                                                        });
                                                        _openPanel(day: day);
                                                      },
                                                    )
                                                  : _WeekSchedule(
                                                      days: _visibleDays,
                                                      selected: _selected,
                                                      rows: rows,
                                                      startHour: startHour,
                                                      endHour: endHour,
                                                      defaultMins: defaultMins,
                                                      selfUid: _selfUid,
                                                      rosterUids: _rosterUids,
                                                      filterUids: _filterUids,
                                                      nameForUid: _nameForUid,
                                                      gridKey:
                                                          _scheduleGridKey,
                                                      onGridLayout:
                                                          (days, colW) {
                                                        _gridDays = days;
                                                        _gridColW = colW;
                                                      },
                                                      draft: draft,
                                                      showBillableTotals:
                                                          _showBillableTotals,
                                                      currency:
                                                          catalog.currency,
                                                      dailyBilled: dailyBilled,
                                                      onTapAppointment: (row) =>
                                                          _openReassign(
                                                        row,
                                                        defaultMins:
                                                            defaultMins,
                                                      ),
                                                      onDragEnd:
                                                          (row, details) =>
                                                              _onAppointmentDragEnd(
                                                        db,
                                                        row,
                                                        details,
                                                        defaultMins,
                                                      ),
                                                      onSelectDay: (day) =>
                                                          setState(() =>
                                                              _selected = day),
                                                      onTapSlot: (day, time) =>
                                                          _openPanel(
                                                        day: day,
                                                        starts: time,
                                                      ),
                                                    ),
                                            ),
                                          ),
                                          if (_panelOpen) ...[
                                            const SizedBox(width: 20),
                                            SizedBox(
                                              width: 330,
                                              child: _reassign == null
                                                  ? _NewAppointmentPanel(
                                                      selected: _selected,
                                                      starts: _starts,
                                                      ends: _ends,
                                                      clientId: _clientId,
                                                      notesCtrl: _notesCtrl,
                                                      visitReasonCtrl:
                                                          _visitReasonCtrl,
                                                      members: _members,
                                                      practitionerUid:
                                                          _createPractitionerUid
                                                                  .isEmpty
                                                              ? _selfUid
                                                              : _createPractitionerUid,
                                                      practitionerLabel:
                                                          _createPractitionerUid
                                                                  .isEmpty
                                                              ? (practitioner
                                                                      .isEmpty
                                                                  ? '—'
                                                                  : practitioner)
                                                              : _nameForUid(
                                                                  _createPractitionerUid),
                                                      canReassign:
                                                          _canReassign,
                                                      durationMins:
                                                          _durationMins,
                                                      timezone: tz,
                                                      saving: _saving,
                                                      onClose: _closePanel,
                                                      onCancel: _closePanel,
                                                      onPickClient: (id) =>
                                                          setState(() =>
                                                              _clientId = id),
                                                      onPickPractitioner:
                                                          (uid) => setState(
                                                              () =>
                                                                  _createPractitionerUid =
                                                                      uid),
                                                      onPickDate: () async {
                                                        final picked =
                                                            await showDatePicker(
                                                          context: context,
                                                          initialDate:
                                                              _selected,
                                                          firstDate:
                                                              DateTime(2000),
                                                          lastDate:
                                                              DateTime(2100),
                                                        );
                                                        if (picked != null) {
                                                          setState(() {
                                                            _selected =
                                                                _dateOnly(
                                                                    picked);
                                                            if (_view ==
                                                                _CalView
                                                                    .week) {
                                                              _anchor =
                                                                  _sundayOf(
                                                                      picked);
                                                            }
                                                          });
                                                        }
                                                      },
                                                      onPickStarts: () async {
                                                        final picked =
                                                            await showTimePicker(
                                                          context: context,
                                                          initialTime: _starts,
                                                        );
                                                        if (picked != null) {
                                                          setState(() {
                                                            _starts = picked;
                                                            _ends =
                                                                addMinutesToTimeOfDay(
                                                              picked,
                                                              _durationMins,
                                                            );
                                                          });
                                                        }
                                                      },
                                                      onPickEnds: () async {
                                                        final picked =
                                                            await showTimePicker(
                                                          context: context,
                                                          initialTime: _ends,
                                                        );
                                                        if (picked != null) {
                                                          setState(() =>
                                                              _ends = picked);
                                                        }
                                                      },
                                                      onPickDuration:
                                                          _pickDuration,
                                                      onSave: () => _save(
                                                        db,
                                                        defaultMins,
                                                      ),
                                                    )
                                                  : _ReassignPanel(
                                                      row: _reassign!,
                                                      members: _members,
                                                      practitionerUid:
                                                          _reassignUid ??
                                                              _reassign!
                                                                  .appointment
                                                                  .practitionerUid,
                                                      day: _selected,
                                                      starts: _starts,
                                                      ends: _ends,
                                                      notesCtrl: _notesCtrl,
                                                      visitReasonCtrl:
                                                          _visitReasonCtrl,
                                                      hasNote: _hasNote,
                                                      durationMins:
                                                          _durationMins,
                                                      defaultMins: defaultMins,
                                                      canMutate: _canMutateAppt(
                                                        _reassign!.appointment,
                                                      ),
                                                      canReassign:
                                                          _canReassign,
                                                      saving: _saving,
                                                      onClose: _closePanel,
                                                      onPick: (uid) =>
                                                          setState(() =>
                                                              _reassignUid =
                                                                  uid),
                                                      onPickDate: () async {
                                                        final picked =
                                                            await showDatePicker(
                                                          context: context,
                                                          initialDate:
                                                              _selected,
                                                          firstDate:
                                                              DateTime(2000),
                                                          lastDate:
                                                              DateTime(2100),
                                                        );
                                                        if (picked != null) {
                                                          setState(() {
                                                            _selected =
                                                                _dateOnly(
                                                                    picked);
                                                            if (_view ==
                                                                _CalView
                                                                    .week) {
                                                              _anchor =
                                                                  _sundayOf(
                                                                      picked);
                                                            }
                                                          });
                                                        }
                                                      },
                                                      onPickStarts: () async {
                                                        final picked =
                                                            await showTimePicker(
                                                          context: context,
                                                          initialTime: _starts,
                                                        );
                                                        if (picked != null) {
                                                          setState(() {
                                                            _starts = picked;
                                                            _ends =
                                                                addMinutesToTimeOfDay(
                                                              picked,
                                                              _durationMins,
                                                            );
                                                          });
                                                        }
                                                      },
                                                      onPickEnds: () async {
                                                        final picked =
                                                            await showTimePicker(
                                                          context: context,
                                                          initialTime: _ends,
                                                        );
                                                        if (picked != null) {
                                                          setState(() =>
                                                              _ends = picked);
                                                        }
                                                      },
                                                      onPickDuration:
                                                          _pickDuration,
                                                      onSoap:
                                                          _openSoapForReassign,
                                                      onBookAgain: () =>
                                                          _bookAgainFromReassign(
                                                              defaultMins),
                                                      onSave: () => _saveEdit(
                                                        db,
                                                        defaultMins,
                                                      ),
                                                      onDelete: () =>
                                                          _deleteAppointment(
                                                              db),
                                                    ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          );
                            },
                          );
                            },
                          );
                        },
                      );
                    },
                  );
                },
              );
            },
          );
        },
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.subtitleMonth,
    required this.onToday,
    required this.onAdd,
    required this.showSave,
    required this.canSave,
    required this.saving,
    required this.onSave,
  });

  final DateTime subtitleMonth;
  final VoidCallback onToday;
  final VoidCallback onAdd;
  final bool showSave;
  final bool canSave;
  final bool saving;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    return DesktopPageHeader(
      title: 'Calendar',
      subtitle:
          '${_monthNames[subtitleMonth.month - 1]} ${subtitleMonth.year}',
      actions: [
        DesktopOutlineAction(
          label: 'Today',
          onPressed: onToday,
        ),
        DesktopFilledAction(
          icon: showSave ? Icons.save_outlined : Icons.add,
          label: showSave
              ? (saving ? 'Saving…' : 'Save appointment')
              : 'Add appointment',
          onPressed: showSave ? (canSave ? onSave : null) : onAdd,
        ),
      ],
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.navLabel,
    required this.view,
    required this.showBillableTotals,
    required this.onShowBillableTotals,
    required this.onPrev,
    required this.onNext,
    required this.onView,
    required this.filter,
  });

  final String navLabel;
  final _CalView view;
  final bool showBillableTotals;
  final ValueChanged<bool> onShowBillableTotals;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final ValueChanged<_CalView> onView;
  final Widget filter;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Row(
      children: [
        IconButton(
          onPressed: onPrev,
          icon: Icon(Icons.chevron_left, size: 18, color: c.ink),
          visualDensity: VisualDensity.compact,
          tooltip: 'Previous',
        ),
        Text(
          navLabel,
          style: TextStyle(
            fontSize: 18,
            height: 1.5,
            fontWeight: FontWeight.w600,
            color: c.ink,
          ),
        ),
        IconButton(
          onPressed: onNext,
          icon: Icon(Icons.chevron_right, size: 18, color: c.ink),
          visualDensity: VisualDensity.compact,
          tooltip: 'Next',
        ),
        const Spacer(),
        _ShowBillableToggle(
          value: showBillableTotals,
          onChanged: onShowBillableTotals,
        ),
        const SizedBox(width: 10),
        filter,
        const SizedBox(width: 10),
        _PillButton(
          label: 'Day',
          selected: view == _CalView.day,
          onTap: () => onView(_CalView.day),
        ),
        const SizedBox(width: 10),
        _PillButton(
          label: 'Week',
          selected: view == _CalView.week,
          onTap: () => onView(_CalView.week),
        ),
        const SizedBox(width: 10),
        _PillButton(
          label: 'Month',
          selected: view == _CalView.month,
          onTap: () => onView(_CalView.month),
        ),
      ],
    );
  }
}

class _ShowBillableToggle extends StatelessWidget {
  const _ShowBillableToggle({
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.border),
      ),
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Show billable totals',
                style: TextStyle(
                  fontSize: 13,
                  height: 20 / 13,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(width: 9),
              SizedBox(
                height: 18,
                width: 30,
                child: FittedBox(
                  fit: BoxFit.contain,
                  child: Switch(
                    value: value,
                    onChanged: onChanged,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BillingSummary extends StatelessWidget {
  const _BillingSummary({
    required this.month,
    required this.currency,
    required this.billed,
    required this.projected,
  });

  final DateTime month;
  final String currency;
  final int billed;
  final int projected;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final title =
        '${_monthNames[month.month - 1]} ${month.year} practitioner payout';
    return Container(
      height: 96,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 235,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    height: 24 / 16,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ],
            ),
          ),
          Container(width: 1, height: 58, color: c.border),
          const SizedBox(width: 20),
          Expanded(
            child: _BillingMetric(
              label: 'Practitioner billed',
              amount: formatBillableMoney(currency, billed),
              caption: 'Payout share of appointments already billed',
              accent: c.ink,
            ),
          ),
          Container(width: 1, height: 58, color: c.border),
          const SizedBox(width: 20),
          Expanded(
            child: _BillingMetric(
              label: 'Practitioner projected',
              amount: formatBillableMoney(currency, projected),
              // Formula also adds revenue run-rate × remaining days (see calendar_billing.dart).
              caption: 'Payout share of projected month total',
              accent: c.pink950,
            ),
          ),
        ],
      ),
    );
  }
}

class _BillingMetric extends StatelessWidget {
  const _BillingMetric({
    required this.label,
    required this.amount,
    required this.caption,
    required this.accent,
  });

  final String label;
  final String amount;
  final String caption;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            height: 18 / 12,
            fontWeight: FontWeight.w600,
            color: accent,
          ),
        ),
        Text(
          amount,
          style: TextStyle(
            fontSize: 25,
            height: 30 / 25,
            fontWeight: FontWeight.w600,
            color: accent,
          ),
        ),
        Text(
          caption,
          style: TextStyle(
            fontSize: 11,
            height: 16 / 11,
            color: c.inkMuted,
          ),
        ),
      ],
    );
  }
}

class _PractitionerFilter extends StatefulWidget {
  const _PractitionerFilter({
    required this.members,
    required this.selfUid,
    required this.selfName,
    required this.memberNames,
    required this.selectedUids,
    required this.rosterUids,
    required this.onToggle,
    required this.onOnlyMe,
  });

  final List<OrgMember> members;
  final String selfUid;
  final String selfName;
  final Map<String, String> memberNames;
  final Set<String> selectedUids;
  final List<String> rosterUids;
  final ValueChanged<String> onToggle;
  final VoidCallback onOnlyMe;

  @override
  State<_PractitionerFilter> createState() => _PractitionerFilterState();
}

class _PractitionerFilterState extends State<_PractitionerFilter> {
  final _portal = OverlayPortalController();
  final _link = LayerLink();

  String _labelFor(String uid) {
    if (uid == widget.selfUid) return widget.selfName;
    final named = widget.memberNames[uid];
    if (named != null && named.isNotEmpty) return named;
    for (final m in widget.members) {
      if (m.uid == uid) return memberLabel(m);
    }
    return uid;
  }

  List<({String uid, String label, bool isSelf})> get _options {
    final seen = <String>{};
    final out = <({String uid, String label, bool isSelf})>[];
    if (widget.selfUid.isNotEmpty) {
      seen.add(widget.selfUid);
      out.add((
        uid: widget.selfUid,
        label: widget.selfName,
        isSelf: true,
      ));
    }
    for (final m in widget.members) {
      if (!seen.add(m.uid)) continue;
      out.add((
        uid: m.uid,
        label: widget.memberNames[m.uid] ?? memberLabel(m),
        isSelf: false,
      ));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final selected = [
      for (final o in _options)
        if (widget.selectedUids.contains(o.uid)) o,
    ];
    final atMax = widget.selectedUids.length >= maxCalendarPractitioners;

    return CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _portal,
        overlayChildBuilder: (context) {
          return Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _portal.hide,
                  child: const ColoredBox(color: Colors.transparent),
                ),
              ),
              CompositedTransformFollower(
                link: _link,
                showWhenUnlinked: false,
                targetAnchor: Alignment.bottomRight,
                followerAnchor: Alignment.topRight,
                offset: const Offset(0, 6),
                child: Material(
                  elevation: 8,
                  color: c.surface,
                  shadowColor: c.ink.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(12),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 280,
                      maxWidth: 320,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'PRACTITIONERS · MAX $maxCalendarPractitioners',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.6,
                              color: c.inkMuted,
                            ),
                          ),
                          const SizedBox(height: 8),
                          for (final o in _options)
                            _PractitionerOptionRow(
                              label: o.isSelf
                                  ? 'My calendar'
                                  : o.label,
                              subtitle: o.isSelf ? o.label : null,
                              selected:
                                  widget.selectedUids.contains(o.uid),
                              disabled: atMax &&
                                  !widget.selectedUids.contains(o.uid),
                              colors: practitionerColors(
                                c: c,
                                uid: o.uid,
                                selfUid: widget.selfUid,
                                rosterUids: widget.rosterUids,
                              ),
                              onTap: () {
                                if (atMax &&
                                    !widget.selectedUids
                                        .contains(o.uid)) {
                                  return;
                                }
                                widget.onToggle(o.uid);
                              },
                            ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              TextButton(
                                onPressed: () {
                                  widget.onOnlyMe();
                                },
                                style: TextButton.styleFrom(
                                  foregroundColor: c.pink700,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                child: const Text(
                                  'Only me',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Spacer(),
                            ],
                          ),
                          if (atMax) ...[
                            const SizedBox(height: 4),
                            Text(
                              'Week view shows up to $maxCalendarPractitioners practitioners',
                              style: TextStyle(
                                fontSize: 11,
                                color: c.inkMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        child: Material(
          color: c.surface,
          borderRadius: BorderRadius.circular(PelviRadius.sm),
          child: InkWell(
            onTap: () {
              if (_portal.isShowing) {
                _portal.hide();
              } else {
                _portal.show();
              }
            },
            borderRadius: BorderRadius.circular(PelviRadius.sm),
            child: Container(
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(PelviRadius.sm),
                border: Border.all(color: c.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (selected.isEmpty)
                    Text(
                      'Select practitioners',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: c.inkMuted,
                      ),
                    )
                  else if (selected.length == 1 &&
                      selected.first.uid == widget.selfUid)
                    _FilterChipLabel(
                      colors: practitionerColors(
                        c: c,
                        uid: widget.selfUid,
                        selfUid: widget.selfUid,
                        rosterUids: widget.rosterUids,
                      ),
                      label: 'My calendar',
                    )
                  else
                    for (final o in selected) ...[
                      if (o != selected.first) const SizedBox(width: 6),
                      _FilterChipLabel(
                        colors: practitionerColors(
                          c: c,
                          uid: o.uid,
                          selfUid: widget.selfUid,
                          rosterUids: widget.rosterUids,
                        ),
                        label: o.isSelf
                            ? 'My calendar'
                            : _shortPersonName(_labelFor(o.uid)),
                      ),
                    ],
                  const SizedBox(width: 6),
                  Icon(
                    Icons.keyboard_arrow_down,
                    size: 16,
                    color: c.ink,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FilterChipLabel extends StatelessWidget {
  const _FilterChipLabel({required this.colors, required this.label});

  final PracColors colors;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: colors.accent,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: PelviColors.of(context).ink,
          ),
        ),
      ],
    );
  }
}

class _PractitionerOptionRow extends StatelessWidget {
  const _PractitionerOptionRow({
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.disabled,
    required this.colors,
    required this.onTap,
  });

  final String label;
  final String? subtitle;
  final bool selected;
  final bool disabled;
  final PracColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final ink = disabled ? c.inkMuted : c.ink;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected ? colors.fill : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: disabled && !selected ? null : onTap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Checkbox(
                    value: selected,
                    onChanged: disabled && !selected
                        ? null
                        : (_) => onTap(),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    activeColor: c.pink700,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: colors.accent,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
                      ),
                      if (subtitle != null)
                        Text(
                          subtitle!,
                          style: TextStyle(
                            fontSize: 11,
                            color: c.inkMuted,
                          ),
                        ),
                      if (disabled && !selected)
                        Text(
                          'Limit reached',
                          style: TextStyle(
                            fontSize: 11,
                            color: c.inkMuted,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PillButton extends StatelessWidget {
  const _PillButton({
    required this.label,
    this.selected = false,
    this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final child = Text(
      label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: selected ? c.pink700 : c.ink,
      ),
    );
    return Material(
      color: selected ? c.pink50 : c.surface,
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(PelviRadius.sm),
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PelviRadius.sm),
            border: selected
                ? null
                : Border.all(color: c.border),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Panel setState (client, saving) must not rebuild the hour grid.
class _StableGrid extends StatefulWidget {
  const _StableGrid({required this.version, required this.builder});

  final Object version;
  final WidgetBuilder builder;

  @override
  State<_StableGrid> createState() => _StableGridState();
}

class _StableGridState extends State<_StableGrid> {
  Object? _version;
  PelviPalette? _colors;
  Widget? _child;

  @override
  Widget build(BuildContext context) {
    final colors = PelviColors.of(context);
    if (_child == null ||
        widget.version != _version ||
        !identical(colors, _colors)) {
      _version = widget.version;
      _colors = colors;
      _child = widget.builder(context);
    }
    return _child!;
  }
}

class _WeekSchedule extends StatefulWidget {
  const _WeekSchedule({
    required this.days,
    required this.selected,
    required this.rows,
    required this.startHour,
    required this.endHour,
    required this.defaultMins,
    required this.selfUid,
    required this.rosterUids,
    required this.filterUids,
    required this.nameForUid,
    required this.gridKey,
    required this.onGridLayout,
    required this.draft,
    required this.showBillableTotals,
    required this.currency,
    required this.dailyBilled,
    required this.onSelectDay,
    required this.onTapSlot,
    required this.onTapAppointment,
    required this.onDragEnd,
  });

  final List<DateTime> days;
  final DateTime selected;
  final List<({Appointment appointment, Client client})> rows;
  final int startHour;
  final int endHour;
  final int defaultMins;
  final String selfUid;
  final List<String> rosterUids;
  final Set<String> filterUids;
  final String Function(String uid) nameForUid;
  final GlobalKey gridKey;
  final void Function(List<DateTime> days, double colW) onGridLayout;
  final ({DateTime day, TimeOfDay starts, int durationMins})? draft;
  final bool showBillableTotals;
  final String currency;
  final Map<DateTime, int> dailyBilled;
  final ValueChanged<DateTime> onSelectDay;
  final void Function(DateTime day, TimeOfDay time) onTapSlot;
  final void Function(({Appointment appointment, Client client}) row)
      onTapAppointment;
  final void Function(
    ({Appointment appointment, Client client}) row,
    DraggableDetails details,
  ) onDragEnd;

  static const _hourH = 66.0;
  static const _gutter = 52.0;
  static const _dayStart = 0;
  static const _dayEnd = 24;

  @override
  State<_WeekSchedule> createState() => _WeekScheduleState();

  static bool _inDayHours(DateTime starts) {
    final mins = starts.hour * 60 + starts.minute;
    return mins >= _dayStart * 60 && mins < _dayEnd * 60;
  }

  static List<({int lane, int laneCount})> _lanesForDay(
    List<({Appointment appointment, Client client})> dayRows,
    int defaultMins, {
    ({DateTime start, DateTime end})? draftInterval,
  }) {
    return calendarOverlapLanes([
      for (final row in dayRows)
        (
          start: row.appointment.startsAt,
          end: appointmentEffectiveEnd(
            row.appointment.startsAt,
            row.appointment.endsAt,
            defaultMins,
          ),
        ),
      // Pink "New booking" draft packs in the same lanes as real events.
      if (draftInterval != null) draftInterval,
    ]);
  }

  static Widget _eventCard({
    required BuildContext context,
    required List<DateTime> days,
    required double gutter,
    required double colW,
    required int startHour,
    required double hourH,
    required int defaultMins,
    required ({Appointment appointment, Client client}) row,
    required PracColors colors,
    required int lane,
    required int laneCount,
    required VoidCallback onTap,
    required void Function(DraggableDetails details) onDragEnd,
  }) {
    final dayIndex = days.indexWhere(
      (d) => _sameDay(d, row.appointment.startsAt),
    );
    if (dayIndex < 0) return const SizedBox.shrink();
    final start = row.appointment.startsAt;
    final end = appointmentEffectiveEnd(
      start,
      row.appointment.endsAt,
      defaultMins,
    );
    final top =
        ((start.hour - startHour) * 60 + start.minute) / 60.0 * hourH;
    // True duration height (no 44px floor — that overlapped the next 30-min slot).
    final height =
        (end.difference(start).inMinutes / 60.0 * hourH).clamp(2.0, 400.0);
    final compact = height < hourH * 0.75; // ~45m and shorter
    final lanes = laneCount < 1 ? 1 : laneCount;
    final slotW = (colW - 8) / lanes;
    final width = slotW - (lanes > 1 ? 2 : 0);
    final clientName = clientDisplayName(row.client);
    Widget card({required bool dragging}) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Opacity(
          opacity: dragging ? 0.45 : 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.fill,
              border: Border.all(
                color: colors.accent.withValues(alpha: 0.45),
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(width: 3, color: colors.accent),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      6,
                      compact ? 2 : 8,
                      6,
                      compact ? 2 : 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          formatApptTime(start),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 9 : 10,
                            height: 1.15,
                            color: colors.text,
                          ),
                        ),
                        Text(
                          clientName,
                          maxLines: compact ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 10 : 11,
                            height: 1.15,
                            fontWeight: FontWeight.w600,
                            color: colors.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Draggable wins the arena over onTap; same-slot drop opens the panel.
    return Positioned(
      key: ValueKey(row.appointment.id),
      left: gutter + dayIndex * colW + 4 + lane * slotW,
      top: top,
      width: width,
      height: height,
      child: Draggable<int>(
        data: row.appointment.id,
        feedback: Material(
          color: Colors.transparent,
          child: SizedBox(
            width: width,
            height: height,
            child: card(dragging: false),
          ),
        ),
        childWhenDragging: SizedBox(
          width: width,
          height: height,
          child: card(dragging: true),
        ),
        onDragEnd: onDragEnd,
        child: SizedBox(
          width: width,
          height: height,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: card(dragging: false),
          ),
        ),
      ),
    );
  }

  static Widget _draftCard({
    required BuildContext context,
    required List<DateTime> days,
    required double gutter,
    required double colW,
    required int startHour,
    required int endHour,
    required double hourH,
    required ({DateTime day, TimeOfDay starts, int durationMins}) draft,
    required int lane,
    required int laneCount,
  }) {
    final c = PelviColors.of(context);
    final dayIndex = days.indexWhere((d) => _sameDay(d, draft.day));
    if (dayIndex < 0) return const SizedBox.shrink();
    final mins = draft.starts.hour * 60 + draft.starts.minute;
    if (mins < startHour * 60 || mins >= endHour * 60) {
      return const SizedBox.shrink();
    }
    final top =
        ((draft.starts.hour - startHour) * 60 + draft.starts.minute) /
            60.0 *
            hourH;
    final span = draft.durationMins > 0 ? draft.durationMins : 60;
    final height = (span / 60.0 * hourH).clamp(2.0, 400.0);
    final compact = height < hourH * 0.75;
    final lanes = laneCount < 1 ? 1 : laneCount;
    final slotW = (colW - 8) / lanes;
    final width = slotW - (lanes > 1 ? 2 : 0);
    // shortcut: solid border stands in for Figma dashed slot, upgrade if design QA cares
    return Positioned(
      key: const ValueKey<String>('draft'),
      left: gutter + dayIndex * colW + 4 + lane * slotW,
      top: top,
      width: width,
      height: height,
      child: Container(
        padding: EdgeInsets.fromLTRB(6, compact ? 2 : 8, 6, compact ? 2 : 8),
        decoration: BoxDecoration(
          color: c.pink50,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.pink400),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _hhmm(draft.starts),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 10 : 11,
                height: 1.15,
                fontWeight: FontWeight.w600,
                color: c.pink700,
              ),
            ),
            Text(
              'New booking',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 9 : 10,
                height: 1.15,
                color: c.pink700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WeekScheduleState extends State<_WeekSchedule> {
  late final ScrollController _timeScroll;
  List<Widget>? _hourLines;
  int? _hourLinesKey;

  // Same instances while clinic hours and palette are unchanged.
  List<Widget> _cachedHourLines({
    required PelviPalette c,
    required int clinicStart,
    required int clinicEnd,
    required int hours,
  }) {
    final key = Object.hash(clinicStart, clinicEnd, hours, identityHashCode(c));
    final cached = _hourLines;
    if (cached != null && _hourLinesKey == key) return cached;
    _hourLinesKey = key;
    final lines = <Widget>[
      Positioned(
        left: _WeekSchedule._gutter,
        right: 0,
        top: 0,
        bottom: 0,
        child: IgnorePointer(
          child: CustomPaint(
            painter: _HourGridPainter(
              clinicStart: clinicStart,
              clinicEnd: clinicEnd,
              hours: hours,
              hourH: _WeekSchedule._hourH,
              shade: c.surfaceMuted.withValues(alpha: 0.55),
              hourLine: c.border,
              halfHourLine: c.surfaceMuted,
            ),
          ),
        ),
      ),
      for (var h = 0; h <= hours; h++)
        Positioned(
          left: 8,
          top: h * _WeekSchedule._hourH + 4,
          child: Text(
            '${_WeekSchedule._dayStart + h}:00',
            style: TextStyle(fontSize: 10, color: c.inkMuted),
          ),
        ),
    ];
    _hourLines = lines;
    return lines;
  }

  @override
  void initState() {
    super.initState();
    // Land on clinic hours; full 0–24 grid stays reachable by scroll.
    _timeScroll = ScrollController(
      initialScrollOffset: widget.startHour.clamp(0, 23) * _WeekSchedule._hourH,
    );
  }

  @override
  void dispose() {
    _timeScroll.dispose();
    super.dispose();
  }

  List<Widget> _eventCardsForDay({
    required BuildContext context,
    required PelviPalette c,
    required DateTime day,
    required List<DateTime> days,
    required List<({Appointment appointment, Client client})> rows,
    required double colW,
    ({DateTime day, TimeOfDay starts, int durationMins})? draft,
  }) {
    final dayRows = [
      for (final row in rows)
        if (_sameDay(row.appointment.startsAt, day) &&
            _WeekSchedule._inDayHours(row.appointment.startsAt))
          row,
    ];
    ({DateTime start, DateTime end})? draftInterval;
    if (draft != null && _sameDay(draft.day, day)) {
      final startMins = draft.starts.hour * 60 + draft.starts.minute;
      if (startMins >= _WeekSchedule._dayStart * 60 &&
          startMins < _WeekSchedule._dayEnd * 60) {
        final start = DateTime(
          day.year,
          day.month,
          day.day,
          draft.starts.hour,
          draft.starts.minute,
        );
        final span = draft.durationMins > 0 ? draft.durationMins : 60;
        draftInterval = (start: start, end: start.add(Duration(minutes: span)));
      }
    }
    final lanes = _WeekSchedule._lanesForDay(
      dayRows,
      widget.defaultMins,
      draftInterval: draftInterval,
    );
    return [
      for (var i = 0; i < dayRows.length; i++)
        _WeekSchedule._eventCard(
          context: context,
          days: days,
          gutter: _WeekSchedule._gutter,
          colW: colW,
          startHour: _WeekSchedule._dayStart,
          hourH: _WeekSchedule._hourH,
          defaultMins: widget.defaultMins,
          row: dayRows[i],
          colors: practitionerColors(
            c: c,
            uid: dayRows[i].appointment.practitionerUid,
            selfUid: widget.selfUid,
            rosterUids: widget.rosterUids,
          ),
          lane: lanes[i].lane,
          laneCount: lanes[i].laneCount,
          onTap: () => widget.onTapAppointment(dayRows[i]),
          onDragEnd: (details) =>
              widget.onDragEnd(dayRows[i], details),
        ),
      if (draft != null && draftInterval != null)
        _WeekSchedule._draftCard(
          context: context,
          days: days,
          gutter: _WeekSchedule._gutter,
          colW: colW,
          startHour: _WeekSchedule._dayStart,
          endHour: _WeekSchedule._dayEnd,
          hourH: _WeekSchedule._hourH,
          draft: draft,
          lane: lanes[dayRows.length].lane,
          laneCount: lanes[dayRows.length].laneCount,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final days = widget.days;
    final selected = widget.selected;
    final rows = widget.rows;
    final clinicStart = widget.startHour.clamp(0, 24);
    final clinicEnd = widget.endHour.clamp(clinicStart + 1, 24);
    final hours = _WeekSchedule._dayEnd - _WeekSchedule._dayStart;
    final gridH = hours * _WeekSchedule._hourH;
    final viewportH =
        (clinicEnd - clinicStart).clamp(1, hours) * _WeekSchedule._hourH;
    final today = _dateOnly(DateTime.now());

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          SizedBox(
            height: 72,
            child: Row(
              children: [
                SizedBox(
                  width: _WeekSchedule._gutter,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        'Device',
                        style: TextStyle(fontSize: 9, color: c.inkMuted),
                      ),
                      Text(
                        'clock',
                        style: TextStyle(fontSize: 9, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                for (final day in days)
                  Expanded(
                    child: _DayHeading(
                      day: day,
                      selected: _sameDay(day, selected),
                      today: _sameDay(day, today),
                      bookingCount: rows
                          .where((r) =>
                              _sameDay(r.appointment.startsAt, day))
                          .length,
                      onTap: () => widget.onSelectDay(day),
                    ),
                  ),
              ],
            ),
          ),
          if (widget.showBillableTotals)
            _DailyBilledRow(
              days: days,
              currency: widget.currency,
              dailyBilled: widget.dailyBilled,
            ),
          SizedBox(
            height: viewportH,
            child: SingleChildScrollView(
              controller: _timeScroll,
              child: SizedBox(
                height: gridH,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final colW = (constraints.maxWidth -
                            _WeekSchedule._gutter) /
                        days.length;
                    widget.onGridLayout(days, colW);
                    return Stack(
                      key: widget.gridKey,
                      children: [
                        ..._cachedHourLines(
                          c: c,
                          clinicStart: clinicStart,
                          clinicEnd: clinicEnd,
                          hours: hours,
                        ),
                        for (var i = 0; i < days.length; i++)
                          Positioned(
                            left: _WeekSchedule._gutter + i * colW,
                            top: 0,
                            width: colW,
                            height: gridH,
                            child: _DayColumn(
                              day: days[i],
                              startHour: _WeekSchedule._dayStart,
                              hourH: _WeekSchedule._hourH,
                              weekendTint:
                                  days[i].weekday == DateTime.saturday
                                      ? c.pink50.withValues(alpha: 0.35)
                                      : days[i].weekday == DateTime.sunday
                                          ? c.purple50
                                              .withValues(alpha: 0.55)
                                          : null,
                              onTapSlot: (time) =>
                                  widget.onTapSlot(days[i], time),
                            ),
                          ),
                        for (final day in days)
                          ..._eventCardsForDay(
                            context: context,
                            c: c,
                            day: day,
                            days: days,
                            rows: rows,
                            colW: colW,
                            draft: widget.draft,
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
          SizedBox(
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: [
                  if (widget.filterUids.length <= 1)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: c.pink50,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        'Scheduled',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: c.pink700,
                        ),
                      ),
                    )
                  else ...[
                    for (final uid in widget.rosterUids)
                      if (widget.filterUids.contains(uid)) ...[
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: practitionerColors(
                              c: c,
                              uid: uid,
                              selfUid: widget.selfUid,
                              rosterUids: widget.rosterUids,
                            ).accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          uid == widget.selfUid
                              ? '${_shortPersonName(widget.nameForUid(uid))} (me)'
                              : _shortPersonName(widget.nameForUid(uid)),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: c.ink,
                          ),
                        ),
                        const SizedBox(width: 14),
                      ],
                  ],
                  Text(
                    rows.isEmpty
                        ? 'No appointments in this view.'
                        : '${rows.length} appointment${rows.length == 1 ? '' : 's'} shown',
                    style: TextStyle(fontSize: 10, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DailyBilledRow extends StatelessWidget {
  const _DailyBilledRow({
    required this.days,
    required this.currency,
    required this.dailyBilled,
  });

  final List<DateTime> days;
  final String currency;
  final Map<DateTime, int> dailyBilled;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final code = currency.trim().isEmpty ? 'HKD' : currency.trim().toUpperCase();
    return Container(
      height: 36,
      decoration: BoxDecoration(
        color: c.pink50.withValues(alpha: 0.55),
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _WeekSchedule._gutter,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'Payout',
                  style: TextStyle(
                    fontSize: 10,
                    height: 13 / 10,
                    fontWeight: FontWeight.w600,
                    color: c.pink950,
                  ),
                ),
                Text(
                  code,
                  style: TextStyle(
                    fontSize: 9,
                    height: 11 / 9,
                    fontWeight: FontWeight.w500,
                    color: c.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          for (final day in days)
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: c.border)),
                ),
                child: Center(
                  child: _DailyBilledCell(
                    amount: dailyBilled[_dateOnly(day)] ?? 0,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DailyBilledCell extends StatelessWidget {
  const _DailyBilledCell({required this.amount});

  final int amount;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final hot = amount > 0;
    return Text(
      formatDailyBilledCell(amount),
      style: TextStyle(
        fontSize: 12,
        height: 18 / 12,
        fontWeight: hot ? FontWeight.w600 : FontWeight.w500,
        color: hot ? c.pink950 : c.inkMuted,
      ),
    );
  }
}

class _DayHeading extends StatelessWidget {
  const _DayHeading({
    required this.day,
    required this.selected,
    required this.today,
    required this.bookingCount,
    required this.onTap,
  });

  final DateTime day;
  final bool selected;
  final bool today;
  final int bookingCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final weekend = day.weekday == DateTime.saturday;
    final sunday = day.weekday == DateTime.sunday;
    Color? bg;
    if (selected) {
      bg = c.pink50;
    } else if (weekend) {
      bg = c.pink50.withValues(alpha: 0.55);
    } else if (sunday) {
      bg = c.purple50;
    }
    final accent = selected ? c.pink700 : c.ink;
    return Material(
      color: bg ?? c.surface,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              _weekdayShort[day.weekday % 7],
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: selected ? c.pink700 : c.inkMuted,
              ),
            ),
            Text(
              '${day.day}',
              style: TextStyle(
                fontSize: 18,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: accent,
                decoration: today && !selected
                    ? TextDecoration.underline
                    : TextDecoration.none,
                decorationColor: c.inkMuted,
              ),
            ),
            if (bookingCount > 0)
              Text(
                '$bookingCount booking${bookingCount == 1 ? '' : 's'}',
                style: TextStyle(fontSize: 9, color: c.purple700),
              ),
          ],
        ),
      ),
    );
  }
}

class _DayColumn extends StatelessWidget {
  const _DayColumn({
    required this.day,
    required this.startHour,
    required this.hourH,
    required this.weekendTint,
    required this.onTapSlot,
  });

  final DateTime day;
  final int startHour;
  final double hourH;
  final Color? weekendTint;
  final ValueChanged<TimeOfDay> onTapSlot;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: weekendTint,
        border: Border(left: BorderSide(color: c.border)),
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (details) {
          final slot = (details.localPosition.dy / (hourH / 2)).floor();
          final totalMins = startHour * 60 + slot * 30;
          onTapSlot(TimeOfDay(hour: totalMins ~/ 60, minute: totalMins % 60));
        },
      ),
    );
  }
}

class _MonthPanel extends StatelessWidget {
  const _MonthPanel({
    required this.month,
    required this.selected,
    required this.rows,
    required this.onSelect,
  });

  final DateTime month;
  final DateTime selected;
  final List<({Appointment appointment, Client client})> rows;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final counts = <DateTime, int>{};
    for (final r in rows) {
      final d = _dateOnly(r.appointment.startsAt);
      counts[d] = (counts[d] ?? 0) + 1;
    }
    final first = DateTime(month.year, month.month);
    // Sunday-first: weekday % 7 → col (Sun=0 … Sat=6).
    final leading = first.weekday % 7;
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final cellCount = ((leading + daysInMonth + 6) ~/ 7) * 7;
    final today = _dateOnly(DateTime.now());

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        children: [
          Row(
            children: [
              for (final w in _weekdayShort)
                Expanded(
                  child: Center(
                    child: Text(
                      w,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: c.inkMuted,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          for (var row = 0; row < cellCount ~/ 7; row++)
            Row(
              children: [
                for (var col = 0; col < 7; col++)
                  Expanded(
                    child: Builder(
                      builder: (context) {
                        final index = row * 7 + col;
                        final dayNum = index - leading + 1;
                        if (dayNum < 1 || dayNum > daysInMonth) {
                          return const SizedBox(height: 56);
                        }
                        final day =
                            DateTime(month.year, month.month, dayNum);
                        final isSelected = _sameDay(day, selected);
                        final isToday = _sameDay(day, today);
                        final count = counts[day] ?? 0;
                        return Padding(
                          padding: const EdgeInsets.all(2),
                          child: Material(
                            color: isSelected ? c.pink50 : Colors.transparent,
                            borderRadius:
                                BorderRadius.circular(PelviRadius.sm),
                            child: InkWell(
                              onTap: () => onSelect(day),
                              borderRadius:
                                  BorderRadius.circular(PelviRadius.sm),
                              child: SizedBox(
                                height: 56,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      '$dayNum',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: isSelected
                                            ? c.pink700
                                            : c.ink,
                                        decoration: isToday && !isSelected
                                            ? TextDecoration.underline
                                            : null,
                                      ),
                                    ),
                                    Text(
                                      count > 0 ? '$count' : ' ',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: count > 0
                                            ? c.inkMuted
                                            : Colors.transparent,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _NewAppointmentPanel extends StatelessWidget {
  const _NewAppointmentPanel({
    required this.selected,
    required this.starts,
    required this.ends,
    required this.clientId,
    required this.notesCtrl,
    required this.visitReasonCtrl,
    required this.members,
    required this.practitionerUid,
    required this.practitionerLabel,
    required this.canReassign,
    required this.durationMins,
    required this.timezone,
    required this.saving,
    required this.onClose,
    required this.onCancel,
    required this.onPickClient,
    required this.onPickPractitioner,
    required this.onPickDate,
    required this.onPickStarts,
    required this.onPickEnds,
    required this.onPickDuration,
    required this.onSave,
  });

  final DateTime selected;
  final TimeOfDay starts;
  final TimeOfDay ends;
  final int? clientId;
  final TextEditingController notesCtrl;
  final TextEditingController visitReasonCtrl;
  final List<OrgMember> members;
  final String practitionerUid;
  final String practitionerLabel;
  final bool canReassign;
  final int durationMins;
  final String timezone;
  final bool saving;
  final VoidCallback onClose;
  final VoidCallback onCancel;
  final ValueChanged<int> onPickClient;
  final ValueChanged<String> onPickPractitioner;
  final VoidCallback onPickDate;
  final VoidCallback onPickStarts;
  final VoidCallback onPickEnds;
  final VoidCallback onPickDuration;
  final VoidCallback onSave;

  List<OrgMember> get _bookable => [
        for (final member in members)
          if (isBookablePractitioner(member)) member,
      ];

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final db = AppDatabaseProvider.of(context);
    final canSave = clientId != null && !saving;

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: StreamBuilder<List<Client>>(
        stream: db.watchClients().distinct(_samePickerClients),
        builder: (context, snap) {
          final clients = snap.data ?? const <Client>[];
          Client? selectedClient;
          for (final cl in clients) {
            if (cl.id == clientId) {
              selectedClient = cl;
              break;
            }
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'New appointment',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: onClose,
                    icon: Icon(Icons.close, size: 18, color: c.inkMuted),
                    visualDensity: VisualDensity.compact,
                    tooltip: 'Close',
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const _FieldLabel('Client'),
              const SizedBox(height: 7),
              _FieldBox(
                value: selectedClient == null
                    ? 'Select a client…'
                    : clientDisplayName(selectedClient),
                muted: selectedClient == null,
                onTap: clients.isEmpty
                    ? null
                    : () async {
                        final id = await showPelviPickerSheet<int>(
                          context: context,
                          title: 'Select a client',
                          selected: clientId,
                          searchable: true,
                          searchHint: 'Search name or phone',
                          options: [
                            for (final cl in clients)
                              PelviPickerOption(
                                value: cl.id,
                                label: clientDisplayName(cl),
                                subtitle: (cl.phone ?? '').trim().isEmpty
                                    ? null
                                    : cl.phone,
                                searchText:
                                    '${clientDisplayName(cl)} ${cl.phone ?? ''}',
                              ),
                          ],
                        );
                        if (id != null) onPickClient(id);
                      },
              ),
              if (clients.isEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Add a client first, then book a visit.',
                  style: TextStyle(fontSize: 11, color: c.inkMuted),
                ),
              ],
              const SizedBox(height: 16),
              const _FieldLabel('Date'),
              const SizedBox(height: 7),
              _FieldBox(
                value: formatNoteDate(selected),
                onTap: onPickDate,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const _FieldLabel('Starts'),
                        const SizedBox(height: 7),
                        _FieldBox(
                          value: _hhmm(starts),
                          onTap: onPickStarts,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const _FieldLabel('Ends'),
                        const SizedBox(height: 7),
                        _FieldBox(
                          value: _hhmm(ends),
                          onTap: onPickEnds,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const _FieldLabel('Duration'),
              const SizedBox(height: 7),
              _FieldBox(
                value: '$durationMins min',
                onTap: onPickDuration,
              ),
              const SizedBox(height: 16),
              const _FieldLabel('Practitioner'),
              const SizedBox(height: 7),
              _FieldBox(
                value: practitionerLabel.isEmpty ? '—' : practitionerLabel,
                muted: practitionerLabel.isEmpty || practitionerLabel == '—',
                onTap: !canReassign || _bookable.isEmpty
                    ? null
                    : () async {
                        final uid = await showPelviPickerSheet<String>(
                          context: context,
                          title: 'Practitioner',
                          selected: practitionerUid,
                          options: [
                            for (final member in _bookable)
                              PelviPickerOption(
                                value: member.uid,
                                label: memberLabel(member),
                              ),
                          ],
                        );
                        if (uid != null) onPickPractitioner(uid);
                      },
              ),
              const SizedBox(height: 16),
              const _FieldLabel('Visit reason'),
              const SizedBox(height: 7),
              VisitReasonInput(
                controller: visitReasonCtrl,
                minutes: durationMins,
                practitionerUid: practitionerUid,
                style: TextStyle(fontSize: 13, color: c.ink),
                decoration: desktopVisitReasonDecoration(c),
              ),
              const SizedBox(height: 16),
              const _FieldLabel('Appointment notes'),
              const SizedBox(height: 7),
              TextField(
                controller: notesCtrl,
                maxLines: 3,
                style: TextStyle(fontSize: 13, color: c.ink),
                decoration: InputDecoration(
                  hintText: 'Enter optional booking details…',
                  hintStyle: TextStyle(fontSize: 13, color: c.inkMuted),
                  filled: true,
                  fillColor: c.surface,
                  contentPadding: const EdgeInsets.all(12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(PelviRadius.sm),
                    borderSide: BorderSide(color: c.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(PelviRadius.sm),
                    borderSide: BorderSide(color: c.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(PelviRadius.sm),
                    borderSide: BorderSide(color: c.pink700),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: onCancel,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: c.surface,
                      side: BorderSide(color: c.border),
                      minimumSize: const Size(0, 38),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(PelviRadius.sm),
                      ),
                    ),
                    child: Text(
                      'Cancel',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                  FilledButton(
                    onPressed: canSave ? onSave : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: canSave ? c.pink700 : c.surfaceMuted,
                      foregroundColor: canSave ? c.inkInverse : c.inkMuted,
                      disabledBackgroundColor: c.surfaceMuted,
                      disabledForegroundColor: c.inkMuted,
                      minimumSize: const Size(0, 38),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(PelviRadius.sm),
                      ),
                    ),
                    child: Text(
                      saving ? 'Saving…' : 'Save appointment',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                canSave
                    ? 'Timezone: ${timezone.replaceAll('_', ' ')} · label only (device clock).'
                    : 'Select a client before saving. Timezone: ${timezone.replaceAll('_', ' ')} · label only (device clock).',
                style: TextStyle(fontSize: 10, color: c.inkMuted),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ReassignPanel extends StatelessWidget {
  const _ReassignPanel({
    required this.row,
    required this.members,
    required this.practitionerUid,
    required this.day,
    required this.starts,
    required this.ends,
    required this.notesCtrl,
    required this.visitReasonCtrl,
    required this.hasNote,
    required this.durationMins,
    required this.defaultMins,
    required this.canMutate,
    required this.canReassign,
    required this.saving,
    required this.onClose,
    required this.onPick,
    required this.onPickDate,
    required this.onPickStarts,
    required this.onPickEnds,
    required this.onPickDuration,
    required this.onSoap,
    required this.onBookAgain,
    required this.onSave,
    required this.onDelete,
  });

  final ({Appointment appointment, Client client}) row;
  final List<OrgMember> members;
  final String practitionerUid;
  final DateTime day;
  final TimeOfDay starts;
  final TimeOfDay ends;
  final TextEditingController notesCtrl;
  final TextEditingController visitReasonCtrl;
  final bool? hasNote;
  final int durationMins;
  final int defaultMins;
  final bool canMutate;
  final bool canReassign;
  final bool saving;
  final VoidCallback onClose;
  final ValueChanged<String> onPick;
  final VoidCallback onPickDate;
  final VoidCallback onPickStarts;
  final VoidCallback onPickEnds;
  final VoidCallback onPickDuration;
  final VoidCallback onSoap;
  final VoidCallback onBookAgain;
  final VoidCallback onSave;
  final VoidCallback onDelete;

  List<OrgMember> get _bookable => [
        for (final member in members)
          if (isBookablePractitioner(member)) member,
      ];

  String _label(String uid) {
    for (final member in members) {
      if (member.uid != uid) continue;
      final name = memberLabel(member);
      if (!isBookablePractitioner(member)) return '$name (unavailable)';
      return name;
    }
    return uid.isEmpty ? '—' : uid;
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final appt = row.appointment;
    final bookable = _bookable;
    final pracChanged = practitionerUid != appt.practitionerUid;
    OrgMember? selected;
    for (final member in bookable) {
      if (member.uid == practitionerUid) selected = member;
    }
    final oldEnd = appointmentEffectiveEnd(
      appt.startsAt,
      appt.endsAt,
      defaultMins,
    );
    final fieldsDirty = !_sameDay(day, appt.startsAt) ||
        starts.hour != appt.startsAt.hour ||
        starts.minute != appt.startsAt.minute ||
        ends.hour != oldEnd.hour ||
        ends.minute != oldEnd.minute;

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _ClientProfileLink(
                  name: clientDisplayName(row.client),
                  onTap: () => ShellNavigation.maybeOf(context)
                      ?.openClientProfile
                      ?.call(row.client.id),
                ),
              ),
              IconButton(
                onPressed: onClose,
                icon: Icon(Icons.close, size: 18, color: c.inkMuted),
                visualDensity: VisualDensity.compact,
                tooltip: 'Close',
              ),
            ],
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: saving ? null : onBookAgain,
            style: OutlinedButton.styleFrom(
              foregroundColor: c.pink700,
              side: BorderSide(color: c.pink700),
              minimumSize: const Size(0, 38),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(PelviRadius.sm),
              ),
            ),
            icon: const Icon(Icons.event_repeat, size: 18),
            label: const Text(
              'Book again',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: c.border),
          const SizedBox(height: 16),
          const _FieldLabel('Date'),
          const SizedBox(height: 7),
          _FieldBox(
            value: formatNoteDate(day),
            onTap: canMutate ? onPickDate : null,
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _FieldLabel('Starts'),
                    const SizedBox(height: 7),
                    _FieldBox(
                      value: _hhmm(starts),
                      onTap: canMutate ? onPickStarts : null,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const _FieldLabel('Ends'),
                    const SizedBox(height: 7),
                    _FieldBox(
                      value: _hhmm(ends),
                      onTap: canMutate ? onPickEnds : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const _FieldLabel('Duration'),
          const SizedBox(height: 7),
          _FieldBox(
            value: '$durationMins min',
            onTap: canMutate ? onPickDuration : null,
          ),
          const SizedBox(height: 16),
          const _FieldLabel('Practitioner'),
          const SizedBox(height: 7),
          _FieldBox(
            value: _label(practitionerUid),
            muted: practitionerUid.isEmpty,
            onTap: !canMutate || !canReassign || bookable.isEmpty
                ? null
                : () async {
                    final uid = await showPelviPickerSheet<String>(
                      context: context,
                      title: 'Practitioner',
                      selected: practitionerUid,
                      options: [
                        for (final member in bookable)
                          PelviPickerOption(
                            value: member.uid,
                            label: memberLabel(member),
                          ),
                      ],
                    );
                    if (uid != null) onPick(uid);
                  },
          ),
          if (!canMutate) ...[
            const SizedBox(height: 8),
            Text(
              'Only an owner or admin can change another practitioner\'s booking.',
              style: TextStyle(fontSize: 11, height: 1.5, color: c.inkMuted),
            ),
          ] else if (!canReassign) ...[
            const SizedBox(height: 8),
            Text(
              'Owners and admins can move this booking.',
              style: TextStyle(fontSize: 11, height: 1.5, color: c.inkMuted),
            ),
          ],
          const SizedBox(height: 16),
          const _FieldLabel('Visit reason'),
          const SizedBox(height: 7),
          VisitReasonInput(
            controller: visitReasonCtrl,
            minutes: durationMins,
            practitionerUid: practitionerUid,
            enabled: canMutate,
            style: TextStyle(fontSize: 13, color: c.ink),
            decoration: desktopVisitReasonDecoration(c),
          ),
          const SizedBox(height: 16),
          const _FieldLabel('Appointment notes'),
          const SizedBox(height: 7),
          TextField(
            controller: notesCtrl,
            maxLines: 3,
            enabled: canMutate,
            style: TextStyle(fontSize: 13, color: c.ink),
            decoration: InputDecoration(
              hintText: 'Enter optional booking details…',
              hintStyle: TextStyle(fontSize: 13, color: c.inkMuted),
              filled: true,
              fillColor: c.surface,
              contentPadding: const EdgeInsets.all(12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(PelviRadius.sm),
                borderSide: BorderSide(color: c.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(PelviRadius.sm),
                borderSide: BorderSide(color: c.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(PelviRadius.sm),
                borderSide: BorderSide(color: c.pink700),
              ),
              disabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(PelviRadius.sm),
                borderSide: BorderSide(color: c.border),
              ),
            ),
          ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([notesCtrl, visitReasonCtrl]),
            builder: (context, _) {
              final notesDirty =
                  notesCtrl.text.trim() != (appt.notes ?? '').trim();
              final reasonDirty = visitReasonCtrl.text.trim() !=
                  (appt.visitReason ?? '').trim();
              final reasonOk = visitReasonCtrl.text.trim().isNotEmpty;
              final canSave = canMutate &&
                  !saving &&
                  reasonOk &&
                  (fieldsDirty ||
                      notesDirty ||
                      reasonDirty ||
                      (pracChanged && canReassign && selected != null));
              return FilledButton(
                onPressed: canSave ? onSave : null,
                style: FilledButton.styleFrom(
                  backgroundColor: canSave ? c.pink700 : c.surfaceMuted,
                  foregroundColor: canSave ? c.inkInverse : c.inkMuted,
                  disabledBackgroundColor: c.surfaceMuted,
                  disabledForegroundColor: c.inkMuted,
                  minimumSize: const Size(0, 38),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(PelviRadius.sm),
                  ),
                ),
                child: Text(
                  saving ? 'Saving…' : 'Save changes',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: saving ? null : onSoap,
            style: OutlinedButton.styleFrom(
              backgroundColor: c.surface,
              side: BorderSide(color: c.border),
              minimumSize: const Size(0, 38),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(PelviRadius.sm),
              ),
            ),
            child: Text(
              hasNote == true ? 'Open SOAP note' : 'Create SOAP note',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
          ),
          if (canMutate) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: saving ? null : onDelete,
              style: TextButton.styleFrom(
                foregroundColor: c.danger,
                disabledForegroundColor: c.inkMuted,
                minimumSize: const Size(0, 38),
              ),
              child: const Text(
                'Delete',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: PelviColors.of(context).ink,
      ),
    );
  }
}

class _ClientProfileLink extends StatefulWidget {
  const _ClientProfileLink({required this.name, required this.onTap});

  final String name;
  final VoidCallback onTap;

  @override
  State<_ClientProfileLink> createState() => _ClientProfileLinkState();
}

class _ClientProfileLinkState extends State<_ClientProfileLink> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final color = _hover ? c.pink700 : c.ink;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Tooltip(
          message: 'Client profile',
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Icon(Icons.person_outline, size: 20, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.name,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: color,
                      decoration: _hover
                          ? TextDecoration.underline
                          : TextDecoration.none,
                      decorationColor: color,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FieldBox extends StatelessWidget {
  const _FieldBox({
    required this.value,
    this.muted = false,
    this.onTap,
  });

  final String value;
  final bool muted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(PelviRadius.sm),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PelviRadius.sm),
            border: Border.all(color: c.border),
          ),
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            style: TextStyle(
              fontSize: 13,
              color: muted ? c.inkMuted : c.ink,
            ),
          ),
        ),
      ),
    );
  }
}

/// Shade outside clinic hours and the half-hour rules, one paint.
class _HourGridPainter extends CustomPainter {
  const _HourGridPainter({
    required this.clinicStart,
    required this.clinicEnd,
    required this.hours,
    required this.hourH,
    required this.shade,
    required this.hourLine,
    required this.halfHourLine,
  });

  final int clinicStart;
  final int clinicEnd;
  final int hours;
  final double hourH;
  final Color shade;
  final Color hourLine;
  final Color halfHourLine;

  @override
  void paint(Canvas canvas, Size size) {
    final shadePaint = Paint()..color = shade;
    final topH = clinicStart * hourH;
    if (topH > 0) {
      canvas.drawRect(Rect.fromLTWH(0, 0, size.width, topH), shadePaint);
    }
    final bottomTop = clinicEnd * hourH;
    if (bottomTop < size.height) {
      canvas.drawRect(
        Rect.fromLTWH(0, bottomTop, size.width, size.height - bottomTop),
        shadePaint,
      );
    }
    final hourPaint = Paint()..color = hourLine;
    final halfPaint = Paint()..color = halfHourLine;
    for (var i = 0; i <= hours * 2; i++) {
      canvas.drawRect(
        Rect.fromLTWH(0, i * (hourH / 2), size.width, 1),
        i.isEven ? hourPaint : halfPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _HourGridPainter old) {
    return clinicStart != old.clinicStart ||
        clinicEnd != old.clinicEnd ||
        hours != old.hours ||
        hourH != old.hourH ||
        shade != old.shade ||
        hourLine != old.hourLine ||
        halfHourLine != old.halfHourLine;
  }
}
