import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/appointment_overlap.dart';
import '../../data/auth.dart';
import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../theme/theme.dart';
import '../appointments/web_edit_appointment_page.dart';
import '../appointments/web_new_appointment_page.dart';
import '../clients/client_format.dart';
import '../clients/client_profile_screen.dart';
import '../notes/open_note.dart';
import '../shell/desktop_chrome.dart';

typedef _AgendaRow = ({Appointment appointment, Client client});

typedef _DraftRow = ({Note note, Client client});

typedef _CountCard = ({int count, String title, String detail});

typedef _UpNextView = ({
  int clientId,
  String name,
  String initials,
  String dayLabel,
  String meta,
});

String _selfUid() => NotesAuth.currentUser?.uid ?? '';

String? _uidArg() {
  final uid = _selfUid();
  return uid.isEmpty ? null : uid;
}

bool _sameAgendaRows(List<_AgendaRow> a, List<_AgendaRow> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].appointment != b[i].appointment || a[i].client != b[i].client) {
      return false;
    }
  }
  return true;
}

bool _sameUpNext(_AgendaRow? a, _AgendaRow? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return a == null && b == null;
  return a.appointment.startsAt == b.appointment.startsAt &&
      a.appointment.status == b.appointment.status &&
      a.client.id == b.client.id &&
      a.client.firstName == b.client.firstName &&
      a.client.lastName == b.client.lastName;
}

_UpNextView? _upNextView(_AgendaRow? row) {
  if (row == null) return null;
  final starts = row.appointment.startsAt;
  return (
    clientId: row.client.id,
    name: clientDisplayName(row.client),
    initials: clientInitials(row.client),
    dayLabel: _upNextDayLabel(starts),
    meta:
        '${formatApptTime(starts)} · ${appointmentStatusLabel(row.appointment.status)}',
  );
}

_CountCard _draftCard(List<_DraftRow> drafts) {
  final count = drafts.length;
  final title = count == 1 ? 'Open SOAP draft' : 'Open SOAP drafts';
  if (drafts.isEmpty) {
    return (count: count, title: title, detail: 'No open drafts');
  }
  final first = drafts.first;
  return (
    count: count,
    title: title,
    detail:
        '${clientDisplayName(first.client)} · ${_shortNoteDay(first.note.noteDate)}',
  );
}

/// One stable Drift subscription. Nested [StreamBuilder]s used to mint a new
/// stream on every outer event, which resubscribed the inner watches and
/// rebuilt every visit.
class _Query<T> extends StatefulWidget {
  const _Query({
    required this.create,
    required this.builder,
    this.day,
  });

  /// Calendar day this query is pinned to. A later day resubscribes.
  final DateTime? day;
  final Stream<T> Function(AppDatabase db) create;
  final Widget Function(BuildContext context, AsyncSnapshot<T> snap) builder;

  @override
  State<_Query<T>> createState() => _QueryState<T>();
}

class _QueryState<T> extends State<_Query<T>> {
  AppDatabase? _db;
  DateTime? _day;
  Stream<T>? _stream;
  var _bound = false;

  void _bind(AppDatabase db) {
    final day = widget.day;
    if (_bound && identical(_db, db) && _day == day) return;
    _bound = true;
    _db = db;
    _day = day;
    _stream = widget.create(db);
  }

  @override
  void didUpdateWidget(covariant _Query<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind(AppDatabaseProvider.of(context));
  }

  @override
  Widget build(BuildContext context) {
    _bind(AppDatabaseProvider.of(context));
    return StreamBuilder<T>(
      stream: _stream,
      builder: widget.builder,
    );
  }
}

/// Figma `NotesOnly · Today` page body (desktop shell already supplies chrome).
class WebTodayDashboard extends StatelessWidget {
  const WebTodayDashboard({super.key});

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final dateLabel = _agendaDateLabel(today);

