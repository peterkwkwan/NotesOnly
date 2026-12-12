import 'package:flutter/material.dart';

import '../../data/auth.dart';
import '../../data/calendar_billing.dart';
import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../data/org.dart';
import '../../data/org_directory.dart';
import '../../data/visit_reason_prices.dart';
import '../../theme/theme.dart';
import '../../widgets/empty_state.dart';
import '../appointments/appointment_agenda_row.dart';
import '../appointments/appointment_form_screen.dart';
import '../notes/note_format.dart';
import '../shell/desktop_chrome.dart';
import 'calendar_practitioner_colors.dart';
import 'calendar_practitioner_filter.dart';
import 'web_calendar_page.dart';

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

const _weekdayLetters = ['S', 'M', 'T', 'W', 'T', 'F', 'S'];

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  late DateTime _month;
  late DateTime _selected;
  bool _showBillableTotals = true;

  bool _rosterStarted = false;
  String _selfUid = '';
  String _orgId = '';
  Set<String> _filterUids = {};
  List<OrgMember> _members = const [];
  Map<String, String> _memberNames = {};

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    _selected = _dateOnly(now);
    // Default Me-only before async roster/settings restore.
    final self = NotesAuth.currentUser?.uid ?? '';
    _selfUid = self;
    if (self.isNotEmpty) _filterUids = {self};
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_rosterStarted) return;
    _rosterStarted = true;
    _loadRoster();
  }

  void _shiftMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
      if (_selected.year != _month.year || _selected.month != _month.month) {
        _selected = DateTime(_month.year, _month.month, 1);
      }
    });
  }

  void _openNewAppointment() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AppointmentFormScreen(initialDay: _selected),
      ),
    );
  }

  List<OrgMember> get _bookableMembers => [
        for (final m in _members)
          if (isBookablePractitioner(m)) m,
      ];

  Future<void> _loadRoster() async {
    try {
      final db = AppDatabaseProvider.of(context);
      final orgId = await db.getSetting(AppDatabase.activeOrgIdKey);
      final self = NotesAuth.currentUser?.uid ?? '';
      if (!mounted) return;
      setState(() {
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
      final raw = await db.getSetting(calendarFilterUidsKey(orgId, self));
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
      setState(() {
        _members = members;
        _memberNames = names;
        _filterUids = selected;
      });
    } catch (_) {
      final self = NotesAuth.currentUser?.uid ?? '';
      if (!mounted || self.isEmpty) return;
      setState(() {
        if (_filterUids.isEmpty) _filterUids = {self};
      });
    }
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

  bool _matchesFilter(String practitionerUid) => matchesCalendarFilter(
        filterUids: _filterUids,
        practitionerUid: practitionerUid,
        selfUid: _selfUid,
      );

  List<({Appointment appointment, Client client})> _filteredRows(
    List<({Appointment appointment, Client client})> rows,
  ) {
    if (_filterUids.isEmpty) return rows;
    return [
      for (final r in rows)
        if (_matchesFilter(r.appointment.practitionerUid)) r,
    ];
  }

  Map<DateTime, int> _countsFromRows(
    List<({Appointment appointment, Client client})> rows,
  ) {
    final counts = <DateTime, int>{};
    for (final r in _filteredRows(rows)) {
      final a = r.appointment.startsAt;
      final d = DateTime(a.year, a.month, a.day);
      counts[d] = (counts[d] ?? 0) + 1;
    }
    return counts;
  }

  String get _filterButtonLabel {
    if (_filterUids.length == 1 &&
        _selfUid.isNotEmpty &&
        _filterUids.contains(_selfUid)) {
      return 'Me';
    }
    if (_filterUids.isEmpty) return 'Me';
    return '${_filterUids.length}';
  }

  List<({String uid, String label, bool isSelf})> get _filterOptions {
    final seen = <String>{};
    final out = <({String uid, String label, bool isSelf})>[];
    if (_selfUid.isNotEmpty) {
      seen.add(_selfUid);
      out.add((uid: _selfUid, label: 'Me', isSelf: true));
    }
    for (final m in _bookableMembers) {
      if (!seen.add(m.uid)) continue;
      out.add((
        uid: m.uid,
        label: _memberNames[m.uid] ?? memberLabel(m),
        isSelf: false,
      ));
    }
    return out;
  }

  Future<void> _openPractitionerFilter() async {
    final options = _filterOptions;
    if (options.isEmpty) return;
    var draft = {..._filterUids};
    if (draft.isEmpty && _selfUid.isNotEmpty) draft = {_selfUid};

    final applied = await showModalBottomSheet<Set<String>>(
      context: context,
      backgroundColor: PelviColors.of(context).surface,
      barrierColor: PelviColors.of(context).overlay,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(PelviRadius.lg),
        ),
      ),
      builder: (context) {
        return _PractitionerFilterSheet(
          options: options,
          initial: draft,
        );
      },
    );
    if (applied == null || !mounted) return;
    setState(() => _filterUids = applied);
    await _persistFilter();
  }

  @override
  Widget build(BuildContext context) {
    if (isDesktopShell(context)) {
      return const WebCalendarPage();
    }

    final db = AppDatabaseProvider.of(context);
    final text = Theme.of(context).textTheme;
    final today = _dateOnly(DateTime.now());
    final monthStart = DateTime(_month.year, _month.month);
    final monthEnd = DateTime(_month.year, _month.month + 1);

    final c = PelviColors.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Calendar'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: PelviSpace.xs),
            child: Center(
              child: _MobileBillableToggle(
                value: _showBillableTotals,
                onChanged: (v) => setState(() => _showBillableTotals = v),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: PelviSpace.sm),
            child: Center(
              child: Material(
                color: c.surface,
                borderRadius: BorderRadius.circular(PelviRadius.sm),
                child: InkWell(
                  onTap: _openPractitionerFilter,
                  borderRadius: BorderRadius.circular(PelviRadius.sm),
                  child: Container(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(PelviRadius.sm),
                      border: Border.all(color: c.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _filterButtonLabel,
                          style: text.labelLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: c.ink,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.filter_list,
                          size: 18,
                          color: c.inkMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: StreamBuilder(
        stream: db.watchDefaultAppointmentMinutes(),
        builder: (context, minsSnap) {
          final defaultMinutes = minsSnap.data ?? 60;
          return StreamBuilder<String?>(
            stream: db.watchSetting(AppDatabase.visitReasonTemplatesKey),
            builder: (context, catalogSnap) {
              final catalog = parseVisitReasonCatalog(catalogSnap.data);
              return StreamBuilder<int>(
                stream: db.watchPractitionerPayoutPercent(),
                builder: (context, payoutSnap) {
              final payoutPercent = payoutSnap.data ??
                  AppDatabase.defaultPractitionerPayoutPercent;
              return StreamBuilder(
                stream: db.watchAppointmentsWithClientInRange(
                  // Leading/trailing week the grid shows outside this month.
                  DateTime(
                    monthStart.year,
                    monthStart.month,
                    monthStart.day - 6,
                  ),
                  DateTime(
                    monthEnd.year,
                    monthEnd.month,
                    monthEnd.day + 6,
                  ),
                ),
                builder: (context, monthSnap) {
                  final monthRows = _filteredRows(
                    monthSnap.data ?? const [],
                  );
                  final counts = _countsFromRows(monthRows);
                  final now = DateTime.now();
                  final billables = billableAppointmentsInMonth(
                    appointments: [
                      for (final row in monthRows) row.appointment,
                    ],
                    catalog: catalog,
                    month: _month,
                    defaultMinutes: defaultMinutes,
                  );
                  final billing = computeMonthBillingTotals(
                    billables: billables,
                    month: _month,
                    now: now,
                    payoutPercent: payoutPercent,
                  );
                  final dailyBilled = dailyBilledTotals(
                    billables: billables,
                    now: now,
                    payoutPercent: payoutPercent,
                  );
                  final selectedBilled =
                      dailyBilled[_dateOnly(_selected)] ?? 0;
                  final currency = catalog.currency;

                  return StreamBuilder(
                    stream: db.watchAppointmentsWithClientOnDay(_selected),
                    builder: (context, daySnap) {
                      final rows = daySnap.data == null
                          ? null
                          : _filteredRows(daySnap.data!);
                      final isToday = _sameDay(_selected, today);

                      return CustomScrollView(
                        slivers: [
                          if (_showBillableTotals)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  PelviSpace.page,
                                  PelviSpace.md,
                                  PelviSpace.page,
                                  0,
                                ),
                                child: _MobileBillingSummary(
                                  month: _month,
                                  currency: currency,
                                  billed: billing.billed,
                                  projected: billing.projected,
                                ),
                              ),
                            ),
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                PelviSpace.page,
                                _showBillableTotals
                                    ? 22
                                    : PelviSpace.md,
                                PelviSpace.page,
                                0,
                              ),
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: c.surface,
                                  borderRadius:
                                      BorderRadius.circular(PelviRadius.lg),
                                  border: Border.all(color: c.border),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(PelviSpace.md),
                                  child: Column(
                                    children: [
                                      Row(
                                        children: [
                                          IconButton(
                                            tooltip: 'Previous month',
                                            onPressed: () => _shiftMonth(-1),
                                            visualDensity:
                                                VisualDensity.compact,
                                            icon: Icon(
                                              Icons.chevron_left,
                                              color: c.ink,
                                            ),
                                          ),
                                          Expanded(
                                            child: Text(
                                              '${_monthNames[_month.month - 1]} ${_month.year}',
                                              textAlign: TextAlign.center,
                                              style: text.titleLarge
                                                  ?.copyWith(fontSize: 19),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: 'Next month',
                                            onPressed: () => _shiftMonth(1),
                                            visualDensity:
                                                VisualDensity.compact,
                                            icon: Icon(
                                              Icons.chevron_right,
                                              color: c.ink,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: PelviSpace.md),
                                      Row(
                                        children: [
                                          for (final letter
                                              in _weekdayLetters)
                                            Expanded(
                                              child: Center(
                                                child: Text(
                                                  letter,
                                                  style: text.labelMedium
                                                      ?.copyWith(
                                                    color: c.inkMuted,
                                                    fontSize: 11,
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: PelviSpace.sm),
                                      _MonthGrid(
                                        month: _month,
                                        selected: _selected,
                                        today: today,
                                        counts: counts,
                                        showBillableTotals:
                                            _showBillableTotals,
                                        dailyBilled: dailyBilled,
                                        onSelect: (day) => setState(
                                          () => _selected = day,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                PelviSpace.page,
                                PelviSpace.md,
                                PelviSpace.page,
                                PelviSpace.md,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.touch_app_outlined,
                                    size: 14,
                                    color: c.inkMuted,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _showBillableTotals
                                          ? 'Tap a day to see appointments · \$ = practitioner payout ($currency)'
                                          : 'Tap a day to see appointments',
                                      style: text.labelMedium?.copyWith(
                                        fontSize: 11,
                                        color: c.inkMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                PelviSpace.page,
                                0,
                                PelviSpace.page,
                                PelviSpace.sm,
                              ),
                              child: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      formatNoteDate(_selected),
                                      style: text.labelLarge,
                                    ),
                                  ),
                                  if (_showBillableTotals) ...[
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: c.pink50,
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: Text(
                                        'Payout ${formatBillableMoney(currency, selectedBilled)}',
                                        style: TextStyle(
                                          fontSize: 11,
                                          height: 16 / 11,
                                          fontWeight: FontWeight.w500,
                                          color: c.pink950,
                                        ),
                                      ),
                                    ),
                                  ],
                                  TextButton(
                                    onPressed: _openNewAppointment,
                                    style: TextButton.styleFrom(
                                      foregroundColor: c.pink700,
                                    ),
                                    child: const Text('Add'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (rows == null)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: CircularProgressIndicator(
                                  color: c.pink700,
                                ),
                              ),
                            )
                          else if (rows.isEmpty)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  PelviSpace.page,
                                  PelviSpace.sm,
                                  PelviSpace.page,
                                  PelviSpace.lg,
                                ),
                                child: DashedEmptyWell(
                                  message: 'No appointments this day.',
                                  ctaLabel: 'Add appointment',
                                  onCta: _openNewAppointment,
                                ),
                              ),
                            )
                          else
                            SliverList.separated(
                              itemCount: rows.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final row = rows[index];
                                final past = isToday &&
                                    row.appointment.startsAt.isBefore(now);
                                final multi = _filterUids.length > 1;
                                final uid =
                                    row.appointment.practitionerUid.isEmpty
                                        ? _selfUid
                                        : row.appointment.practitionerUid;
                                return AppointmentAgendaRow(
                                  appointment: row.appointment,
                                  client: row.client,
                                  past: past,
                                  defaultMinutes: defaultMinutes,
                                  railColor: multi
                                      ? practitionerColors(
                                          c: PelviColors.of(context),
                                          uid: uid,
                                          selfUid: _selfUid,
                                          rosterUids: [
                                            for (final m in _bookableMembers)
                                              m.uid,
                                          ],
                                        ).accent
                                      : null,
                                  practitionerLabel: multi
                                      ? (_memberNames[uid] ??
                                          (uid == _selfUid ? 'Me' : null))
                                      : null,
                                );
                              },
                            ),
                        ],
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

class _PractitionerFilterSheet extends StatefulWidget {
  const _PractitionerFilterSheet({
    required this.options,
    required this.initial,
  });

  final List<({String uid, String label, bool isSelf})> options;
  final Set<String> initial;

  @override
  State<_PractitionerFilterSheet> createState() =>
      _PractitionerFilterSheetState();
}

class _PractitionerFilterSheetState extends State<_PractitionerFilterSheet> {
  late Set<String> _draft;

  @override
  void initState() {
    super.initState();
    _draft = {...widget.initial};
  }

  void _toggle(String uid) {
    setState(() {
      final next = {..._draft};
      if (next.contains(uid)) {
        if (next.length <= 1) return;
        next.remove(uid);
      } else {
        next.add(uid);
      }
      _draft = next;
    });
  }

  void _selectAll() {
    setState(() {
      _draft = {for (final o in widget.options) o.uid};
    });
  }

  Color _badgeFill(int index, PelviPalette c) {
    final fills = [c.pink400, c.purple400, c.pink700];
    return fills[index % fills.length];
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final text = Theme.of(context).textTheme;
    final bottom = MediaQuery.paddingOf(context).bottom;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          PelviSpace.page,
          PelviSpace.sm,
          PelviSpace.page,
          PelviSpace.md + bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: c.border,
                  borderRadius: BorderRadius.circular(PelviRadius.full),
                ),
              ),
            ),
            const SizedBox(height: PelviSpace.md),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Filter practitioners',
                    style: text.titleLarge,
                  ),
                ),
                TextButton(
                  onPressed: _selectAll,
                  style: TextButton.styleFrom(
                    foregroundColor: c.pink700,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    'Select all',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: PelviSpace.sm),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.45,
              ),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.options.length,
                itemBuilder: (context, index) {
                  final o = widget.options[index];
                  final selected = _draft.contains(o.uid);
                  final initials = o.isSelf
                      ? 'ME'
                      : practitionerInitials(o.label);
                  return InkWell(
                    onTap: () => _toggle(o.uid),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: PelviSpace.sm + 2,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 24,
                            height: 24,
                            child: Checkbox(
                              value: selected,
                              onChanged: (_) => _toggle(o.uid),
                              activeColor: c.pink700,
                              shape: RoundedRectangleBorder(
                                borderRadius:
                                    BorderRadius.circular(PelviRadius.sm),
                              ),
                              side: BorderSide(color: c.border, width: 1.5),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                          const SizedBox(width: PelviSpace.md),
                          Expanded(
                            child: Text(
                              o.label,
                              style: text.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w500,
                                color: c.ink,
                              ),
                            ),
                          ),
                          CircleAvatar(
                            radius: 16,
                            backgroundColor: _badgeFill(index, c),
                            child: Text(
                              initials,
                              style: text.labelSmall?.copyWith(
                                color: c.inkInverse,
                                fontWeight: FontWeight.w600,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: PelviSpace.md),
            SizedBox(
              height: 48,
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(_draft),
                style: FilledButton.styleFrom(
                  backgroundColor: c.pink700,
                  foregroundColor: c.inkInverse,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(PelviRadius.full),
                  ),
                ),
                child: const Text(
                  'Done',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MobileBillableToggle extends StatelessWidget {
  const _MobileBillableToggle({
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
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: c.border),
      ),
      child: InkWell(
        onTap: () => onChanged(!value),
        borderRadius: BorderRadius.circular(9),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Show billable totals',
                style: TextStyle(
                  fontSize: 11,
                  height: 16 / 11,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(width: 8),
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

class _MobileBillingSummary extends StatelessWidget {
  const _MobileBillingSummary({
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
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(PelviRadius.lg),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${_monthNames[month.month - 1]} ${month.year} practitioner payout',
            style: TextStyle(
              fontSize: 13,
              height: 18 / 13,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          const SizedBox(height: 11),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _MobileBillingMetric(
                  label: 'Practitioner billed',
                  amount: formatBillableMoney(currency, billed),
                  caption: 'Payout share of billed',
                  accent: c.ink,
                ),
              ),
              Container(width: 1, height: 62, color: c.border),
              const SizedBox(width: 12),
              Expanded(
                child: _MobileBillingMetric(
                  label: 'Practitioner projected',
                  amount: formatBillableMoney(currency, projected),
                  // Formula also adds revenue run-rate × remaining days.
                  caption: 'Payout share of projected',
                  accent: c.pink950,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MobileBillingMetric extends StatelessWidget {
  const _MobileBillingMetric({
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
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            height: 16 / 12,
            fontWeight: FontWeight.w600,
            color: accent,
          ),
        ),
        const SizedBox(height: 3),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            amount,
            style: TextStyle(
              fontSize: 22,
              height: 26 / 22,
              fontWeight: FontWeight.w600,
              color: accent,
            ),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          caption,
          style: TextStyle(
            fontSize: 11,
            height: 15 / 11,
            color: c.inkMuted,
          ),
        ),
      ],
    );
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.month,
    required this.selected,
    required this.today,
    required this.counts,
    required this.showBillableTotals,
    required this.dailyBilled,
    required this.onSelect,
  });

  final DateTime month;
  final DateTime selected;
  final DateTime today;
  final Map<DateTime, int> counts;
  final bool showBillableTotals;
  final Map<DateTime, int> dailyBilled;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final c = PelviColors.of(context);
    final first = DateTime(month.year, month.month);
    // Sunday-first: weekday % 7 → col (Sun=0 … Sat=6).
    final leading = first.weekday % 7;
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final cellCount = ((leading + daysInMonth + 6) ~/ 7) * 7;
    final cellH = showBillableTotals ? 64.0 : 52.0;

    return Column(
      children: [
        for (var row = 0; row < cellCount ~/ 7; row++)
          Row(
            children: [
              for (var col = 0; col < 7; col++)
                Expanded(
                  child: Builder(
                    builder: (context) {
                      final index = row * 7 + col;
                      final dayNum = index - leading + 1;
                      final inMonth = dayNum >= 1 && dayNum <= daysInMonth;
                      // DateTime normalizes day 0 and day 32 into adjacent months.
                      final day = DateTime(month.year, month.month, dayNum);
                      final count = counts[day] ?? 0;
                      final billed = dailyBilled[_dateOnly(day)] ?? 0;
                      final isSelected = _sameDay(day, selected);
                      final isToday = _sameDay(day, today);

                      return Padding(
                        padding: const EdgeInsets.all(2),
                        child: Material(
                          color: isSelected ? c.pink50 : Colors.transparent,
                          borderRadius: BorderRadius.circular(PelviRadius.md),
                          child: InkWell(
                            onTap: () => onSelect(day),
                            borderRadius:
                                BorderRadius.circular(PelviRadius.md),
                            splashColor: c.surfaceMuted,
                            highlightColor: c.surfaceMuted,
                            child: SizedBox(
                              height: cellH,
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Text(
                                    '${day.day}',
                                    style: text.labelLarge?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: isSelected
                                          ? c.pink700
                                          : inMonth
                                              ? c.ink
                                              : c.inkMuted,
                                      decoration: isToday && !isSelected
                                          ? TextDecoration.underline
                                          : TextDecoration.none,
                                      decorationColor: c.inkMuted,
                                    ),
                                  ),
                                  Text(
                                    count > 0 ? '$count' : ' ',
                                    style: text.labelSmall?.copyWith(
                                      fontSize: 11,
                                      height: 1.2,
                                      fontWeight: FontWeight.w500,
                                      color: count > 0
                                          ? c.inkMuted
                                          : Colors.transparent,
                                    ),
                                  ),
                                  if (showBillableTotals && billed > 0)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 1),
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          formatDailyBilledCell(billed),
                                          maxLines: 1,
                                          style: TextStyle(
                                            fontSize: 9,
                                            height: 11 / 9,
                                            fontWeight: FontWeight.w600,
                                            color: c.pink950,
                                          ),
                                        ),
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
    );
  }
}
