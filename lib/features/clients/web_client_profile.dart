import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../theme/theme.dart';
import '../appointments/web_edit_appointment_page.dart';
import '../appointments/web_new_appointment_page.dart';
import '../notes/note_format.dart';
import '../notes/open_note.dart';
import '../shell/desktop_chrome.dart';
import 'client_format.dart';
import 'client_summary_box.dart';
import 'diagnosis_suggest_button.dart';
import 'phone_field.dart';

enum _HistoryTab { appointments, notes }

/// In-place draft for the profile fields. Seeded on edit, discarded on cancel.
class _ClientDraft {
  final first = TextEditingController();
  final last = TextEditingController();
  final phone = TextEditingController();
  final email = TextEditingController();
  final emergency = TextEditingController();
  final emergencyPhone = TextEditingController();
  final notes = TextEditingController();
  final diagnosisCurrent = TextEditingController();
  final diagnosisPast = TextEditingController();

  void load(Client client) {
    first.text = client.firstName;
    last.text = client.lastName;
    phone.text = client.phone ?? '';
    email.text = client.email ?? '';
    emergency.text = client.emergencyContact ?? '';
    emergencyPhone.text = client.emergencyContactPhone ?? '';
    notes.text = client.notes ?? '';
    diagnosisCurrent.text = client.diagnosisCurrent ?? '';
    diagnosisPast.text = client.diagnosisPast ?? '';
  }

  void dispose() {
    first.dispose();
    last.dispose();
    phone.dispose();
    email.dispose();
    emergency.dispose();
    emergencyPhone.dispose();
    notes.dispose();
    diagnosisCurrent.dispose();
    diagnosisPast.dispose();
  }
}

/// Desktop Client profile body (Figma `47:21845`). Shell chrome stays outside.
class WebClientProfile extends StatefulWidget {
  const WebClientProfile({super.key, required this.clientId});

  final int clientId;

  @override
  State<WebClientProfile> createState() => _WebClientProfileState();
}