    return ColoredBox(
      color: c.canvas,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: _Query<List<_AgendaRow>>(
          day: today,
          create: (db) => db
              .watchAppointmentsWithClientOnDay(
                today,
                practitionerUid: _selfUid(),
              )
              .distinct(_sameAgendaRows),
          builder: (context, apptSnap) {
            final rows = apptSnap.data ?? const <_AgendaRow>[];
            return _RecallScope(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                const _HeroRow(),
                const SizedBox(height: 26),
                Row(
                  children: [
                    Expanded(child: _ApptSummaryCard(rows: rows)),
                    const SizedBox(width: 18),
                    const Expanded(child: _DraftSummaryCard()),
                    const SizedBox(width: 18),
                    const Expanded(child: _RecallSummaryCard()),
                  ],
                ),
                const SizedBox(height: 26),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final sideBySide = constraints.maxWidth >= 980;
                    final agenda = _AgendaBlock(
                      dateLabel: dateLabel,
                      rows: rows,
                    );
                    final side = SizedBox(
                      width: sideBySide ? 340 : double.infinity,
                      child: Column(
                        children: [
                          const _RecallSideCard(),
                          const SizedBox(height: 24),
                          _UpNextCard(day: tomorrow),
                        ],
                      ),
                    );
                    if (!sideBySide) {
                      return Column(
                        children: [
                          agenda,
                          const SizedBox(height: 24),
                          side,
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: agenda),
                        const SizedBox(width: 24),
                        side,
                      ],
                    );
                  },
                ),
              ],
            ),
            );
          },
        ),
      ),
    );
  }
}

String _pad2(int n) => n.toString().padLeft(2, '0');

String _agendaDateLabel(DateTime d) {
  const weekdays = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
  const months = [
    'JAN',
    'FEB',
    'MAR',
    'APR',
    'MAY',
    'JUN',
    'JUL',
    'AUG',
    'SEP',
    'OCT',
    'NOV',
    'DEC',
  ];
  return '${weekdays[d.weekday - 1]}, ${d.day} ${months[d.month - 1]}';
}

String _upNextDayLabel(DateTime d) {
  const weekdays = [
    'MONDAY',
    'TUESDAY',
    'WEDNESDAY',
    'THURSDAY',
    'FRIDAY',
    'SATURDAY',
    'SUNDAY',
  ];
  const months = [
    'JANUARY',
    'FEBRUARY',
    'MARCH',
    'APRIL',
    'MAY',
    'JUNE',
    'JULY',
    'AUGUST',
    'SEPTEMBER',
    'OCTOBER',
    'NOVEMBER',
    'DECEMBER',
  ];
  return '${weekdays[d.weekday - 1]}, ${d.day} ${months[d.month - 1]}';
}

class _HeroRow extends StatelessWidget {
  const _HeroRow();

