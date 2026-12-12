import 'package:flutter/material.dart';

import '../../data/appointment_overlap.dart';
import '../../data/apricot_link_snack.dart';
import '../../data/auth.dart';
import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../data/org.dart';
import '../../data/org_directory.dart';
import '../../theme/theme.dart';
import '../../widgets/picker_sheet.dart';
import '../../widgets/show_snack.dart';
import '../clients/client_format.dart';
import '../notes/note_format.dart';
import '../shell/desktop_chrome.dart';
import 'appointment_form_screen.dart';
import 'visit_reason_field.dart';

/// Desktop full-page create flow (Figma `Desktop / New appointment` `164:226`).
class WebNewAppointmentPage extends StatefulWidget {
  const WebNewAppointmentPage({
    super.key,
    this.clientId,
    this.initialDay,
    this.initialTime,
    this.breadcrumb,
  });

  /// When set, client is locked to this id (e.g. from Client profile).
  final int? clientId;

  /// Optional day seed (defaults to today).
  final DateTime? initialDay;

  /// Optional start time (defaults to [nextWholeHour]).
  final TimeOfDay? initialTime;

  /// Optional deeper crumb (e.g. `Clients / New appointment`). Empty = none.
  final String? breadcrumb;

  @override
  State<WebNewAppointmentPage> createState() => _WebNewAppointmentPageState();
}

class _WebNewAppointmentPageState extends State<WebNewAppointmentPage> {
  late DateTime _day;
  late TimeOfDay _time;
  int _durationMins = 60;
  int? _clientId;
  bool _saving = false;
  String? _clientError;
  bool _canAssignPractitioner = false;
  String _practitionerUid = '';
  List<OrgMember> _bookable = const [];
  final _visitReasonCtrl = TextEditingController();

  bool get _clientLocked => widget.clientId != null;