class _WebClientProfileState extends State<WebClientProfile> {
  final _draft = _ClientDraft();
  bool _editing = false;
  bool _saving = false;
  bool _showRequired = false;
  Stream<Client?>? _clientStream;
  int? _clientStreamFor;
  AppDatabase? _clientStreamDb;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureClientStream();
  }

  @override
  void didUpdateWidget(WebClientProfile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clientId != widget.clientId) _ensureClientStream();
  }

  /// One stable client stream. A new stream in build() resubscribes Drift.
  void _ensureClientStream() {
    final db = AppDatabaseProvider.of(context);
    if (_clientStream != null &&
        _clientStreamFor == widget.clientId &&
        identical(_clientStreamDb, db)) {
      return;
    }
    _clientStreamDb = db;
    _clientStreamFor = widget.clientId;
    _clientStream = db.watchClient(widget.clientId).distinct();
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  void _beginEdit(Client client) {
    _draft.load(client);
    setState(() {
      _editing = true;
      _showRequired = false;
    });
  }

  void _cancelEdit() {
    setState(() {
      _editing = false;
      _showRequired = false;
    });
  }

  Future<void> _save(Client client) async {
    if (_saving) return;
    final missingName =
        _draft.first.text.trim().isEmpty || _draft.last.text.trim().isEmpty;
    if (missingName) {
      setState(() => _showRequired = true);
      return;
    }
    setState(() => _saving = true);
    final db = AppDatabaseProvider.of(context);
    try {
      final ok = await db.updateClient(
        id: client.id,
        firstName: _draft.first.text,
        lastName: _draft.last.text,
        phone: _draft.phone.text,
        email: _draft.email.text,
        emergencyContact: _draft.emergency.text,
        emergencyContactPhone: _draft.emergencyPhone.text,
        notes: _draft.notes.text,
        diagnosisCurrent: _draft.diagnosisCurrent.text,
        diagnosisPast: _draft.diagnosisPast.text,
      );
      if (!mounted || !ok) return;
      setState(() {
        _editing = false;
        _showRequired = false;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _launchExternal(Uri uri) async {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _onPhoneTap(String phone) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Phone'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'call'),
            child: const Text('Phone call'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'whatsapp'),
            child: const Text('WhatsApp'),
          ),
        ],
      ),
    );
    if (choice == null) return;
    if (choice == 'call') {
      await _launchExternal(Uri(scheme: 'tel', path: phone));
    } else {
      final digits = phone.replaceAll(RegExp(r'\D'), '');
      await _launchExternal(Uri.parse('https://wa.me/$digits'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);

    return ColoredBox(
      color: c.canvas,
      child: StreamBuilder<Client?>(
        stream: _clientStream,
        builder: (context, clientSnap) {
          final client = clientSnap.data;
          if (client == null) {
            return Center(
              child: clientSnap.connectionState == ConnectionState.waiting
                  ? CircularProgressIndicator(color: c.pink700)
                  : Text(
                      'Client gone',
                      style: TextStyle(color: c.inkMuted),
                    ),
            );
          }

          final name = clientDisplayName(client);

          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(32, 32, 32, 40),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    _PageHeading(
                      clientName: name,
                      editing: _editing,
                      saving: _saving,
                      onEdit: () => _beginEdit(client),
                      onCancel: _cancelEdit,
                      onSave: () => _save(client),
                      onNewAppt: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => WebNewAppointmentPage(
                              clientId: client.id,
                              breadcrumb: 'Clients / New appointment',
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 26),
                    _OverviewCard(
                      client: client,
                      editing: _editing,
                      draft: _draft,
                      showRequired: _showRequired,
                      onPhone: client.phone != null && client.phone!.isNotEmpty
                          ? () => _onPhoneTap(client.phone!)
                          : null,
                      onEmail: client.email != null && client.email!.isNotEmpty
                          ? () => _launchExternal(
                                Uri(scheme: 'mailto', path: client.email!),
                              )
                          : null,
                    ),
                    const SizedBox(height: 26),
                    _VisitWorkspace(
                      key: ValueKey(widget.clientId),
                      client: client,
                      clientName: name,
                      editing: _editing,
                      saving: _saving,
                      draft: _draft,
                      onEdit: () => _beginEdit(client),
                      onSave: () => _save(client),
                    ),
                  ]),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PageHeading extends StatelessWidget {
  const _PageHeading({
    required this.clientName,
    required this.editing,
    required this.saving,
    required this.onEdit,
    required this.onCancel,
    required this.onSave,
    required this.onNewAppt,
  });

  final String clientName;
  final bool editing;
  final bool saving;
  final VoidCallback onEdit;
  final VoidCallback onCancel;
  final VoidCallback onSave;
  final VoidCallback onNewAppt;

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: const Key('client-profile-heading'),
      child: DesktopPageHeader(
        title: 'Client profile',
        breadcrumb: 'Clients / $clientName',
        onBreadcrumbAncestor: (_) {
          final nav = Navigator.of(context);
          if (nav.canPop()) nav.pop();
        },
        actions: [
          if (editing) ...[
            DesktopOutlineAction(
              label: 'Cancel',
              onPressed: saving ? null : onCancel,
            ),
            DesktopFilledAction(
              label: 'Save',
              onPressed: saving ? null : onSave,
            ),
          ] else
            DesktopOutlineAction(
              icon: Icons.edit_outlined,
              label: 'Edit Profile',
              onPressed: onEdit,
            ),
          DesktopFilledAction(
            icon: Icons.add,
            label: 'New appointment',
            onPressed: onNewAppt,
          ),
        ],
      ),
    );
  }
}

class _OverviewCard extends StatelessWidget {
  const _OverviewCard({
    required this.client,
    required this.editing,
    required this.draft,
    required this.showRequired,
    required this.onPhone,
    required this.onEmail,
  });

  final Client client;
  final bool editing;
  final _ClientDraft draft;
  final bool showRequired;
  final VoidCallback? onPhone;
  final VoidCallback? onEmail;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final name = clientDisplayName(client);

    return Container(
      key: const Key('client-identity-card'),
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          Container(
            width: 64,
            height: 64,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.pink50,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              clientInitials(client),
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w500,
                color: c.pink700,
              ),
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: editing
                ? _IdentityFields(draft: draft, showRequired: showRequired)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              style: TextStyle(
                                fontSize: 24,
                                height: 1.5,
                                fontWeight: FontWeight.w500,
                                color: c.ink,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          _PinMark(client: client),
                        ],
                      ),
                      const SizedBox(height: 7),
                      Wrap(
                        spacing: 24,
                        runSpacing: 4,
                        children: [
                          if (client.phone != null && client.phone!.isNotEmpty)
                            InkWell(
                              onTap: onPhone,
                              child: Text(
                                displayPhone(client.phone!),
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 1.5,
                                  color: c.pink700,
                                ),
                              ),
                            ),
                          if (client.email != null && client.email!.isNotEmpty)
                            InkWell(
                              onTap: onEmail,
                              child: Text(
                                client.email!,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 1.5,
                                  color: c.pink700,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
          ),
          const SizedBox(width: 20),
          _NextAppointmentLine(clientId: client.id),
        ],
      ),
    );
  }
}

/// History + visit detail. Those two children are one widget instance for the
/// life of this State, so a client edit or a visit tap does not rebuild them.
class _VisitWorkspace extends StatefulWidget {
  const _VisitWorkspace({
    super.key,
    required this.client,
    required this.clientName,
    required this.editing,
    required this.saving,
    required this.draft,
    required this.onEdit,
    required this.onSave,
  });

  final Client client;
  final String clientName;
  final bool editing;
  final bool saving;
  final _ClientDraft draft;
  final VoidCallback onEdit;
  final VoidCallback onSave;

  @override
  State<_VisitWorkspace> createState() => _VisitWorkspaceState();
}

class _VisitWorkspaceState extends State<_VisitWorkspace> {
  final _selectedId = ValueNotifier<int?>(null);
  final _appts = ValueNotifier<List<Appointment>>(const []);
  final _notes = ValueNotifier<List<Note>>(const []);
  final _name = ValueNotifier<String>('');
  late final Widget _history;
  late final Widget _detail;
  StreamSubscription<List<Appointment>>? _apptSub;
  StreamSubscription<List<Note>>? _noteSub;
  int? _boundClientId;

  @override
  void initState() {
    super.initState();
    _name.value = widget.clientName;
    _history = _HistoryPane(
      appts: _appts,
      notes: _notes,
      selectedId: _selectedId,
    );
    _detail = _VisitPane(
      clientId: widget.client.id,
      clientName: _name,
      appts: _appts,
      notes: _notes,
      selectedId: _selectedId,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(_VisitWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clientName != widget.clientName &&
        _name.value != widget.clientName) {
      // Notifier during build marks the visit pane dirty mid-frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _name.value != widget.clientName) {
          _name.value = widget.clientName;
        }
      });
    }
    if (oldWidget.client.id != widget.client.id) _bind();
  }

  void _bind() {
    if (_apptSub != null && _boundClientId == widget.client.id) return;
    _boundClientId = widget.client.id;
    _apptSub?.cancel();
    _noteSub?.cancel();
    final db = AppDatabaseProvider.of(context);
    _apptSub = db.watchAppointmentsForClient(widget.client.id).listen((rows) {
      if (!mounted) return;
      if (!listEquals(_appts.value, rows)) _appts.value = rows;
      final id = _selectedId.value;
      final keep = id != null && rows.any((a) => a.id == id);
      if (keep) return;
      final next = rows.isEmpty ? null : rows.first.id;
      if (_selectedId.value != next) _selectedId.value = next;
    });
    _noteSub = db.watchNotesForClient(widget.client.id).listen((rows) {
      if (!mounted) return;
      if (!listEquals(_notes.value, rows)) _notes.value = rows;
    });
  }

  @override
  void dispose() {
    _apptSub?.cancel();
    _noteSub?.cancel();
    _selectedId.dispose();
    _appts.dispose();
    _notes.dispose();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final details = _DetailsColumn(
      client: widget.client,
      editing: widget.editing,
      saving: widget.saving,
      draft: widget.draft,
      onEdit: widget.onEdit,
      onSave: widget.onSave,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 900;
        if (!wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              details,
              const SizedBox(height: 24),
              _history,
              const SizedBox(height: 24),
              _detail,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 276, child: details),
            const SizedBox(width: 24),
            SizedBox(width: 340, child: _history),
            const SizedBox(width: 24),
            Expanded(child: _detail),
          ],
        );
      },
    );
  }
}