  @override
  Widget build(BuildContext context) {
    return DesktopPageHeader(
      title: 'A little more room for care.',
      actions: [
        DesktopFilledAction(
          icon: Icons.add,
          label: 'Add appointment',
          onPressed: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    WebNewAppointmentPage(initialDay: DateTime.now()),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ApptSummaryCard extends StatelessWidget {
  const _ApptSummaryCard({required this.rows});

  final List<_AgendaRow> rows;

  @override
  Widget build(BuildContext context) {
    final count = rows.length;
    final detail = rows.isEmpty
        ? 'Nothing booked'
        : '${clientDisplayName(rows.first.client)} · ${formatApptTime(rows.first.appointment.startsAt)}';
    return _SummaryCard(
      count: count,
      title: count == 1 ? 'Appointment today' : 'Appointments today',
      detail: detail,
      icon: Icons.calendar_month_outlined,
    );
  }
}

class _DraftSummaryCard extends StatelessWidget {
  const _DraftSummaryCard();

  @override
  Widget build(BuildContext context) {
    return _Query<_CountCard>(
      create: (db) => db.watchOpenSoapDrafts().map(_draftCard).distinct(),
      builder: (context, snap) {
        final card = snap.data ??
            (
              count: 0,
              title: 'Open SOAP drafts',
              detail: 'No open drafts',
            );
        return _SummaryCard(
          count: card.count,
          title: card.title,
          detail: card.detail,
          icon: Icons.edit_note_outlined,
        );
      },
    );
  }
}

class _RecallData extends InheritedWidget {
  const _RecallData({
    required this.count,
    required this.days,
    required super.child,
  });

  final int count;
  final int days;

  static _RecallData of(BuildContext context) {
    final data = context.dependOnInheritedWidgetOfExactType<_RecallData>();
    assert(data != null, '_RecallData missing');
    return data!;
  }

  @override
  bool updateShouldNotify(_RecallData oldWidget) =>
      count != oldWidget.count || days != oldWidget.days;
}

/// One inbox subscription shared by the summary card and the side panel.
/// The bell already materialises the client list; Today only needs the count.
class _RecallScope extends StatefulWidget {
  const _RecallScope({required this.child});

  final Widget child;

  @override
  State<_RecallScope> createState() => _RecallScopeState();
}

class _RecallScopeState extends State<_RecallScope> {
  StreamSubscription<int>? _countSub;
  StreamSubscription<int>? _daysSub;
  int _count = 0;
  int _days = 14;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_countSub != null) return;
    final db = AppDatabaseProvider.of(context);
    _countSub = db
        .watchRecallInboxClients()
        .map((rows) => rows.length)
        .distinct()
        .listen((count) {
      if (mounted && count != _count) setState(() => _count = count);
    });
    _daysSub = db.watchRecallDays().distinct().listen((days) {
      if (mounted && days != _days) setState(() => _days = days);
    });
  }

  @override
  void dispose() {
    _countSub?.cancel();
    _daysSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _RecallData(count: _count, days: _days, child: widget.child);
  }
}

class _RecallSummaryCard extends StatelessWidget {
  const _RecallSummaryCard();

  @override
  Widget build(BuildContext context) {
    final data = _RecallData.of(context);
    final detail =
        data.days <= 0 ? 'Recall off' : '${data.days}-day recall window';
    return _SummaryCard(
      count: data.count,
      title: data.count == 1 ? 'Client due for recall' : 'Clients due for recall',
      detail: detail,
      icon: Icons.replay_outlined,
    );
  }
}

class _RecallSideCard extends StatelessWidget {
  const _RecallSideCard();

  @override
  Widget build(BuildContext context) {
    final data = _RecallData.of(context);
    return _RecallsPanel(count: data.count, recallDays: data.days);
  }
}

class _UpNextCard extends StatelessWidget {
  const _UpNextCard({required this.day});

  final DateTime day;

  @override
  Widget build(BuildContext context) {
    return _Query<_UpNextView?>(
      day: day,
      create: (db) => db
          .watchNextAppointmentOnOrAfter(day, practitionerUid: _selfUid())
          .distinct(_sameUpNext)
          .map(_upNextView),
      builder: (context, snap) => _UpNextPanel(next: snap.data),
    );
  }
}

class _AgendaBlock extends StatelessWidget {
  const _AgendaBlock({required this.dateLabel, required this.rows});

  final String dateLabel;
  final List<_AgendaRow> rows;

  @override
  Widget build(BuildContext context) {
    final uid = _uidArg();
    return _Query<int>(
      create: (db) => db.watchDefaultAppointmentMinutes(uid: uid),
      builder: (context, minsSnap) {
        final minutes = minsSnap.data ?? 60;
        return _Query<String?>(
          create: (db) => db.watchPractitionerName(uid: uid),
          builder: (context, nameSnap) {
            return _AgendaPanel(
              dateLabel: dateLabel,
              rows: rows,
              defaultMinutes: minutes,
              practitionerName: (nameSnap.data ?? '').trim(),
            );
          },
        );
      },
    );
  }
}

String _shortNoteDay(DateTime d) => '${d.day} ${_monthShort(d.month)}';

String _monthShort(int m) {
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return months[m - 1];
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.count,
    required this.title,
    required this.detail,
    required this.icon,
  });

  final int count;
  final String title;
  final String detail;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          Text(
            _pad2(count),
            style: TextStyle(
              fontSize: 36,
              height: 1,
              letterSpacing: -1,
              color: c.pink700,
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                Text(
                  detail,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.5,
                    color: c.inkMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          Icon(icon, size: 18, color: c.inkMuted),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: child,
    );
  }
}

class _PanelLink extends StatelessWidget {
  const _PanelLink({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return InkWell(
      onTap: onTap,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          height: 1.5,
          fontWeight: FontWeight.w600,
          color: c.pink700,
        ),
      ),
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.title, this.link});

  final String title;
  final Widget? link;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 17,
              height: 1.5,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (link != null) ...[const SizedBox(width: 8), link!],
      ],
    );
  }
}

class _AgendaPanel extends StatelessWidget {
  const _AgendaPanel({
    required this.dateLabel,
    required this.rows,
    required this.defaultMinutes,
    required this.practitionerName,
  });

  final String dateLabel;
  final List<_AgendaRow> rows;
  final int defaultMinutes;
  final String practitionerName;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final countLabel =
        rows.length == 1 ? '1 appointment' : '${rows.length} appointments';
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelHeader(
            title: 'Your agenda',
            link: _PanelLink(
              label: 'Open calendar →',
              onTap: () =>
                  ShellNavigation.maybeOf(context)?.goTo(DesktopDest.calendar),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Text(
                dateLabel,
                style: TextStyle(fontSize: 12, height: 1.5, color: c.inkMuted),
              ),
              const Spacer(),
              Text(
                countLabel,
                style: TextStyle(fontSize: 12, height: 1.5, color: c.inkMuted),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Divider(height: 1, color: c.border),
          if (rows.isEmpty) ...[
            const SizedBox(height: 18),
            Text(
              'No appointments scheduled for today.',
              style: TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted),
            ),
          ] else
            _AgendaList(
              rows: rows,
              defaultMinutes: defaultMinutes,
              practitionerName: practitionerName,
            ),
        ],
      ),
    );
  }
}

