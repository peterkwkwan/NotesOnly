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

/// Figma matrix chrome (249:45) — not yet in [PelviColors].
const _matrixMuted = Color(0xFF6D626A);
const _matrixAction = Color(0xFFA54D70);
const _matrixFieldBorder = Color(0xFFE6DADD);
const _matrixHeaderWash = Color(0xFFFCF9F8);
const _matrixOverrideFill = Color(0xFFFCF3F7);
const _matrixOverrideBorder = Color(0xFFEBD6E1);
const _labelCol = 212.0;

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
    final currency = widget.initial.currency;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Visit reasons & appointment pricing',
                    style: TextStyle(
                      fontSize: 22,
                      height: 30 / 22,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Set clinic rates by appointment length and override them for individual practitioners.',
                    style: TextStyle(
                      fontSize: 13,
                      height: 20 / 13,
                      color: _matrixMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 20),
            _AddReasonButton(onPressed: _add),
          ],
        ),
        const SizedBox(height: 18),
        for (var i = 0; i < _drafts.length; i++) ...[
          if (i > 0) const SizedBox(height: 16),
          _ReasonMatrix(
            draft: _drafts[i],
            bookable: _bookable,
            currency: currency,
            onRemove: () => _remove(i),
          ),
        ],
        if (_drafts.isNotEmpty) const SizedBox(height: 18),
        DecoratedBox(
          decoration: BoxDecoration(
            color: _matrixHeaderWash,
            border: Border.all(color: c.border),
            borderRadius: BorderRadius.circular(PelviRadius.sm),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  'Pricing rules',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Leave a clinic rate blank for no price. Leave an override blank to use the clinic rate. Enter 0 for a free appointment.',
                    style: TextStyle(
                      fontSize: 12,
                      height: 18 / 12,
                      color: _matrixMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AddReasonButton extends StatelessWidget {
  const _AddReasonButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(PelviRadius.sm),
        child: Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            border: Border.all(color: _matrixFieldBorder),
            borderRadius: BorderRadius.circular(PelviRadius.sm),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '+',
                style: TextStyle(
                  fontSize: 17,
                  height: 20 / 17,
                  fontWeight: FontWeight.w500,
                  color: _matrixAction,
                ),
              ),
              SizedBox(width: 7),
              Text(
                'Add visit reason',
                style: TextStyle(
                  fontSize: 12,
                  height: 18 / 12,
                  fontWeight: FontWeight.w600,
                  color: _matrixAction,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReasonMatrix extends StatefulWidget {
  const _ReasonMatrix({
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
  State<_ReasonMatrix> createState() => _ReasonMatrixState();
}

class _ReasonMatrixState extends State<_ReasonMatrix> {
  late bool _renaming;
  late final FocusNode _nameFocus;

  @override
  void initState() {
    super.initState();
    _renaming = widget.draft.name.text.trim().isEmpty;
    _nameFocus = FocusNode();
  }

  @override
  void dispose() {
    _nameFocus.dispose();
    super.dispose();
  }

  void _startRename() {
    setState(() => _renaming = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _nameFocus.requestFocus();
      widget.draft.name.selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.draft.name.text.length,
      );
    });
  }

  void _stopRename() {
    setState(() => _renaming = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final draft = widget.draft;
    final name = draft.name.text.trim().isEmpty
        ? 'Untitled visit reason'
        : draft.name.text.trim();

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border.all(color: c.border),
        borderRadius: BorderRadius.circular(PelviRadius.button),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(PelviRadius.button),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: _renaming
                          ? TextField(
                              controller: draft.name,
                              focusNode: _nameFocus,
                              style: TextStyle(
                                fontSize: 16,
                                height: 24 / 16,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                              decoration: const InputDecoration(
                                isDense: true,
                                hintText: 'Visit reason name',
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                              ),
                              onSubmitted: (_) => _stopRename(),
                              onEditingComplete: _stopRename,
                            )
                          : Text(
                              name,
                              style: TextStyle(
                                fontSize: 16,
                                height: 24 / 16,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                    ),
                    const SizedBox(width: 14),
                    _TextAction(
                      label: _renaming ? 'Done' : 'Rename',
                      color: _matrixAction,
                      onPressed: _renaming ? _stopRename : _startRename,
                    ),
                    _TextAction(
                      label: 'Remove',
                      color: _matrixMuted,
                      onPressed: widget.onRemove,
                    ),
                  ],
                ),
              ),
            ),
            LayoutBuilder(
              builder: (context, constraints) {
                final maxW = constraints.maxWidth;
                final tableWidth =
                    !maxW.isFinite || maxW < 720 ? 720.0 : maxW;
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: tableWidth,
                    child: Column(
                      children: [
                        _DurationHeader(currency: widget.currency),
                        _MatrixRow(
                          height: 58,
                          label: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                'Clinic rate',
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 20 / 13,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                              Text(
                                'Default for practitioners',
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 16 / 11,
                                  color: _matrixMuted,
                                ),
                              ),
                            ],
                          ),
                          cells: [
                            for (final minutes
                                in AppDatabase.appointmentDurationChoices)
                              _AmountCell(
                                controller: draft.prices[minutes]!,
                                emptyHint: 'No price',
                                overrideStyle: false,
                              ),
                          ],
                        ),
                        if (widget.bookable.isNotEmpty) ...[
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: _matrixHeaderWash,
                              border: Border(
                                bottom: BorderSide(color: c.border),
                              ),
                            ),
                            child: const SizedBox(
                              height: 30,
                              width: double.infinity,
                              child: Padding(
                                padding: EdgeInsets.symmetric(horizontal: 20),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(
                                    'Practitioner overrides',
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 18 / 12,
                                      fontWeight: FontWeight.w600,
                                      color: _matrixMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          for (var m = 0; m < widget.bookable.length; m++) ...[
                            _MatrixRow(
                              height: 46,
                              showBottomBorder: m < widget.bookable.length - 1,
                              label: Text(
                                memberLabel(widget.bookable[m]),
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 20 / 13,
                                  fontWeight: FontWeight.w500,
                                  color: c.ink,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              cells: [
                                for (final minutes
                                    in AppDatabase.appointmentDurationChoices)
                                  _AmountCell(
                                    controller: draft
                                        .overrides[widget.bookable[m].uid]![
                                            minutes]!,
                                    emptyHint: 'Use clinic rate',
                                    overrideStyle: true,
                                  ),
                              ],
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DurationHeader extends StatelessWidget {
  const _DurationHeader({required this.currency});

  final String currency;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final durations = AppDatabase.appointmentDurationChoices;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _matrixHeaderWash,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: SizedBox(
        height: 36,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              SizedBox(
                width: _labelCol,
                child: Row(
                  children: [
                    Text(
                      'Rate',
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        fontWeight: FontWeight.w600,
                        color: _matrixMuted,
                      ),
                    ),
                    Text(
                      ' · ',
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        color: _matrixMuted,
                      ),
                    ),
                    Text(
                      currency,
                      style: TextStyle(
                        fontSize: 11,
                        height: 17 / 11,
                        fontWeight: FontWeight.w600,
                        color: _matrixMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              for (var i = 0; i < durations.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      '${durations[i]} min',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 12,
                        height: 18 / 12,
                        fontWeight: FontWeight.w600,
                        color: _matrixMuted,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _MatrixRow extends StatelessWidget {
  const _MatrixRow({
    required this.height,
    required this.label,
    required this.cells,
    this.showBottomBorder = false,
  });

  final double height;
  final Widget label;
  final List<Widget> cells;
  final bool showBottomBorder;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: showBottomBorder
            ? Border(bottom: BorderSide(color: c.border))
            : null,
      ),
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            children: [
              SizedBox(width: _labelCol, child: label),
              const SizedBox(width: 10),
              for (var i = 0; i < cells.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: cells[i]),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Figma `249:262`: h 32, r 6, border 1 `#e6dadd`, px 10, text 13/18 medium right.
class _AmountCell extends StatelessWidget {
  const _AmountCell({
    required this.controller,
    required this.emptyHint,
    required this.overrideStyle,
  });

  final TextEditingController controller;
  final String emptyHint;
  final bool overrideStyle;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final filled = controller.text.trim().isNotEmpty;
        final tintOverride = overrideStyle && filled;
        return SizedBox(
          height: 32,
          child: TextField(
            controller: controller,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textAlign: TextAlign.right,
            style: TextStyle(
              fontSize: 13,
              height: 18 / 13,
              fontWeight: FontWeight.w500,
              color: tintOverride ? _matrixAction : PelviColors.of(context).ink,
            ),
            decoration: InputDecoration(
              isDense: true,
              // Avoid Material’s extra vertical inset that clipped inside 32px.
              isCollapsed: true,
              hintText: emptyHint,
              hintStyle: const TextStyle(
                fontSize: 11,
                height: 18 / 11,
                fontWeight: FontWeight.w400,
                color: _matrixMuted,
              ),
              filled: true,
              fillColor: tintOverride ? _matrixOverrideFill : Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 6,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(
                  color: tintOverride
                      ? _matrixOverrideBorder
                      : _matrixFieldBorder,
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(
                  color: tintOverride
                      ? _matrixOverrideBorder
                      : _matrixFieldBorder,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(6),
                borderSide: BorderSide(
                  color: tintOverride ? _matrixAction : PelviColors.pink700,
                  width: 1.5,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TextAction extends StatelessWidget {
  const _TextAction({
    required this.label,
    required this.color,
    required this.onPressed,
  });

  final String label;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      child: SizedBox(
        height: 32,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                height: 18 / 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ),
        ),
      ),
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