class _DetailsColumn extends StatelessWidget {
  const _DetailsColumn({
    required this.client,
    required this.editing,
    required this.saving,
    required this.draft,
    required this.onEdit,
    required this.onSave,
  });

  final Client client;
  final bool editing;
  final bool saving;
  final _ClientDraft draft;
  final VoidCallback onEdit;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final hasEmergency = (client.emergencyContact != null &&
            client.emergencyContact!.isNotEmpty) ||
        (client.emergencyContactPhone != null &&
            client.emergencyContactPhone!.isNotEmpty);
    final notes = (client.notes ?? '').trim();
    final diagnosisCurrent = (client.diagnosisCurrent ?? '').trim();
    final diagnosisPast = (client.diagnosisPast ?? '').trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Notes',
                      style: TextStyle(
                        fontSize: 17,
                        height: 1.5,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                  if (!editing)
                    DiagnosisSuggestButton(client: client, compact: true),
                ],
              ),
              const SizedBox(height: 18),
              if (editing) ...[
                _ProfileField(
                  label: 'DIAGNOSIS (CURRENT)',
                  controller: draft.diagnosisCurrent,
                  hint: 'Optional',
                  minLines: 2,
                  maxLines: 3,
                  keyboardType: TextInputType.multiline,
                  capitalization: TextCapitalization.sentences,
                ),
                const SizedBox(height: 8),
                _ProfileField(
                  label: 'DIAGNOSIS (PAST)',
                  controller: draft.diagnosisPast,
                  hint: 'Optional',
                  minLines: 2,
                  maxLines: 3,
                  keyboardType: TextInputType.multiline,
                  capitalization: TextCapitalization.sentences,
                ),
                const SizedBox(height: 18),
                _ProfileField(
                  label: 'REMARKS',
                  controller: draft.notes,
                  hint: 'Optional',
                  minLines: 3,
                  maxLines: 3,
                  keyboardType: TextInputType.multiline,
                  capitalization: TextCapitalization.sentences,
                ),
              ] else ...[
                Text(
                  'DIAGNOSIS (CURRENT)',
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: c.inkMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  diagnosisCurrent.isEmpty ? '-' : diagnosisCurrent,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: diagnosisCurrent.isEmpty ? c.inkMuted : c.ink,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'DIAGNOSIS (PAST)',
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: c.inkMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  diagnosisPast.isEmpty ? '-' : diagnosisPast,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: diagnosisPast.isEmpty ? c.inkMuted : c.ink,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'REMARKS',
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: c.inkMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  notes.isEmpty ? '-' : notes,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.5,
                    color: notes.isEmpty ? c.inkMuted : c.ink,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              if (editing)
                DesktopFilledAction(
                  label: 'Save',
                  onPressed: saving ? null : onSave,
                )
              else
                DesktopFilledAction(
                  icon: Icons.edit_outlined,
                  label: 'Edit details',
                  onPressed: onEdit,
                ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        ClientSummaryBox(client: client, compact: true),
        const SizedBox(height: 22),
        _Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Contact & preferences',
                style: TextStyle(
                  fontSize: 17,
                  height: 1.5,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 18),
              if (editing) ...[
                _ProfileField(
                  label: 'EMERGENCY CONTACT',
                  controller: draft.emergency,
                  hint: 'Optional',
                  capitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 18),
                _ProfileField(
                  label: 'EMERGENCY PHONE',
                  controller: draft.emergencyPhone,
                  hint: 'Optional',
                  keyboardType: TextInputType.phone,
                  textInputAction: TextInputAction.next,
                ),
              ] else ...[
                Text(
                  'EMERGENCY CONTACT',
                  style: TextStyle(
                    fontSize: 10,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: c.inkMuted,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  hasEmergency
                      ? [
                          if (client.emergencyContact != null &&
                              client.emergencyContact!.isNotEmpty)
                            client.emergencyContact!,
                          if (client.emergencyContactPhone != null &&
                              client.emergencyContactPhone!.isNotEmpty)
                            client.emergencyContactPhone!,
                        ].join(' · ')
                      : 'Not set',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.5,
                    color: hasEmergency ? c.ink : c.inkMuted,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 18),
              _RecallMuteSwitch(clientId: client.id),
            ],
          ),
        ),
      ],
    );
  }
}