class _HeldVisit {
  _HeldVisit({
    required this.tile,
    required this.appointment,
    required this.client,
    required this.defaultMinutes,
    required this.practitionerName,
  });

  final Widget tile;
  final Appointment appointment;
  final Client client;
  final int defaultMinutes;
  final String practitionerName;
}

class _AgendaList extends StatefulWidget {
  const _AgendaList({
    required this.rows,
    required this.defaultMinutes,
    required this.practitionerName,
  });

  final List<_AgendaRow> rows;
  final int defaultMinutes;
  final String practitionerName;

  @override
  State<_AgendaList> createState() => _AgendaListState();
}

class _AgendaListState extends State<_AgendaList> {
  final _held = <int, _HeldVisit>{};

  @override
  Widget build(BuildContext context) {
    final keep = <int>{};
    final children = <Widget>[];
    for (final row in widget.rows) {
      final id = row.appointment.id;
      keep.add(id);
      final prev = _held[id];
      if (prev != null &&
          prev.appointment == row.appointment &&
          prev.client == row.client &&
          prev.defaultMinutes == widget.defaultMinutes &&
          prev.practitionerName == widget.practitionerName) {
        // Same instance: the element skips this visit's build.
        children.add(prev.tile);
        continue;
      }
      final endsAt = appointmentEffectiveEnd(
        row.appointment.startsAt,
        row.appointment.endsAt,
        widget.defaultMinutes,
      );
      final minutes = endsAt.difference(row.appointment.startsAt).inMinutes;
      final tile = Padding(
        key: ValueKey<int>(id),
        padding: const EdgeInsets.only(top: 18),
        child: _AgendaVisit(
          appointment: row.appointment,
          client: row.client,
          practitionerName: widget.practitionerName,
          phone: (row.client.phone ?? '').trim(),
          clientName: clientDisplayName(row.client),
          initials: clientInitials(row.client),
          startLabel: formatApptTime(row.appointment.startsAt),
          endLabel: formatApptTime(endsAt),
          statusDuration:
              '${appointmentStatusLabel(row.appointment.status)} - $minutes min',
        ),
      );
      _held[id] = _HeldVisit(
        tile: tile,
        appointment: row.appointment,
        client: row.client,
        defaultMinutes: widget.defaultMinutes,
        practitionerName: widget.practitionerName,
      );
      children.add(tile);
    }
    _held.removeWhere((id, _) => !keep.contains(id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

class _AgendaVisit extends StatelessWidget {
  const _AgendaVisit({
    required this.appointment,
    required this.client,
    required this.practitionerName,
    required this.phone,
    required this.clientName,
    required this.initials,
    required this.startLabel,
    required this.endLabel,
    required this.statusDuration,
  });

  final Appointment appointment;
  final Client client;
  final String practitionerName;
  final String phone;
  final String clientName;
  final String initials;
  final String startLabel;
  final String endLabel;
  final String statusDuration;

  void _openClientProfile(BuildContext context) {
    final open = ShellNavigation.maybeOf(context)?.openClientProfile;
    if (open != null) {
      open(client.id);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ClientProfileScreen(clientId: client.id),
      ),
    );
  }

  void _openEdit(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WebEditAppointmentPage(
          appointment: appointment,
          clientName: clientName,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final avatar = clientAvatarColors(client, c);
    final metaParts = <String>[
      if (phone.isNotEmpty) phone,
      if (practitionerName.isNotEmpty) practitionerName,
    ];

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 62,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  startLabel,
                  style: TextStyle(
                    fontSize: 18,
                    height: 1.5,
                    fontWeight: FontWeight.w500,
                    color: c.ink,
                  ),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      width: 1,
                      color: c.border,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  endLabel,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.5,
                    color: c.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: c.canvas,
                borderRadius: BorderRadius.circular(PelviRadius.md),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: avatar.wash,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          initials,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: avatar.ink,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _ClientNameLink(
                              name: clientName,
                              onTap: () => _openClientProfile(context),
                            ),
                            if (metaParts.isNotEmpty)
                              Text(
                                metaParts.join(' · '),
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.5,
                                  color: c.inkMuted,
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        onPressed: () => _openEdit(context),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: c.surface,
                          foregroundColor: c.ink,
                          side: BorderSide(color: c.border),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          visualDensity: VisualDensity.compact,
                          shape: RoundedRectangleBorder(
                            borderRadius:
                                BorderRadius.circular(PelviRadius.sm),
                          ),
                        ),
                        child: const Text(
                          'Edit appointment',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Divider(height: 1, color: c.border),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Text(
                        statusDuration,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: c.inkMuted,
                        ),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: () => openNoteForAppointment(
                          context,
                          appointmentId: appointment.id,
                          clientId: client.id,
                          noteDate: appointment.startsAt,
                        ),
                        icon: Icon(
                          Icons.edit_note_outlined,
                          size: 16,
                          color: c.pink700,
                        ),
                        label: Text(
                          'Start SOAP note',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.pink700,
                          ),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: c.pink50,
                          foregroundColor: c.pink700,
                          elevation: 0,
                          minimumSize: const Size(0, 38),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(PelviRadius.sm),
                          ),
                        ),
                      ),
                    ],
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

/// Same hover as calendar edit-panel `_ClientProfileLink` (pink + underline).
class _ClientNameLink extends StatefulWidget {
  const _ClientNameLink({required this.name, required this.onTap});

  final String name;
  final VoidCallback onTap;

  @override
  State<_ClientNameLink> createState() => _ClientNameLinkState();
}

class _ClientNameLinkState extends State<_ClientNameLink> {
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
          child: Text(
            widget.name,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 17,
              height: 1.5,
              fontWeight: FontWeight.w500,
              color: color,
              decoration:
                  _hover ? TextDecoration.underline : TextDecoration.none,
              decorationColor: color,
            ),
          ),
        ),
      ),
    );
  }
}

