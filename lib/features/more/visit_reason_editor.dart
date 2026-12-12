import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../data/org.dart';
import '../../data/org_directory.dart';
import '../../data/remote_id.dart';
import '../../data/visit_reason_prices.dart';
import '../../theme/theme.dart';
import '../../widgets/show_snack.dart';

const visitReasonEditorHelp =
    'Blank leaves that length with no price. A practitioner amount replaces the clinic price for that person and that length. 0 is free.';

/// Price ladder for one clinic. [initial] is read only when this state is created.
class VisitReasonEditor extends StatefulWidget {
  const VisitReasonEditor({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final VisitReasonCatalog initial;
  final ValueChanged<VisitReasonCatalog> onChanged;

  @override
  State<VisitReasonEditor> createState() => _VisitReasonEditorState();
}

class _VisitReasonEditorState extends State<VisitReasonEditor> {
  late List<_ReasonDraft> _drafts;
  List<OrgMember> _bookable = const [];
  bool _mute = false;

  @override
  void initState() {
    super.initState();
    _drafts = [
      for (final row in widget.initial.reasons) _ReasonDraft.from(row),
    ];
    for (final draft in _drafts) {
      _attach(draft);
    }
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_loadMembers()),
    );
  }

  @override
  void dispose() {
    for (final draft in _drafts) {
      draft.dispose();
    }
    super.dispose();
  }

  Future<void> _loadMembers() async {
    final db = AppDatabaseProvider.of(context);
    final orgId = await db.getSetting(AppDatabase.activeOrgIdKey);
    if (!mounted) return;
    if (orgId == null || orgId.isEmpty) return;
    try {
      final members = await OrgDirectory().listMembers(orgId);
      if (!mounted) return;
      setState(() {
        _bookable = [
          for (final member in members)
            if (isBookablePractitioner(member)) member,
        ];
        // shortcut: overrides for a member who is no longer bookable stay in the JSON and are not shown, upgrade if admins must clear those cells
        for (final draft in _drafts) {
          for (final member in _bookable) {
            final fields = draft.ensureMember(member.uid);
            if (fields == null) continue;
            for (final field in fields.values) {
              _listen(field);
            }
          }
        }
      });
    } catch (_) {
      // Clinic prices still edit. Overrides already on the draft stay put.
    }
  }

  void _attach(_ReasonDraft draft) {
    _listen(draft.name);
    for (final field in draft.prices.values) {
      _listen(field);
    }
    for (final fields in draft.overrides.values) {
      for (final field in fields.values) {
        _listen(field);
      }
    }
  }

  void _listen(TextEditingController controller) {
    controller.addListener(_emit);
  }

  void _emit() {
    if (_mute || !mounted) return;
    widget.onChanged(_catalog());
  }

  VisitReasonCatalog _catalog() {
    return VisitReasonCatalog(
      currency: widget.initial.currency,
      reasons: [for (final draft in _drafts) draft.toTemplate()],
    );
  }

  void _add() {
    final draft = _ReasonDraft.empty();
    for (final member in _bookable) {
      draft.ensureMember(member.uid);
    }
    _attach(draft);
    setState(() => _drafts.add(draft));
    _emit();
  }

  void _remove(int index) {
    final draft = _drafts.removeAt(index);
    setState(() {});
    _emit();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mute = true;
      draft.dispose();
      _mute = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          visitReasonEditorHelp,
          style: TextStyle(fontSize: 12, height: 1.45, color: c.inkMuted),
        ),
        const SizedBox(height: 12),
        for (var i = 0; i < _drafts.length; i++) ...[
          _ReasonCard(
            draft: _drafts[i],
            bookable: _bookable,
            currency: widget.initial.currency,
            onRemove: () => _remove(i),
          ),
          const SizedBox(height: 12),
        ],
        TextButton.icon(
          onPressed: _add,
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Add visit reason'),
        ),
      ],
    );
  }
}

class _ReasonCard extends StatelessWidget {
  const _ReasonCard({
    required this.draft,
    required this.bookable,
    required this.currency,
    required this.onRemove,
  });

  final _ReasonDraft draft;
  final List<OrgMember> bookable;
  final String currency;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(PelviRadius.sm),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: draft.name,
                    decoration: const InputDecoration(
                      labelText: 'Name',
                      isDense: true,
                    ),
                  ),
                ),
                TextButton(onPressed: onRemove, child: const Text('Remove')),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Clinic price',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            const SizedBox(height: 6),
            _AmountWrap(fields: draft.prices, currency: currency),
            if (bookable.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'Practitioner price',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              for (final member in bookable) ...[
                const SizedBox(height: 8),
                Text(
                  memberLabel(member),
                  style: TextStyle(fontSize: 12, color: c.inkMuted),
                ),
                const SizedBox(height: 4),
                _AmountWrap(
                  fields:
                      draft.overrides[member.uid] ??
                      const <int, TextEditingController>{},
                  currency: currency,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _AmountWrap extends StatelessWidget {
  const _AmountWrap({required this.fields, required this.currency});

  final Map<int, TextEditingController> fields;
  final String currency;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final minutes in AppDatabase.appointmentDurationChoices)
          if (fields[minutes] != null)
            SizedBox(
              width: 184,
              child: TextField(
                controller: fields[minutes],
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: '$minutes min',
                  isDense: true,
                  suffixText: currency,
                ),
              ),
            ),
      ],
    );
  }
}