class _HistoryPane extends StatefulWidget {
  const _HistoryPane({
    required this.appts,
    required this.notes,
    required this.selectedId,
  });

  final ValueListenable<List<Appointment>> appts;
  final ValueListenable<List<Note>> notes;
  final ValueListenable<int?> selectedId;

  @override
  State<_HistoryPane> createState() => _HistoryPaneState();
}

class _HistoryPaneState extends State<_HistoryPane> {
  _HistoryTab _tab = _HistoryTab.appointments;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final showAppts = _tab == _HistoryTab.appointments;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              Flexible(
                child: _HistTab(
                  label: 'Appointments',
                  selected: showAppts,
                  onTap: () => _selectTab(_HistoryTab.appointments),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: _HistTab(
                  label: 'Notes',
                  selected: !showAppts,
                  onTap: () => _selectTab(_HistoryTab.notes),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        if (showAppts)
          _ApptHistoryList(appts: widget.appts, selectedId: widget.selectedId)
        else
          _NoteHistoryList(notes: widget.notes),
      ],
    );
  }

  void _selectTab(_HistoryTab tab) {
    if (_tab == tab) return;
    setState(() => _tab = tab);
  }
}

class _ApptHistoryList extends StatefulWidget {
  const _ApptHistoryList({required this.appts, required this.selectedId});

  final ValueListenable<List<Appointment>> appts;
  final ValueListenable<int?> selectedId;

  @override
  State<_ApptHistoryList> createState() => _ApptHistoryListState();
}

class _ApptHistoryListState extends State<_ApptHistoryList> {
  late List<Appointment> _rows;
  var _meta = <String, ({String name, int minutes})>{};
  AppDatabase? _db;
  final _settingSubs = <StreamSubscription<String?>>[];
  String _settingSig = '';
  Timer? _metaTimer;
  int _metaGen = 0;

  @override
  void initState() {
    super.initState();
    _rows = widget.appts.value;
    widget.appts.addListener(_onRows);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _db = AppDatabaseProvider.of(context);
    _bindSettings();
    _scheduleMeta();
  }

  @override
  void dispose() {
    widget.appts.removeListener(_onRows);
    _metaTimer?.cancel();
    for (final sub in _settingSubs) {
      sub.cancel();
    }
    super.dispose();
  }

  void _onRows() {
    final rows = widget.appts.value;
    if (listEquals(_rows, rows)) return;
    setState(() => _rows = rows);
    _bindSettings();
    _scheduleMeta();
  }

  /// One narrow watch per name/duration key, shared by every visit card.
  void _bindSettings() {
    final db = _db;
    if (db == null) return;
    final keys = <String>{
      AppDatabase.syncBoundUidKey,
      AppDatabase.practitionerNameKey,
      AppDatabase.defaultAppointmentMinutesKey,
    };
    for (final row in _rows) {
      final uid = row.practitionerUid.trim();
      if (uid.isEmpty) continue;
      keys.add(AppDatabase.practitionerNameKeyFor(uid));
      keys.add(AppDatabase.defaultAppointmentMinutesKeyFor(uid));
    }
    final sig = (keys.toList()..sort()).join('\n');
    if (sig == _settingSig && _settingSubs.isNotEmpty) return;
    _settingSig = sig;
    for (final sub in _settingSubs) {
      sub.cancel();
    }
    _settingSubs
      ..clear()
      ..addAll([
        for (final key in keys)
          db.watchSetting(key).listen((_) => _scheduleMeta()),
      ]);
  }

  void _scheduleMeta() {
    _metaTimer?.cancel();
    final gen = ++_metaGen;
    _metaTimer = Timer(Duration.zero, () => _reloadMeta(gen));
  }