class _RecallsPanel extends StatelessWidget {
  const _RecallsPanel({required this.count, required this.recallDays});

  final int count;
  final int recallDays;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final windowCopy = recallDays <= 0
        ? 'Recall is turned off in Practice settings.'
        : 'Review clients with no visit in the last $recallDays days, then choose who to follow up with.';
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _PanelHeader(
            title: 'Client recalls',
            link: _PanelLink(
              label: 'Manage →',
              onTap: () => ShellNavigation.maybeOf(context)
                  ?.goTo(DesktopDest.clients),
            ),
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 42,
                  height: 1,
                  color: c.pink700,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                count == 1 ? 'client in Due' : 'clients in Due',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: c.inkMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            windowCopy,
            style: TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted),
          ),
          const SizedBox(height: 18),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () {
                final shell = ShellNavigation.maybeOf(context);
                if (shell?.openClientsDue != null) {
                  shell!.openClientsDue!();
                } else {
                  shell?.goTo(DesktopDest.clients);
                }
              },
              icon: Icon(Icons.people_outline, size: 16, color: c.pink700),
              label: Text(
                'Review Due clients',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: c.pink700,
                ),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: c.pink50,
                foregroundColor: c.pink700,
                elevation: 0,
                minimumSize: const Size(0, 38),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(PelviRadius.sm),
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          Divider(height: 1, color: c.border),
          const SizedBox(height: 18),
          Text(
            'Muted clients stay out of the Due list. Manage individual preferences in the client profile.',
            style: TextStyle(fontSize: 11, height: 1.5, color: c.inkMuted),
          ),
        ],
      ),
    );
  }
}

class _UpNextPanel extends StatelessWidget {
  const _UpNextPanel({required this.next});

  final _UpNextView? next;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final row = next;
    final purple = row != null && row.clientId.isOdd;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Up next',
            style: TextStyle(
              fontSize: 17,
              height: 1.5,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          if (row == null) ...[
            const SizedBox(height: 18),
            Text(
              'Nothing booked after today.',
              style: TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted),
            ),
          ] else ...[
            const SizedBox(height: 18),
            Text(
              row.dayLabel,
              style: TextStyle(
                fontSize: 11,
                height: 1.5,
                fontWeight: FontWeight.w600,
                color: c.purple700,
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: purple ? c.purple50 : c.pink50,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    row.initials,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: purple ? c.purple700 : c.pink700,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row.name,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.5,
                        fontWeight: FontWeight.w500,
                        color: c.ink,
                      ),
                    ),
                    Text(
                      row.meta,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: c.inkMuted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 18),
            Divider(height: 1, color: c.border),
            const SizedBox(height: 18),
            Text(
              'Review the profile and appointment history before opening a new note.',
              style: TextStyle(fontSize: 12, height: 1.5, color: c.inkMuted),
            ),
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ClientProfileScreen(clientId: row!.clientId),
                    ),
                  );
                },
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
                  'Open client profile',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