class _ReasonDraft {
  _ReasonDraft({
    required this.id,
    required this.name,
    required this.prices,
    required this.overrides,
  });

  factory _ReasonDraft.from(VisitReasonTemplate row) {
    return _ReasonDraft(
      id: row.id,
      name: TextEditingController(text: row.name),
      prices: _fields(row.prices),
      overrides: {
        for (final entry in row.overrides.entries)
          entry.key: _fields(entry.value),
      },
    );
  }

  factory _ReasonDraft.empty() {
    return _ReasonDraft(
      id: newRemoteId(),
      name: TextEditingController(),
      prices: _fields(const {}),
      overrides: {},
    );
  }

  final String id;
  final TextEditingController name;
  final Map<int, TextEditingController> prices;
  final Map<String, Map<int, TextEditingController>> overrides;

  static Map<int, TextEditingController> _fields(Map<int, int> amounts) {
    return {
      for (final minutes in AppDatabase.appointmentDurationChoices)
        minutes: TextEditingController(
          text: amounts.containsKey(minutes) ? '${amounts[minutes]}' : '',
        ),
    };
  }

  /// New controllers when [uid] was not on this draft yet.
  Map<int, TextEditingController>? ensureMember(String uid) {
    if (overrides.containsKey(uid)) return null;
    final fields = _fields(const {});
    overrides[uid] = fields;
    return fields;
  }

  VisitReasonTemplate toTemplate() {
    return VisitReasonTemplate(
      id: id,
      name: name.text,
      prices: _read(prices),
      overrides: {
        for (final entry in overrides.entries)
          if (_read(entry.value).isNotEmpty) entry.key: _read(entry.value),
      },
    );
  }

  void dispose() {
    name.dispose();
    for (final field in prices.values) {
      field.dispose();
    }
    for (final fields in overrides.values) {
      for (final field in fields.values) {
        field.dispose();
      }
    }
  }
}

Map<int, int> _read(Map<int, TextEditingController> fields) {
  final out = <int, int>{};
  for (final entry in fields.entries) {
    final text = entry.value.text.trim();
    if (text.isEmpty) continue;
    final amount = int.tryParse(text);
    if (amount == null || amount < 0) continue;
    out[entry.key] = amount;
  }
  return out;
}

/// Mobile editor. Desktop uses [VisitReasonEditor] inside Practice settings.
class VisitReasonSettingsPage extends StatefulWidget {
  const VisitReasonSettingsPage({super.key});

  @override
  State<VisitReasonSettingsPage> createState() =>
      _VisitReasonSettingsPageState();
}

class _VisitReasonSettingsPageState extends State<VisitReasonSettingsPage> {
  VisitReasonCatalog _draft = const VisitReasonCatalog();
  bool _ready = false;
  bool _allowed = false;
  bool _dirty = false;
  bool _saving = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  Future<void> _load() async {
    final db = AppDatabaseProvider.of(context);
    final roles = parseOrgRoles(
      await db.getSetting(AppDatabase.activeOrgRolesKey),
    );
    if (!mounted) return;
    if (!canManagePracticeSettings(roles)) {
      showPelviSnackBar(
        context,
        'Only an owner or admin can edit visit reasons',
      );
      Navigator.of(context).pop();
      return;
    }
    final catalog = parseVisitReasonCatalog(
      await db.getSetting(AppDatabase.visitReasonTemplatesKey),
    );
    if (!mounted) return;
    setState(() {
      _draft = catalog;
      _allowed = true;
      _ready = true;
      _revision++;
    });
  }

  Future<void> _save() async {
    final err = visitReasonCatalogError(_draft);
    if (err != null) {
      showPelviSnackBar(context, err);
      return;
    }
    setState(() => _saving = true);
    final db = AppDatabaseProvider.of(context);
    await setVisitReasonTemplates(db, _draft);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Appointment Pricing'),
        actions: [
          TextButton(
            onPressed: !_ready || !_dirty || _saving ? null : _save,
            child: const Text('Save'),
          ),
        ],
      ),
      body: !_ready || !_allowed
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(PelviSpace.page),
              children: [
                VisitReasonEditor(
                  key: ValueKey(_revision),
                  initial: _draft,
                  onChanged: (catalog) {
                    _draft = catalog;
                    if (!_dirty) setState(() => _dirty = true);
                  },
                ),
              ],
            ),
    );
  }
}