  Future<void> _reloadMeta(int gen) async {
    final db = _db;
    if (db == null || !mounted || gen != _metaGen) return;
    final uids = <String>{for (final row in _rows) row.practitionerUid.trim()};
    final next = <String, ({String name, int minutes})>{};
    for (final uid in uids) {
      final lookup = uid.isEmpty ? null : uid;
      final name = await db.getPractitionerName(uid: lookup) ?? '';
      final minutes = await db.getDefaultAppointmentMinutes(uid: lookup);
      next[uid] = (name: name, minutes: minutes);
    }
    if (!mounted || gen != _metaGen || mapEquals(_meta, next)) return;
    setState(() => _meta = next);
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'APPOINTMENT HISTORY',
          style: TextStyle(fontSize: 11, height: 1.5, color: c.inkMuted),
        ),
        const SizedBox(height: 12),
        if (_rows.isEmpty)
          Text(
            'No appointments yet for this client.',
            style: TextStyle(fontSize: 12, color: c.inkMuted),
          )
        else
          for (final appt in _rows) ...[
            _HistoryCard(
              key: ValueKey(appt.id),
              appointment: appt,
              selectedId: widget.selectedId,
              meta: _meta[appt.practitionerUid.trim()],
              onTap: () => widget.selectedId.value = appt.id,
            ),
            const SizedBox(height: 12),
          ],
        Text(
          'Appointment status is shown as recorded. No completed treatment is implied.',
          style: TextStyle(fontSize: 11, height: 1.5, color: c.inkMuted),
        ),
      ],
    );
  }
}

class _NoteHistoryList extends StatefulWidget {
  const _NoteHistoryList({required this.notes});

  final ValueListenable<List<Note>> notes;

  @override
  State<_NoteHistoryList> createState() => _NoteHistoryListState();
}

class _NoteHistoryListState extends State<_NoteHistoryList> {
  late List<Note> _notes;
  late List<String> _previews;

  @override
  void initState() {
    super.initState();
    _apply(widget.notes.value);
    widget.notes.addListener(_onNotes);
  }

  @override
  void dispose() {
    widget.notes.removeListener(_onNotes);
    super.dispose();
  }

  void _onNotes() {
    final notes = widget.notes.value;
    if (listEquals(_notes, notes)) return;
    setState(() => _apply(notes));
  }

  void _apply(List<Note> notes) {
    _notes = notes;
    _previews = [
      for (final note in notes)
        soapNotePreviewBody(
          subjective: note.subjective,
          objective: note.objective,
          assessment: note.assessment,
          plan: note.plan,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'SOAP NOTES',
          style: TextStyle(fontSize: 11, height: 1.5, color: c.inkMuted),
        ),
        const SizedBox(height: 12),
        if (_notes.isEmpty)
          Text(
            'No SOAP notes yet.',
            style: TextStyle(fontSize: 12, color: c.inkMuted),
          )
        else
          for (var i = 0; i < _notes.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _NoteHistoryCard(
                key: ValueKey(_notes[i].id),
                note: _notes[i],
                preview: _previews[i],
                onTap: () => openExistingNote(context, _notes[i].id),
              ),
            ),
      ],
    );
  }
}

