import 'package:flutter/material.dart';

import '../../data/appointment_overlap.dart';
import '../../data/apricot_link_snack.dart';
import '../../data/auth.dart';
import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../data/org.dart';
import '../../theme/theme.dart';
import '../../widgets/show_snack.dart';
import '../clients/client_format.dart';
import '../notes/note_format.dart';
import '../notes/open_note.dart';
import '../shell/desktop_chrome.dart';
import 'visit_reason_field.dart';

/// Desktop full-page edit flow (Figma `Desktop / Edit appointment` `166:41`).
class WebEditAppointmentPage extends StatefulWidget {
  const WebEditAppointmentPage({
    super.key,
    required this.appointment,
    this.clientName,
  });

  final Appointment appointment;

  /// Optional display name for breadcrumbs (avoids a flash of "…").
  final String? clientName;

  @override
  State<WebEditAppointmentPage> createState() => _WebEditAppointmentPageState();
}

class _WebEditAppointmentPageState extends State<WebEditAppointmentPage> {
  late DateTime _day;
  late TimeOfDay _time;
  final _notesCtrl = TextEditingController();
  final _visitReasonCtrl = TextEditingController();
  bool _saving = false;
  bool? _hasNote;
  String? _clientName;
  bool _canMutate = true;

  @override
  void initState() {
    super.initState();
    final existing = widget.appointment;
    _day = DateTime(
      existing.startsAt.year,
      existing.startsAt.month,
      existing.startsAt.day,
    );
    _time = TimeOfDay(
      hour: existing.startsAt.hour,
      minute: existing.startsAt.minute,
    );
    _notesCtrl.text = existing.notes ?? '';
    _visitReasonCtrl.text = existing.visitReason ?? '';
    _clientName = widget.clientName;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadClientName();
      _loadHasNote();
      _loadCanMutate();
    });
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    _visitReasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCanMutate() async {
    if (!mounted) return;
    final db = AppDatabaseProvider.of(context);
    final self = NotesAuth.currentUser?.uid ?? '';
    if (self.isEmpty) return;
    final roles =
        parseOrgRoles(await db.getSetting(AppDatabase.activeOrgRolesKey));
    if (!mounted) return;
    setState(() {
      _canMutate = mayMutateBooking(
        actor: roles,
        selfUid: self,
        practitionerUid: widget.appointment.practitionerUid,
      );
    });
  }

  DateTime get _startsAt => DateTime(
        _day.year,
        _day.month,
        _day.day,
        _time.hour,
        _time.minute,
      );

  String get _crumbWhen =>
      '${formatNoteDate(_startsAt)}, ${formatApptTime(_startsAt)}';

  Future<void> _loadClientName() async {
    if (_clientName != null && _clientName!.isNotEmpty) return;
    final client = await AppDatabaseProvider.of(context)
        .getClient(widget.appointment.clientId);
    if (!mounted || client == null) return;
    setState(() => _clientName = clientDisplayName(client));
  }

  Future<void> _loadHasNote() async {
    final note = await AppDatabaseProvider.of(context)
        .getNoteForAppointment(widget.appointment.id);
    if (!mounted) return;
    setState(() => _hasNote = note != null);
  }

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

  Future<void> _openSoap() async {
    await openNoteForAppointment(
      context,
      appointmentId: widget.appointment.id,
      clientId: widget.appointment.clientId,
      noteDate: _startsAt,
    );
    if (!mounted) return;
    await _loadHasNote();
  }

  void _cancel() {
    if (_saving) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  Future<void> _confirmDelete() async {
    if (_saving || !_canMutate) return;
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
      final db = AppDatabaseProvider.of(context);
      await db.deleteAppointment(widget.appointment.id);
      watchApricotAfterSave(db, widget.appointment.id);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      showPelviSnackBar(context, 'Could not delete: $e');
      setState(() => _saving = false);
    }
  }

  Future<void> _save() async {
    if (!_canMutate) {
      showPelviSnackBar(
        context,
        'Only an owner or admin can change another practitioner\'s booking',
      );
      return;
    }
    if (_visitReasonCtrl.text.trim().isEmpty) {
      showPelviSnackBar(context, 'Enter a visit reason');
      return;
    }
    setState(() => _saving = true);
    final db = AppDatabaseProvider.of(context);
    try {
      await db.updateAppointment(
        id: widget.appointment.id,
        startsAt: _startsAt,
        notes: _notesCtrl.text,
        visitReason: _visitReasonCtrl.text,
      );
      watchApricotAfterSave(db, widget.appointment.id);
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
    final name = (_clientName == null || _clientName!.isEmpty)
        ? '…'
        : _clientName!;
    final crumb = 'Clients / $name / $_crumbWhen';

    return ColoredBox(
      color: c.canvas,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DesktopPageHeader(
              title: 'Edit appointment',
              subtitle: 'Update this visit.',
              breadcrumb: crumb,
              onBreadcrumbAncestor: (_) {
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
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Appointment details',
                          style: TextStyle(
                            fontSize: 18,
                            height: 1.5,
                            fontWeight: FontWeight.w600,
                            color: c.ink,
                          ),
                        ),
                      ),
                      OutlinedButton(
                        onPressed: _saving ? null : _openSoap,
                        style: DesktopChromeButtons.outlined(c),
                        child: Text(
                          _hasNote == true
                              ? 'Open SOAP note'
                              : 'Create SOAP note',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  const _FieldLabel('Client'),
                  const SizedBox(height: 8),
                  FutureBuilder<Client?>(
                    future: db.getClient(widget.appointment.clientId),
                    builder: (context, snap) {
                      final display = snap.data == null
                          ? name
                          : clientDisplayName(snap.data!);
                      return _FieldBox(
                        value: display,
                        showChevron: true,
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
                              onTap: _canMutate ? _pickDate : null,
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
                              onTap: _canMutate ? _pickTime : null,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  const _FieldLabel('Visit reason'),
                  const SizedBox(height: 8),
                  StreamBuilder<int>(
                    stream: db.watchDefaultAppointmentMinutes(),
                    builder: (context, snap) {
                      final end = appointmentEffectiveEnd(
                        widget.appointment.startsAt,
                        widget.appointment.endsAt,
                        snap.data ?? 60,
                      );
                      final minutes = AppDatabase.snapAppointmentDuration(
                        end.difference(widget.appointment.startsAt).inMinutes,
                      );
                      return VisitReasonInput(
                        controller: _visitReasonCtrl,
                        minutes: minutes,
                        practitionerUid: widget.appointment.practitionerUid,
                        enabled: _canMutate,
                        style: TextStyle(fontSize: 13, color: c.ink),
                        decoration: desktopVisitReasonDecoration(c),
                      );
                    },
                  ),
                  const SizedBox(height: 24),
                  const _FieldLabel('Appointment notes'),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _notesCtrl,
                    maxLines: 3,
                    enabled: _canMutate,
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
                  const SizedBox(height: 24),
                  Divider(height: 1, thickness: 1, color: c.border),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      if (_canMutate)
                        TextButton(
                          onPressed: _saving ? null : _confirmDelete,
                          style: TextButton.styleFrom(
                            foregroundColor: c.danger,
                            disabledForegroundColor: c.inkMuted,
                            minimumSize: const Size(0, DesktopChromeButtons.height),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                            textStyle: DesktopChromeButtons.labelStyle,
                          ),
                          child: const Text('Delete'),
                        ),
                      const Spacer(),
                      OutlinedButton(
                        onPressed: _saving ? null : _cancel,
                        style: DesktopChromeButtons.outlined(c),
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: DesktopChromeButtons.gap),
                      FilledButton(
                        onPressed: _saving || !_canMutate ? null : _save,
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
                            : const Text('Save changes'),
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