  @override
  void dispose() {
    _visitReasonCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final seed = widget.initialDay ?? DateTime.now();
    _day = DateTime(seed.year, seed.month, seed.day);
    _time = widget.initialTime ?? nextWholeHour();
    _clientId = widget.clientId;
    _practitionerUid = NotesAuth.currentUser?.uid ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadDefaultDuration();
      _loadCreatePractitioner();
    });
  }

  Future<void> _loadDefaultDuration() async {
    final mins =
        await AppDatabaseProvider.of(context).getDefaultAppointmentMinutes();
    if (!mounted) return;
    setState(() {
      _durationMins = AppDatabase.snapAppointmentDuration(mins);
    });
  }

  Future<void> _loadCreatePractitioner() async {
    if (!mounted) return;
    final db = AppDatabaseProvider.of(context);
    final roles =
        parseOrgRoles(await db.getSetting(AppDatabase.activeOrgRolesKey));
    final canAssign = mayReassignBooking(roles);
    if (!canAssign) {
      if (!mounted) return;
      setState(() => _canAssignPractitioner = false);
      return;
    }
    final orgId = await db.getSetting(AppDatabase.activeOrgIdKey);
    if (orgId == null || orgId.isEmpty || !mounted) {
      setState(() => _canAssignPractitioner = true);
      return;
    }
    try {
      final members = await OrgDirectory().listMembers(orgId);
      final bookable = [
        for (final m in members)
          if (isBookablePractitioner(m)) m,
      ];
      if (!mounted) return;
      setState(() {
        _canAssignPractitioner = true;
        _bookable = bookable;
        if (_practitionerUid.isEmpty) {
          _practitionerUid = NotesAuth.currentUser?.uid ?? '';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _canAssignPractitioner = true);
    }
  }

  Future<void> _pickPractitioner() async {
    if (!_canAssignPractitioner || _bookable.isEmpty) return;
    final uid = await showPelviPickerSheet<String>(
      context: context,
      title: 'Practitioner',
      selected: _practitionerUid,
      options: [
        for (final member in _bookable)
          PelviPickerOption(
            value: member.uid,
            label: memberLabel(member),
          ),
      ],
    );
    if (uid != null) setState(() => _practitionerUid = uid);
  }

  String _practitionerLabel() {
    for (final member in _bookable) {
      if (member.uid == _practitionerUid) return memberLabel(member);
    }
    return _practitionerUid.isEmpty ? 'Select practitioner' : _practitionerUid;
  }

  DateTime get _startsAt => DateTime(
        _day.year,
        _day.month,
        _day.day,
        _time.hour,
        _time.minute,
      );

  DateTime get _endsAt =>
      _startsAt.add(Duration(minutes: _durationMins));

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _day,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      setState(() => _day = DateTime(picked.year, picked.month, picked.day));
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time,
    );
    if (picked != null) setState(() => _time = picked);
  }

  Future<void> _pickDuration() async {
    final mins = await showPelviPickerSheet<int>(
      context: context,
      title: 'Duration',
      selected: AppDatabase.appointmentDurationChoices.contains(_durationMins)
          ? _durationMins
          : AppDatabase.snapAppointmentDuration(_durationMins),
      options: [
        for (final m in AppDatabase.appointmentDurationChoices)
          PelviPickerOption(value: m, label: '$m minutes'),
      ],
    );
    if (mins != null) setState(() => _durationMins = mins);
  }

  Future<void> _pickClient(List<Client> clients) async {
    final id = await showPelviPickerSheet<int>(
      context: context,
      title: 'Client',
      selected: _clientId,
      searchable: true,
      searchHint: 'Search name or phone',
      options: [
        for (final c in clients)
          PelviPickerOption(
            value: c.id,
            label: clientDisplayName(c),
            subtitle: (c.phone ?? '').trim().isEmpty ? null : c.phone,
            searchText: '${clientDisplayName(c)} ${c.phone ?? ''}',
          ),
      ],
    );
    if (id != null) {
      setState(() {
        _clientId = id;
        _clientError = null;
      });
    }
  }

  void _cancel() {
    if (_saving) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  Future<void> _save() async {
    final clientId = _clientId;
    if (clientId == null) {
      setState(() => _clientError = 'Pick a client');
      return;
    }
    if (_visitReasonCtrl.text.trim().isEmpty) {
      showPelviSnackBar(context, 'Enter a visit reason');
      return;
    }
    setState(() => _saving = true);
    final db = AppDatabaseProvider.of(context);
    try {
      final id = await db.insertAppointment(
        clientId: clientId,
        startsAt: _startsAt,
        endsAt: _endsAt,
        visitReason: _visitReasonCtrl.text,
        practitionerUid: _canAssignPractitioner && _practitionerUid.isNotEmpty
            ? _practitionerUid
            : null,
      );
      watchApricotAfterSave(db, id);
      if (!mounted) return;
      Navigator.of(context).pop();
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
    final crumb = widget.breadcrumb ?? '';

    return ColoredBox(
      color: c.canvas,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DesktopPageHeader(
              title: 'New appointment',
              subtitle: 'Book a visit for a client.',
              breadcrumb: crumb,
              onBreadcrumbAncestor: crumb.isEmpty
                  ? null
                  : (_) {
                      final nav = Navigator.of(context);
                      if (nav.canPop()) nav.pop();
                    },
            ),
            const SizedBox(height: 26),
            Container(
              width: 760,
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(PelviRadius.button),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Appointment details',
                    style: TextStyle(
                      fontSize: 18,
                      height: 1.5,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const _FieldLabel('Client'),
                  const SizedBox(height: 8),
                  if (_clientLocked)
                    FutureBuilder<Client?>(
                      future: db.getClient(widget.clientId!),
                      builder: (context, snap) {
                        final name = snap.data == null
                            ? '…'
                            : clientDisplayName(snap.data!);
                        return _FieldBox(value: name);
                      },
                    )
                  else
                    StreamBuilder<List<Client>>(
                      stream: db.watchClients(),
                      builder: (context, snap) {
                        final clients = snap.data ?? const <Client>[];
                        Client? selected;
                        for (final cl in clients) {
                          if (cl.id == _clientId) {
                            selected = cl;
                            break;
                          }
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _FieldBox(
                              value: selected == null
                                  ? 'Select client'
                                  : clientDisplayName(selected),
                              muted: selected == null,
                              showChevron: true,
                              onTap: clients.isEmpty
                                  ? null
                                  : () => _pickClient(clients),
                            ),
                            if (clients.isEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                'Add a client first, then book a visit.',
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.5,
                                  color: c.inkMuted,
                                ),
                              ),
                            ] else if (_clientError != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                _clientError!,
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.5,
                                  color: c.danger,
                                ),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  const SizedBox(height: 24),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const _FieldLabel('Date'),
                            const SizedBox(height: 8),
                            _FieldBox(
                              value: formatNoteDate(_day),
                              onTap: _pickDate,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 20),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const _FieldLabel('Time'),
                            const SizedBox(height: 8),
                            _FieldBox(
                              value: formatApptTime(
                                DateTime(0, 1, 1, _time.hour, _time.minute),
                              ),
                              onTap: _pickTime,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  const _FieldLabel('Duration'),
                  const SizedBox(height: 8),
                  _FieldBox(
                    value: '$_durationMins minutes',
                    showChevron: true,
                    onTap: _pickDuration,
                  ),
                  if (_canAssignPractitioner) ...[
                    const SizedBox(height: 24),
                    const _FieldLabel('Practitioner'),
                    const SizedBox(height: 8),
                    _FieldBox(
                      value: _practitionerLabel(),
                      muted: _practitionerUid.isEmpty,
                      showChevron: true,
                      onTap: _bookable.isEmpty ? null : _pickPractitioner,
                    ),
                  ],
                  const SizedBox(height: 24),
                  const _FieldLabel('Visit reason'),
                  const SizedBox(height: 8),
                  VisitReasonInput(
                    controller: _visitReasonCtrl,
                    minutes: _durationMins,
                    practitionerUid: _practitionerUid,
                    style: TextStyle(fontSize: 13, color: c.ink),
                    decoration: desktopVisitReasonDecoration(c),
                  ),
                  const SizedBox(height: 24),
                  Divider(height: 1, thickness: 1, color: c.border),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      const Spacer(),
                      OutlinedButton(
                        onPressed: _saving ? null : _cancel,
                        style: DesktopChromeButtons.outlined(c),
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: DesktopChromeButtons.gap),
                      FilledButton(
                        onPressed:
                            _saving || (!_clientLocked && _clientId == null)
                                ? null
                                : _save,
                        style: DesktopChromeButtons.filled(c),
                        child: _saving
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: c.inkInverse,
                                ),
                              )
                            : const Text('Save appointment'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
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
        fontSize: 13,
        fontWeight: FontWeight.w400,
        height: 1.5,
        color: PelviColors.of(context).ink,
      ),
    );
  }
}

class _FieldBox extends StatelessWidget {
  const _FieldBox({
    required this.value,
    this.muted = false,
    this.showChevron = false,
    this.onTap,
  });

  final String value;
  final bool muted;
  final bool showChevron;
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
          width: double.infinity,
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PelviRadius.sm),
            border: Border.all(color: c.border),
          ),
          alignment: Alignment.centerLeft,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  value,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: muted ? c.inkMuted : c.ink,
                  ),
                ),
              ),
              if (showChevron)
                Icon(
                  Icons.keyboard_arrow_down,
                  size: 14,
                  color: c.inkMuted,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