class _HistTab extends StatelessWidget {
  const _HistTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return InkWell(
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? c.pink700 : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? c.pink700 : c.inkMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoryCard extends StatefulWidget {
  const _HistoryCard({
    super.key,
    required this.appointment,
    required this.selectedId,
    required this.meta,
    required this.onTap,
  });

  final Appointment appointment;
  final ValueListenable<int?> selectedId;
  final ({String name, int minutes})? meta;
  final VoidCallback onTap;

  @override
  State<_HistoryCard> createState() => _HistoryCardState();
}

class _HistoryCardState extends State<_HistoryCard> {
  late bool _selected;

  @override
  void initState() {
    super.initState();
    _selected = _isSelected;
    widget.selectedId.addListener(_onSelected);
  }

  @override
  void didUpdateWidget(_HistoryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedId != widget.selectedId) {
      oldWidget.selectedId.removeListener(_onSelected);
      widget.selectedId.addListener(_onSelected);
    }
    final next = _isSelected;
    if (next != _selected) _selected = next;
  }

  @override
  void dispose() {
    widget.selectedId.removeListener(_onSelected);
    super.dispose();
  }

  bool get _isSelected => widget.selectedId.value == widget.appointment.id;

  void _onSelected() {
    final next = _isSelected;
    if (next == _selected) return;
    setState(() => _selected = next);
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final meta = widget.meta;
    return Material(
      color: _selected ? c.pink50 : c.surface,
      borderRadius: BorderRadius.circular(PelviRadius.md),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(PelviRadius.md),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PelviRadius.md),
            border: Border.all(
              color: _selected ? c.pink700 : c.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      formatNoteDate(widget.appointment.startsAt),
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.5,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 16, color: c.inkMuted),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                formatApptHistoryMeta(
                  startsAt: widget.appointment.startsAt,
                  endsAt: widget.appointment.endsAt,
                  defaultMinutes: meta?.minutes ?? 60,
                  practitionerName: meta?.name ?? '',
                ),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: c.inkMuted,
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  _StatusPill(
                    label: appointmentStatusLabel(widget.appointment.status),
                  ),
                  if (_selected) ...[
                    const SizedBox(width: 10),
                    Text(
                      'Selected',
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.5,
                        color: c.pink700,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoteHistoryCard extends StatelessWidget {
  const _NoteHistoryCard({
    super.key,
    required this.note,
    required this.preview,
    required this.onTap,
  });

  final Note note;
  final String preview;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(PelviRadius.md),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(PelviRadius.md),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(PelviRadius.md),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                formatNoteDate(note.noteDate),
                style: TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                preview.isEmpty ? 'Nothing written yet' : preview,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: c.inkMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CopySoapButton extends StatefulWidget {
  const _CopySoapButton({required this.enabled, required this.text});

  final bool enabled;
  final String text;

  @override
  State<_CopySoapButton> createState() => _CopySoapButtonState();
}

class _CopySoapButtonState extends State<_CopySoapButton> {
  bool _copied = false;
  Timer? _revert;

  @override
  void dispose() {
    _revert?.cancel();
    super.dispose();
  }

  Future<void> _onCopy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    _revert?.cancel();
    setState(() => _copied = true);
    _revert = Timer(const Duration(milliseconds: 1800), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return OutlinedButton.icon(
      onPressed: widget.enabled ? _onCopy : null,
      style: OutlinedButton.styleFrom(
        backgroundColor: c.surface,
        foregroundColor: c.ink,
        side: BorderSide(color: c.border),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PelviRadius.sm),
        ),
      ),
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        transitionBuilder: (child, anim) => ScaleTransition(
          scale: anim,
          child: FadeTransition(opacity: anim, child: child),
        ),
        child: Icon(
          _copied ? Icons.check : Icons.copy_outlined,
          key: ValueKey(_copied),
          size: 16,
          color: _copied ? c.success : null,
        ),
      ),
      label: const Text(
        'Copy',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _VisitPane extends StatefulWidget {
  const _VisitPane({
    required this.clientId,
    required this.clientName,
    required this.appts,
    required this.notes,
    required this.selectedId,
  });

  final int clientId;
  final ValueListenable<String> clientName;
  final ValueListenable<List<Appointment>> appts;
  final ValueListenable<List<Note>> notes;
  final ValueListenable<int?> selectedId;

  @override
  State<_VisitPane> createState() => _VisitPaneState();
}

class _VisitPaneState extends State<_VisitPane> {
  @override
  void initState() {
    super.initState();
    widget.clientName.addListener(_onData);
    widget.appts.addListener(_onData);
    widget.notes.addListener(_onData);
    widget.selectedId.addListener(_onData);
  }

  @override
  void dispose() {
    widget.clientName.removeListener(_onData);
    widget.appts.removeListener(_onData);
    widget.notes.removeListener(_onData);
    widget.selectedId.removeListener(_onData);
    super.dispose();
  }

  void _onData() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.selectedId.value;
    Appointment? appointment;
    if (id != null) {
      for (final a in widget.appts.value) {
        if (a.id == id) {
          appointment = a;
          break;
        }
      }
    }
    Note? note;
    final selected = appointment;
    if (selected != null) {
      for (final n in widget.notes.value) {
        if (n.appointmentId == selected.id) {
          note = n;
          break;
        }
      }
    }
    final name = widget.clientName.value;
    VoidCallback? onCreateSoap;
    VoidCallback? onEditAppt;
    if (selected != null) {
      final appt = selected;
      onCreateSoap = () => openNoteForAppointment(
            context,
            appointmentId: appt.id,
            clientId: widget.clientId,
            noteDate: appt.startsAt,
          );
      onEditAppt = () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => WebEditAppointmentPage(
                appointment: appt,
                clientName: name,
              ),
            ),
          );
    }
    return _VisitDetailPanel(
      name: name,
      appointment: selected,
      note: note,
      onCreateSoap: onCreateSoap,
      onEditAppt: onEditAppt,
    );
  }
}

class _VisitDetailPanel extends StatelessWidget {
  const _VisitDetailPanel({
    required this.name,
    required this.appointment,
    required this.note,
    required this.onCreateSoap,
    required this.onEditAppt,
  });

  final String name;
  final Appointment? appointment;
  final Note? note;
  final VoidCallback? onCreateSoap;
  final VoidCallback? onEditAppt;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);

    if (appointment == null) {
      return _Panel(
        child: Text(
          'Select an appointment to review visit details and SOAP notes.',
          style: TextStyle(fontSize: 12, height: 1.5, color: c.inkMuted),
        ),
      );
    }

    final a = appointment!;
    final s = note?.subjective.trim() ?? '';
    final o = note?.objective.trim() ?? '';
    final asmt = note?.assessment.trim() ?? '';
    final p = note?.plan.trim() ?? '';
    final hasNote = note != null;
    final emptySoap = !hasNote ||
        (s.isEmpty && o.isEmpty && asmt.isEmpty && p.isEmpty);

    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Appointment and Notes',
                  style: TextStyle(
                    fontSize: 16,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
              _CopySoapButton(
                enabled: !emptySoap,
                text: formatSoapPlainText(
                  subjective: s,
                  objective: o,
                  assessment: asmt,
                  plan: p,
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            '$name · ${formatNoteDate(a.startsAt)} · ${formatApptTime(a.startsAt)}',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: c.inkMuted,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _StatusPill(
                label: '${appointmentStatusLabel(a.status)} visit',
              ),
              if (onEditAppt != null) ...[
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: onEditAppt,
                  style: OutlinedButton.styleFrom(
                    backgroundColor: c.surface,
                    foregroundColor: c.ink,
                    side: BorderSide(color: c.border),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(PelviRadius.sm),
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
            ],
          ),
          const SizedBox(height: 18),
          Divider(height: 1, color: c.border),
          const SizedBox(height: 18),
          Text(
            emptySoap
                ? 'No SOAP note is shown for this visit. Start with a blank note or select a published template.'
                : 'SOAP note for this visit.',
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: c.inkMuted,
            ),
          ),
          const SizedBox(height: 18),
          _SoapPreview(label: 'Subjective', body: s),
          _SoapPreview(label: 'Objective', body: o),
          _SoapPreview(label: 'Assessment', body: asmt),
          _SoapPreview(label: 'Plan', body: p),
          if (onCreateSoap != null) ...[
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              height: 38,
              child: FilledButton.tonalIcon(
                onPressed: onCreateSoap,
                icon: Icon(Icons.edit_note_outlined, size: 16, color: c.pink700),
                label: Text(
                  hasNote ? 'Open SOAP note' : 'Create SOAP note',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.pink700,
                  ),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: c.pink50,
                  foregroundColor: c.pink700,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(PelviRadius.sm),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'Review history alongside the selected visit without leaving the profile.',
            style: TextStyle(
              fontSize: 10,
              height: 1.5,
              color: c.inkMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _SoapPreview extends StatelessWidget {
  const _SoapPreview({required this.label, required this.body});

  final String label;
  final String body;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            body.isEmpty ? 'Not entered' : body,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: c.inkMuted,
            ),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          Divider(height: 1, color: c.border),
        ],
      ),
    );
  }
}

class _IdentityFields extends StatelessWidget {
  const _IdentityFields({required this.draft, required this.showRequired});

  final _ClientDraft draft;
  final bool showRequired;

  String? _required(TextEditingController controller) =>
      showRequired && controller.text.trim().isEmpty ? 'Required' : null;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final firstError = _required(draft.first);
    final lastError = _required(draft.last);
    final showError = firstError != null || lastError != null;
    // Same band as the read-only name + contact lines (the 64px avatar).
    final fields = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 30,
          child: Row(
            children: [
              Expanded(
                child: _CompactField(
                  controller: draft.first,
                  hint: 'First name',
                  danger: firstError != null,
                  capitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _CompactField(
                  controller: draft.last,
                  hint: 'Last name',
                  danger: lastError != null,
                  capitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                ),
              ),
            ],
          ),
        ),
        if (showError) ...[
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Required',
              style: TextStyle(fontSize: 11, height: 1.2, color: c.danger),
            ),
          ),
        ],
        const SizedBox(height: 4),
        SizedBox(
          height: 30,
          child: Row(
            children: [
              Expanded(
                child: PhoneField(
                  controller: draft.phone,
                  compact: true,
                  textInputAction: TextInputAction.next,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _CompactField(
                  controller: draft.email,
                  hint: 'Email',
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    if (showError) return fields;
    return SizedBox(height: 64, child: fields);
  }
}

class _CompactField extends StatefulWidget {
  const _CompactField({
    required this.controller,
    required this.hint,
    this.danger = false,
    this.keyboardType,
    this.capitalization = TextCapitalization.none,
    this.textInputAction,
  });

  final TextEditingController controller;
  final String hint;
  final bool danger;
  final TextInputType? keyboardType;
  final TextCapitalization capitalization;
  final TextInputAction? textInputAction;

  @override
  State<_CompactField> createState() => _CompactFieldState();
}

class _CompactFieldState extends State<_CompactField> {
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _focus = FocusNode()
      ..addListener(() {
        if (mounted) setState(() {});
      });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(PelviRadius.sm),
        border: Border.all(
          color: widget.danger
              ? c.danger
              : _focus.hasFocus
                  ? c.pink700
                  : c.border,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: TextField(
            controller: widget.controller,
            focusNode: _focus,
            keyboardType: widget.keyboardType,
            textCapitalization: widget.capitalization,
            textInputAction: widget.textInputAction,
            style: TextStyle(fontSize: 13, height: 1.2, color: c.ink),
            cursorColor: c.pink700,
            decoration: InputDecoration(
              isCollapsed: true,
              filled: false,
              // Outer DecoratedBox owns the border; kill theme OutlineInputBorders.
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              errorBorder: InputBorder.none,
              focusedErrorBorder: InputBorder.none,
              contentPadding: EdgeInsets.zero,
              hintText: widget.hint,
              hintStyle: TextStyle(
                fontSize: 13,
                height: 1.2,
                color: c.inkMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ProfileField extends StatelessWidget {
  const _ProfileField({
    required this.controller,
    this.label,
    this.hint,
    this.keyboardType,
    this.capitalization = TextCapitalization.none,
    this.textInputAction,
    this.minLines = 1,
    this.maxLines = 1,
  });

  final TextEditingController controller;
  final String? label;
  final String? hint;
  final TextInputType? keyboardType;
  final TextCapitalization capitalization;
  final TextInputAction? textInputAction;
  final int minLines;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      borderSide: BorderSide(color: c.border),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null) ...[
          Text(
            label!,
            style: TextStyle(
              fontSize: 10,
              height: 1.5,
              fontWeight: FontWeight.w600,
              color: c.inkMuted,
            ),
          ),
          const SizedBox(height: 6),
        ],
        TextField(
          controller: controller,
          keyboardType: keyboardType,
          textCapitalization: capitalization,
          textInputAction: textInputAction,
          minLines: minLines,
          maxLines: maxLines,
          style: TextStyle(fontSize: 13, height: 1.5, color: c.ink),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            hintStyle: TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted),
            filled: true,
            fillColor: c.surface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 8,
            ),
            border: border,
            enabledBorder: border,
            focusedBorder: border.copyWith(
              borderSide: BorderSide(color: c.pink700, width: 1.5),
            ),
          ),
        ),
      ],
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

bool _clientIsPinned(Client client, String? raw) {
  final remote = client.remoteId.trim();
  for (final token in AppDatabase.parsePinnedTokens(raw)) {
    if (int.tryParse(token) == client.id) return true;
    if (remote.isNotEmpty && token == remote) return true;
  }
  return false;
}

Appointment? _upcomingAppointment(List<Appointment> appts) {
  final now = DateTime.now();
  Appointment? best;
  for (final a in appts) {
    if (a.status == AppointmentStatus.cancelled) continue;
    if (a.startsAt.isBefore(now)) continue;
    if (best == null || a.startsAt.isBefore(best.startsAt)) best = a;
  }
  return best;
}

/// Pin icon. Watches the pin setting row, not every client.
class _PinMark extends StatefulWidget {
  const _PinMark({required this.client});

  final Client client;

  @override
  State<_PinMark> createState() => _PinMarkState();
}

class _PinMarkState extends State<_PinMark> {
  StreamSubscription<String?>? _sub;
  String? _raw;
  bool _pinned = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sub ??= AppDatabaseProvider.of(context)
        .watchSetting(AppDatabase.pinnedClientIdsKey)
        .listen((raw) {
      _raw = raw;
      _apply();
    });
  }

  @override
  void didUpdateWidget(_PinMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.client.id != widget.client.id ||
        oldWidget.client.remoteId != widget.client.remoteId) {
      _apply();
    }
  }

  void _apply() {
    final next = _clientIsPinned(widget.client, _raw);
    if (!mounted || next == _pinned) return;
    setState(() => _pinned = next);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_pinned) return const SizedBox.shrink();
    final c = PelviColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(width: 10),
        Icon(Icons.push_pin, size: 15, color: c.purple700),
      ],
    );
  }
}

/// Next-appointment text. Its appointment watch does not rebuild the profile.
class _NextAppointmentLine extends StatefulWidget {
  const _NextAppointmentLine({required this.clientId});

  final int clientId;

  @override
  State<_NextAppointmentLine> createState() => _NextAppointmentLineState();
}

class _NextAppointmentLineState extends State<_NextAppointmentLine> {
  StreamSubscription<List<Appointment>>? _sub;
  List<Appointment> _rows = const [];
  int? _boundId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(_NextAppointmentLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clientId != widget.clientId) _bind();
  }

  void _bind() {
    if (_sub != null && _boundId == widget.clientId) return;
    _boundId = widget.clientId;
    _sub?.cancel();
    _rows = const [];
    _sub = AppDatabaseProvider.of(context)
        .watchAppointmentsForClient(widget.clientId)
        .listen((rows) {
      if (!mounted || listEquals(_rows, rows)) return;
      setState(() => _rows = rows);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final next = _upcomingAppointment(_rows);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'NEXT APPOINTMENT',
          style: TextStyle(fontSize: 10, height: 1.5, color: c.inkMuted),
        ),
        const SizedBox(height: 5),
        Text(
          next == null
              ? 'None scheduled'
              : '${formatNoteDate(next.startsAt)} · ${formatApptTime(next.startsAt)}',
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            fontWeight: FontWeight.w500,
            color: c.ink,
          ),
        ),
        if (next != null) ...[
          const SizedBox(height: 5),
          _StatusPill(label: appointmentStatusLabel(next.status)),
        ],
      ],
    );
  }
}

class _RecallMuteSwitch extends StatefulWidget {
  const _RecallMuteSwitch({required this.clientId});

  final int clientId;

  @override
  State<_RecallMuteSwitch> createState() => _RecallMuteSwitchState();
}

class _RecallMuteSwitchState extends State<_RecallMuteSwitch> {
  StreamSubscription<bool>? _sub;
  bool _muted = false;
  int? _boundId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind();
  }

  @override
  void didUpdateWidget(_RecallMuteSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clientId != widget.clientId) _bind();
  }

  void _bind() {
    if (_sub != null && _boundId == widget.clientId) return;
    _boundId = widget.clientId;
    _sub?.cancel();
    _sub = AppDatabaseProvider.of(context)
        .watchRecallMuted(widget.clientId)
        .listen((muted) {
      if (!mounted || muted == _muted) return;
      setState(() => _muted = muted);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Mute recalls',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  fontWeight: FontWeight.w500,
                  color: c.ink,
                ),
              ),
            ),
            Switch.adaptive(
              value: _muted,
              onChanged: (v) => AppDatabaseProvider.of(context)
                  .setRecallMuted(widget.clientId, v),
            ),
          ],
        ),
        Text(
          _muted
              ? 'Hidden from Due and Notifications'
              : 'Show in Due when inactive',
          style: TextStyle(fontSize: 11, height: 1.5, color: c.inkMuted),
        ),
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: c.pink50,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          height: 1.5,
          fontWeight: FontWeight.w500,
          color: c.pink700,
        ),
      ),
    );
  }
}
