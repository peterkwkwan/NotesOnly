import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../data/apricot_link_snack.dart';
import '../../data/database.dart';
import '../../data/database_provider.dart';
import '../../theme/theme.dart';
import '../../widgets/picker_sheet.dart';
import '../../widgets/show_snack.dart';
import '../clients/client_format.dart';
import '../clients/client_profile_screen.dart';
import '../shell/desktop_chrome.dart';
import 'dictation_apply_sheet.dart';
import 'note_format.dart';
import '../templates/template_body.dart';
import '../templates/template_fields.dart';
import 'soap_dictation.dart';
import 'soap_templates.dart';
import 'soap_typed_fields.dart';

/// Figma `NotesOnly · SOAP note workspace` page body (shell supplies chrome).
class WebSoapNoteWorkspace extends StatefulWidget {
  const WebSoapNoteWorkspace({
    super.key,
    required this.noteId,
    required this.onBreadcrumb,
  });

  final int noteId;
  final ValueChanged<String?> onBreadcrumb;

  @override
  State<WebSoapNoteWorkspace> createState() => _WebSoapNoteWorkspaceState();
}

class _WebSoapNoteWorkspaceState extends State<WebSoapNoteWorkspace> {
  final _subjective = TextEditingController();
  final _objective = TextEditingController();
  final _assessment = TextEditingController();
  final _plan = TextEditingController();
  final _subjectiveFocus = FocusNode();
  final _objectiveFocus = FocusNode();
  final _assessmentFocus = FocusNode();
  final _planFocus = FocusNode();

  final SpeechToText _speech = SpeechToText();
  bool _speechReady = false;
  bool _listening = false;
  bool _finishingDictation = false;
  final _liveWords = ValueNotifier('');
  SoapSection _activeSection = SoapSection.subjective;
  SoapSection _lastSection = SoapSection.subjective;

  Note? _note;
  Client? _client;
  Appointment? _appointment;
  String? _practitioner;
  bool _loading = true;
  // Buttons and "n of 4" listen here. A page setState per keystroke relayouts
  // the visit column, all four fields, and restarts the revision watch.
  final _chrome = ValueNotifier(0);
  final _saving = ValueNotifier(false);
  late final Listenable _headerChrome = Listenable.merge([_chrome, _saving]);
  bool _hydrated = false;
  Timer? _saveDebounce;
  SoapTemplate _template = soapTemplateBlank;
  List<TemplateField> _typedFields = [];
  Map<String, String> _answers = {};
  String _baselineSubjective = '';
  String _baselineObjective = '';
  String _baselineAssessment = '';
  String _baselinePlan = '';
  String _baselineAddendum = '';

  bool get _usesTypedFields => _typedFields.isNotEmpty;

  String get _addendumPayload => _usesTypedFields
      ? encodeFieldAnswersEnvelope(fields: _typedFields, answers: _answers)
      : '';

  @override
  void initState() {
    super.initState();
    for (final n in [
      _subjectiveFocus,
      _objectiveFocus,
      _assessmentFocus,
      _planFocus,
    ]) {
      n.addListener(_onFocusChange);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void didUpdateWidget(WebSoapNoteWorkspace old) {
    super.didUpdateWidget(old);
    if (old.noteId != widget.noteId) {
      _hydrated = false;
      _loading = true;
      _template = soapTemplateBlank;
      _typedFields = [];
      _answers = {};
      _load();
    }
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    if (_speechReady) unawaited(_speech.cancel());
    for (final n in [
      _subjectiveFocus,
      _objectiveFocus,
      _assessmentFocus,
      _planFocus,
    ]) {
      n.removeListener(_onFocusChange);
      n.dispose();
    }
    _subjective.dispose();
    _objective.dispose();
    _assessment.dispose();
    _plan.dispose();
    _chrome.dispose();
    _saving.dispose();
    _liveWords.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    final next = _sectionFromFocus();
    if (next != null && next != _activeSection) {
      setState(() => _activeSection = next);
    }
  }

  SoapSection? _sectionFromFocus() {
    if (_subjectiveFocus.hasFocus) return SoapSection.subjective;
    if (_objectiveFocus.hasFocus) return SoapSection.objective;
    if (_assessmentFocus.hasFocus) return SoapSection.assessment;
    if (_planFocus.hasFocus) return SoapSection.plan;
    return null;
  }

  FocusNode _focusFor(SoapSection s) => switch (s) {
        SoapSection.subjective => _subjectiveFocus,
        SoapSection.objective => _objectiveFocus,
        SoapSection.assessment => _assessmentFocus,
        SoapSection.plan => _planFocus,
      };

  TextEditingController _controllerFor(SoapSection section) => switch (section) {
        SoapSection.subjective => _subjective,
        SoapSection.objective => _objective,
        SoapSection.assessment => _assessment,
        SoapSection.plan => _plan,
      };

  Future<void> _load() async {
    final db = AppDatabaseProvider.of(context);
    final note = await db.getNote(widget.noteId);
    if (note == null) {
      if (mounted) {
        setState(() => _loading = false);
        widget.onBreadcrumb(null);
      }
      return;
    }
    final client = await db.getClient(note.clientId);
    final appt = note.appointmentId == null
        ? null
        : await db.getAppointment(note.appointmentId!);
    // Appointment owner, not the signed-in viewer (same as history / calendar).
    final apptUid = appt?.practitionerUid.trim() ?? '';
    final noteUid = note.practitionerUid.trim();
    final practUid = apptUid.isNotEmpty ? apptUid : noteUid;
    final name = await db.watchPractitionerName(
      uid: practUid.isEmpty ? null : practUid,
    ).first;
    if (!mounted) return;
    final crumbClient = client == null ? 'Note' : clientDisplayName(client);
    final when = appt?.startsAt ?? note.noteDate;
    widget.onBreadcrumb(
      'Clients / $crumbClient / ${formatNoteDate(when)}',
    );
    setState(() {
      _note = note;
      _client = client;
      _appointment = appt;
      _practitioner = name;
      if (!_hydrated) {
        _subjective.text = note.subjective;
        _objective.text = note.objective;
        _assessment.text = note.assessment;
        _plan.text = note.plan;
        _hydrateTypedFromAddendum(note.addendum);
        _captureSoapBaseline();
        _hydrated = true;
      }
      _loading = false;
    });
  }

  void _hydrateTypedFromAddendum(String addendum) {
    final envelope = tryDecodeFieldAnswersEnvelope(addendum);
    if (envelope == null) {
      _typedFields = [];
      _answers = {};
      return;
    }
    _typedFields = envelope.fields;
    _answers = Map<String, String>.from(envelope.answers);
  }

  void _assignSoap(TextEditingController controller, String next) {
    if (controller.text != next) controller.text = next;
  }

  void _syncSoapTextFromAnswers() {
    final text = soapTextFromAnswers(_typedFields, _answers);
    _assignSoap(_subjective, text.subjective);
    _assignSoap(_objective, text.objective);
    _assignSoap(_assessment, text.assessment);
    _assignSoap(_plan, text.plan);
  }

  void _applyTypedFields(
    List<TemplateField> fields, [
    Map<String, String>? answers,
  ]) {
    _typedFields = [
      for (final f in fields)
        TemplateField(
          id: f.id,
          section: f.section,
          label: f.label,
          helpText: f.helpText,
          placeholder: f.placeholder,
          required: f.required,
        ),
    ];
    _answers = answers ?? {for (final f in _typedFields) f.id: ''};
    _syncSoapTextFromAnswers();
  }

  void _clearTypedFields() {
    _typedFields = [];
    _answers = {};
  }

  void _onTypedAnswer(String fieldId, String value) {
    _answers[fieldId] = value;
    _syncSoapTextFromAnswers();
    _chrome.value++;
    _scheduleSave();
  }

  /// Free-text fields already show the keystroke. Chrome listens to [_chrome].
  void _onSoapEdited(String _) {
    _chrome.value++;
    _scheduleSave();
  }

  void _captureSoapBaseline() {
    _baselineSubjective = _subjective.text;
    _baselineObjective = _objective.text;
    _baselineAssessment = _assessment.text;
    _baselinePlan = _plan.text;
    _baselineAddendum = _addendumPayload;
  }

  bool get _isDirty =>
      _subjective.text != _baselineSubjective ||
      _objective.text != _baselineObjective ||
      _assessment.text != _baselineAssessment ||
      _plan.text != _baselinePlan ||
      _addendumPayload != _baselineAddendum;

  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 400), _autosave);
  }

  Future<void> _refreshNoteRow({bool rebuild = true}) async {
    final id = _note?.id;
    if (id == null || !mounted) return;
    final fresh = await AppDatabaseProvider.of(context).getNote(id);
    if (!mounted || fresh == null) return;
    // Autosave of a published note flips it back to draft; the chip must follow.
    final statusChanged = _note?.status != fresh.status;
    _note = fresh;
    if (rebuild || statusChanged) setState(() {});
  }

  /// Silent debounce — updates live body only (no revision).
  Future<void> _autosave() async {
    final note = _note;
    if (note == null) return;
    _saving.value = true;
    final db = AppDatabaseProvider.of(context);
    await db.updateNoteSoap(
      id: note.id,
      subjective: _subjective.text,
      objective: _objective.text,
      assessment: _assessment.text,
      plan: _plan.text,
      addendum: _addendumPayload,
    );
    if (!mounted) return;
    await _refreshNoteRow(rebuild: false);
    if (!mounted) return;
    _saving.value = false;
  }

  Future<void> _saveDraft() async {
    final note = _note;
    if (note == null) return;
    _saveDebounce?.cancel();
    _saving.value = true;
    final db = AppDatabaseProvider.of(context);
    await db.saveDraftWithRevision(
      id: note.id,
      subjective: _subjective.text,
      objective: _objective.text,
      assessment: _assessment.text,
      plan: _plan.text,
      addendum: _addendumPayload,
    );
    if (!mounted) return;
    await _refreshNoteRow(rebuild: false);
    if (!mounted) return;
    _captureSoapBaseline();
    _saving.value = false;
    showPelviSnackBar(context, 'Draft saved.');
  }

  bool get _saveDraftDisabled => _saving.value || !_isDirty;

  bool get _publishDisabled {
    final note = _note;
    if (note == null || !_soapFieldsNonEmpty) return true;
    if (note.status != NoteStatus.published) return false;
    return note.subjective == _subjective.text &&
        note.objective == _objective.text &&
        note.assessment == _assessment.text &&
        note.plan == _plan.text;
  }

  Future<void> _publish() async {
    final note = _note;
    if (note == null) return;
    _saveDebounce?.cancel();
    _saving.value = true;
    final db = AppDatabaseProvider.of(context);
    final result = await db.publishNote(
      id: note.id,
      subjective: _subjective.text,
      objective: _objective.text,
      assessment: _assessment.text,
      plan: _plan.text,
      addendum: _addendumPayload,
    );
    if (!mounted) return;
    await _refreshNoteRow(rebuild: false);
    if (!mounted) return;
    if (result == PublishNoteResult.published) {
      _captureSoapBaseline();
    }
    _saving.value = false;
    setState(() {});
    switch (result) {
      case PublishNoteResult.published:
        watchApricotAfterNotePublish(db, note.id);
        showPelviSnackBar(context, 'Published.');
      case PublishNoteResult.noop:
        showPelviSnackBar(context, 'Already published — no changes.');
      case PublishNoteResult.empty:
        showPelviSnackBar(context, 'Add clinical text before publishing.');
      case PublishNoteResult.missing:
        showPelviSnackBar(context, 'Note not found.');
    }
  }

  Future<void> _confirmRestoreRevision(NoteRevision rev) async {
    final when = formatRevisionDateTime(rev.createdAt);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revert to this version?'),
        content: Text('Revert to this version from $when?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Revert'),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    _saveDebounce?.cancel();
    final db = AppDatabaseProvider.of(context);
    final restored = await db.restoreNoteRevision(
      noteId: rev.noteId,
      revisionId: rev.id,
    );
    if (!mounted) return;
    if (!restored) {
      showPelviSnackBar(context, 'Could not restore that version.');
      return;
    }
    setState(() {
      _subjective.text = rev.subjective;
      _objective.text = rev.objective;
      _assessment.text = rev.assessment;
      _plan.text = rev.plan;
      // shortcut: revisions omit addendum; keep typed shell, clear answers
      if (_usesTypedFields) {
        _answers = {for (final f in _typedFields) f.id: ''};
      }
      _template = soapTemplateBlank;
    });
    await _refreshNoteRow();
    if (!mounted) return;
    showPelviSnackBar(
      context,
      'Reverted — Save draft or Publish to keep a new version.',
    );
  }

  Future<void> _copyLastNote() async {
    final note = _note;
    if (note == null) return;
    final db = AppDatabaseProvider.of(context);
    final last = await db.getLastNoteForClient(
      note.clientId,
      exceptNoteId: note.id,
    );
    if (!mounted) return;
    if (last == null) {
      showPelviSnackBar(context, 'No earlier note to copy.');
      return;
    }
    final ok = await db.copySoapIntoNote(targetId: note.id, source: last);
    if (!ok || !mounted) return;
    setState(() {
      _subjective.text = last.subjective;
      _objective.text = last.objective;
      _assessment.text = last.assessment;
      _plan.text = last.plan;
      _hydrateTypedFromAddendum(last.addendum);
      _template = soapTemplateBlank;
    });
    showPelviSnackBar(context, 'Copied last note.');
  }

  bool get _soapFieldsNonEmpty =>
      _usesTypedFields ||
      _subjective.text.trim().isNotEmpty ||
      _objective.text.trim().isNotEmpty ||
      _assessment.text.trim().isNotEmpty ||
      _plan.text.trim().isNotEmpty;

  int get _filledSectionCount {
    var n = 0;
    if (_subjective.text.trim().isNotEmpty) n++;
    if (_objective.text.trim().isNotEmpty) n++;
    if (_assessment.text.trim().isNotEmpty) n++;
    if (_plan.text.trim().isNotEmpty) n++;
    return n;
  }

  Future<void> _pickTemplate() async {
    final choices = await soapTemplateChoices(AppDatabaseProvider.of(context));
    if (!mounted) return;
    final picked = await showPelviPickerSheet<SoapTemplate>(
      context: context,
      title: 'Template',
      selected: _template,
      options: [
        for (final t in choices) PelviPickerOption(value: t, label: t.label),
      ],
    );
    if (!mounted || picked == null) return;
    if (picked.isBlank || !picked.hasFill) {
      setState(() {
        _template = soapTemplateBlank;
        _clearTypedFields();
      });
      return;
    }
    if (_soapFieldsNonEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Replace SOAP fields?'),
          content: Text(
            'This will overwrite Subjective, Objective, Assessment, and Plan '
            'with “${picked.label}”.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
    }
    setState(() {
      _template = picked;
      if (picked.hasFields) {
        _applyTypedFields(picked.fields);
      } else {
        _clearTypedFields();
        _subjective.text = picked.subjective;
        _objective.text = picked.objective;
        _assessment.text = picked.assessment;
        _plan.text = picked.plan;
      }
    });
    _scheduleSave();
  }

  Future<bool> _ensureSpeech() async {
    if (_speechReady) return true;
    final ok = await _speech.initialize(
      onStatus: _onSpeechStatus,
      onError: (e) {
        if (!mounted) return;
        showPelviSnackBar(context, 'Dictation error: ${e.errorMsg}');
      },
    );
    if (!mounted) return false;
    _speechReady = ok;
    if (!ok) {
      showPelviSnackBar(
        context,
        'Speech recognition unavailable. Check mic permission.',
      );
    }
    return ok;
  }

  void _onSpeechStatus(String status) {
    if (!mounted || !_listening) return;
    if (status == SpeechToText.doneStatus ||
        status == SpeechToText.notListeningStatus) {
      unawaited(_finishDictation());
    }
  }

  Future<void> _toggleMic() async {
    if (_listening) {
      await _finishDictation();
      return;
    }
    if (!await _ensureSpeech()) return;
    _liveWords.value = '';
    setState(() => _listening = true);
    await _speech.listen(
      onResult: (r) {
        // Partials only refresh the transcript line.
        if (!mounted) return;
        _liveWords.value = r.recognizedWords;
      },
      listenOptions: SpeechListenOptions(
        listenMode: ListenMode.dictation,
        partialResults: true,
        cancelOnError: true,
      ),
    );
  }

  Future<void> _finishDictation() async {
    if (_finishingDictation) return;
    _finishingDictation = true;
    try {
      if (_speech.isListening) await _speech.stop();
      if (!mounted) return;
      setState(() => _listening = false);
      final text = _liveWords.value.trim();
      _liveWords.value = '';
      if (text.isEmpty) {
        showPelviSnackBar(context, 'Nothing heard. Try again.');
        return;
      }
      final result = await showDictationApplySheet(
        context: context,
        initialText: text,
        initialSection: _lastSection,
      );
      if (!mounted || result == null) return;
      final c = _controllerFor(result.section);
      c.text = appendSoapTranscript(c.text, result.text);
      _lastSection = result.section;
      _chrome.value++;
      _scheduleSave();
      showPelviSnackBar(context, 'Appended to ${result.section.label}.');
    } finally {
      _finishingDictation = false;
    }
  }

  void _goToClientProfile() {
    final client = _client;
    if (client == null) return;
    final shell = ShellNavigation.maybeOf(context);
    if (shell != null && isDesktopShell(context)) {
      // Never push profile onto the SOAP tab navigator — that stacks a
      // profile over the note so the next Open SOAP looks like a no-op.
      if (shell.restoreClientsFromSoap?.call() == true) return;
      shell.openClientProfile?.call(client.id);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ClientProfileScreen(clientId: client.id),
      ),
    );
  }

  void _onSoapCrumbAncestor(int index) {
    if (index == 0) {
      ShellNavigation.maybeOf(context)?.goTo(DesktopDest.clients);
      return;
    }
    if (index == 1) _goToClientProfile();
  }

  void _selectSection(SoapSection section) {
    setState(() => _activeSection = section);
    _focusFor(section).requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    if (_loading) {
      return ColoredBox(
        color: c.canvas,
        child: Center(
          child: CircularProgressIndicator(color: c.pink700),
        ),
      );
    }
    final note = _note;
    if (note == null) {
      return ColoredBox(
        color: c.canvas,
        child: const Center(child: Text('Note not found.')),
      );
    }

    final client = _client;
    final when = _appointment?.startsAt ?? note.noteDate;

    return ColoredBox(
      color: c.canvas,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 980;
          final body = narrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _VisitColumn(
                      client: client,
                      when: when,
                      appointment: _appointment,
                      practitioner: _practitioner,
                      active: _activeSection,
                      chrome: _chrome,
                      filledCount: () => _filledSectionCount,
                      onSelectSection: _selectSection,
                      onOpenClient: _goToClientProfile,
                    ),
                    const SizedBox(height: 24),
                    _EditorColumn(
                      listening: _listening,
                      liveWords: _liveWords,
                      templateLabel: _template.label,
                      typedFields: _typedFields,
                      answers: _answers,
                      onAnswerChanged: _onTypedAnswer,
                      subjective: _subjective,
                      objective: _objective,
                      assessment: _assessment,
                      plan: _plan,
                      subjectiveFocus: _subjectiveFocus,
                      objectiveFocus: _objectiveFocus,
                      assessmentFocus: _assessmentFocus,
                      planFocus: _planFocus,
                      onChanged: _onSoapEdited,
                      onPickTemplate: _pickTemplate,
                      onCopyLast: _copyLastNote,
                      onDictate: _toggleMic,
                    ),
                    const SizedBox(height: 24),
                    _ContextColumn(
                      noteId: note.id,
                      chrome: _chrome,
                      filledCount: () => _filledSectionCount,
                      saving: _saving,
                      noteStatus: note.status,
                      onRestoreRevision: _confirmRestoreRevision,
                    ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 214,
                      child: _VisitColumn(
                        client: client,
                        when: when,
                        appointment: _appointment,
                        practitioner: _practitioner,
                        active: _activeSection,
                        chrome: _chrome,
                        filledCount: () => _filledSectionCount,
                        onSelectSection: _selectSection,
                        onOpenClient: _goToClientProfile,
                      ),
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      child: _EditorColumn(
                        listening: _listening,
                        liveWords: _liveWords,
                        templateLabel: _template.label,
                        typedFields: _typedFields,
                        answers: _answers,
                        onAnswerChanged: _onTypedAnswer,
                        subjective: _subjective,
                        objective: _objective,
                        assessment: _assessment,
                        plan: _plan,
                        subjectiveFocus: _subjectiveFocus,
                        objectiveFocus: _objectiveFocus,
                        assessmentFocus: _assessmentFocus,
                        planFocus: _planFocus,
                        onChanged: _onSoapEdited,
                        onPickTemplate: _pickTemplate,
                        onCopyLast: _copyLastNote,
                        onDictate: _toggleMic,
                      ),
                    ),
                    const SizedBox(width: 24),
                    SizedBox(
                      width: 258,
                      child: _ContextColumn(
                        noteId: note.id,
                        chrome: _chrome,
                        filledCount: () => _filledSectionCount,
                        saving: _saving,
                        noteStatus: note.status,
                        onRestoreRevision: _confirmRestoreRevision,
                      ),
                    ),
                  ],
                );

          return SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PageHeader(
                  chrome: _headerChrome,
                  saving: _saving,
                  status: note.status,
                  saveDraftDisabled: () => _saveDraftDisabled,
                  publishDisabled: () => _publishDisabled,
                  onSaveDraft: _saveDraft,
                  onPublish: _publish,
                  onCrumbAncestor: client == null ? null : _onSoapCrumbAncestor,
                ),
                const SizedBox(height: 26),
                body,
              ],
            ),
          );
        },
      ),
    );
  }
}

class _PageHeader extends StatelessWidget {
  const _PageHeader({
    required this.chrome,
    required this.saving,
    required this.status,
    required this.saveDraftDisabled,
    required this.publishDisabled,
    required this.onSaveDraft,
    required this.onPublish,
    this.onCrumbAncestor,
  });

  final Listenable chrome;
  final ValueListenable<bool> saving;
  final NoteStatus status;
  final bool Function() saveDraftDisabled;
  final bool Function() publishDisabled;
  final VoidCallback onSaveDraft;
  final VoidCallback onPublish;
  final ValueChanged<int>? onCrumbAncestor;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final published = status == NoteStatus.published;
    return DesktopPageHeader(
      title: 'SOAP note',
      onBreadcrumbAncestor: onCrumbAncestor,
      actions: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: published ? c.pink50 : c.purple50,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            published ? 'Published' : 'Draft',
            style: TextStyle(
              fontSize: 11,
              height: 1.5,
              fontWeight: FontWeight.w500,
              color: published ? c.pink700 : c.purple700,
            ),
          ),
        ),
        ListenableBuilder(
          listenable: chrome,
          builder: (context, _) {
            final savingNow = saving.value;
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                DesktopOutlineAction(
                  label: savingNow ? 'Saving…' : 'Save draft',
                  onPressed: saveDraftDisabled() ? null : onSaveDraft,
                ),
                const SizedBox(width: DesktopChromeButtons.gap),
                DesktopFilledAction(
                  label: 'Publish',
                  onPressed: savingNow || publishDisabled() ? null : onPublish,
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _ClinicalCount extends StatelessWidget {
  const _ClinicalCount({
    required this.listenable,
    required this.filledCount,
    required this.message,
    required this.fontSize,
  });

  final Listenable listenable;
  final int Function() filledCount;
  final String Function(int count) message;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final style = TextStyle(
      fontSize: fontSize,
      height: 1.5,
      color: c.inkMuted,
    );
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) => Text(message(filledCount()), style: style),
    );
  }
}

class _VisitColumn extends StatelessWidget {
  const _VisitColumn({
    required this.client,
    required this.when,
    required this.appointment,
    required this.practitioner,
    required this.active,
    required this.chrome,
    required this.filledCount,
    required this.onSelectSection,
    required this.onOpenClient,
  });

  final Client? client;
  final DateTime when;
  final Appointment? appointment;
  final String? practitioner;
  final SoapSection active;
  final Listenable chrome;
  final int Function() filledCount;
  final ValueChanged<SoapSection> onSelectSection;
  final VoidCallback onOpenClient;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final avatar = client == null
        ? (wash: c.pink50, ink: c.pink700)
        : clientAvatarColors(client!, c);
    final initials = client == null ? '?' : clientInitials(client!);
    final display = client == null ? 'Client' : clientDisplayName(client!);
    final visitLine = appointment == null
        ? 'Standalone note · no appointment linked'
        : 'Appointment · ${formatApptTime(appointment!.startsAt)}';
    final pract = (practitioner ?? '').trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(PelviRadius.button),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 48,
                height: 48,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: avatar.wash,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  initials,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w500,
                    color: avatar.ink,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              if (client == null)
                Text(
                  display,
                  style: TextStyle(
                    fontSize: 18,
                    height: 1.5,
                    fontWeight: FontWeight.w500,
                    color: c.ink,
                  ),
                )
              else
                _ClientNameLink(name: display, onTap: onOpenClient),
              const SizedBox(height: 18),
              Text(
                formatNoteDate(when),
                style: TextStyle(
                  fontSize: 12,
                  height: 1.5,
                  color: c.inkMuted,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                visitLine,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.5,
                  color: c.inkMuted,
                ),
              ),
              const SizedBox(height: 18),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 18),
              Text(
                'PRACTITIONER',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.5,
                  color: c.inkMuted,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                pract.isEmpty ? '—' : pract,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: c.ink,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Text(
          'NOTE OUTLINE',
          style: TextStyle(
            fontSize: 10,
            height: 1.5,
            fontWeight: FontWeight.w600,
            color: c.inkMuted,
          ),
        ),
        const SizedBox(height: 6),
        for (final s in SoapSection.values) ...[
          _OutlineRow(
            section: s,
            selected: active == s,
            onTap: () => onSelectSection(s),
          ),
          const SizedBox(height: 6),
        ],
        const SizedBox(height: 4),
        _ClinicalCount(
          listenable: chrome,
          filledCount: filledCount,
          fontSize: 11,
          message: (n) => '$n of 4 sections contain clinical text.',
        ),
      ],
    );
  }
}

/// Same hover as Today / edit-appointment client name (pink + underline).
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
              fontSize: 18,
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

class _OutlineRow extends StatelessWidget {
  const _OutlineRow({
    required this.section,
    required this.selected,
    required this.onTap,
  });

  final SoapSection section;
  final bool selected;
  final VoidCallback onTap;

  String get _letter => switch (section) {
        SoapSection.subjective => 'S',
        SoapSection.objective => 'O',
        SoapSection.assessment => 'A',
        SoapSection.plan => 'P',
      };

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Material(
      color: selected ? c.pink50 : Colors.transparent,
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(PelviRadius.sm),
        child: SizedBox(
          height: 41,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Text(
                  _letter,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    fontWeight: FontWeight.w600,
                    color: c.pink700,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  section.label,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? c.pink700 : c.inkMuted,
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

class _EditorColumn extends StatelessWidget {
  const _EditorColumn({
    required this.listening,
    required this.liveWords,
    required this.templateLabel,
    required this.typedFields,
    required this.answers,
    required this.onAnswerChanged,
    required this.subjective,
    required this.objective,
    required this.assessment,
    required this.plan,
    required this.subjectiveFocus,
    required this.objectiveFocus,
    required this.assessmentFocus,
    required this.planFocus,
    required this.onChanged,
    required this.onPickTemplate,
    required this.onCopyLast,
    required this.onDictate,
  });

  final bool listening;
  final ValueListenable<String> liveWords;
  final String templateLabel;
  final List<TemplateField> typedFields;
  final Map<String, String> answers;
  final void Function(String fieldId, String value) onAnswerChanged;
  final TextEditingController subjective;
  final TextEditingController objective;
  final TextEditingController assessment;
  final TextEditingController plan;
  final FocusNode subjectiveFocus;
  final FocusNode objectiveFocus;
  final FocusNode assessmentFocus;
  final FocusNode planFocus;
  final ValueChanged<String> onChanged;
  final VoidCallback onPickTemplate;
  final VoidCallback onCopyLast;
  final VoidCallback onDictate;

  bool get _typed => typedFields.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(PelviRadius.button),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(18),
            child: Row(
              children: [
                FilledButton(
                  onPressed: onPickTemplate,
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
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.expand_more, size: 16, color: c.pink700),
                      const SizedBox(width: 8),
                      Text(
                        templateLabel,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.pink700,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                OutlinedButton.icon(
                  onPressed: onCopyLast,
                  icon: Icon(Icons.copy_outlined, size: 16, color: c.ink),
                  label: Text(
                    'Copy last note',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: c.surface,
                    side: BorderSide(color: c.border),
                    minimumSize: const Size(0, 38),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(PelviRadius.sm),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // shortcut: formatting controls are visual-only until rich text lands
          Container(
            color: c.canvas,
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
            child: Row(
              children: [
                Text(
                  'Paragraph',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: c.inkMuted,
                  ),
                ),
                Icon(Icons.expand_more, size: 14, color: c.inkMuted),
                const SizedBox(width: 22),
                Text(
                  'B',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: c.ink,
                  ),
                ),
                const SizedBox(width: 22),
                Text(
                  'I',
                  style: TextStyle(
                    fontSize: 14,
                    fontStyle: FontStyle.italic,
                    color: c.ink,
                  ),
                ),
                const SizedBox(width: 22),
                Icon(Icons.format_list_bulleted, size: 16, color: c.ink),
                const SizedBox(width: 22),
                Icon(Icons.format_list_numbered, size: 16, color: c.ink),
                const SizedBox(width: 22),
                Icon(Icons.undo, size: 16, color: c.ink),
                const SizedBox(width: 22),
                InkWell(
                  onTap: onDictate,
                  child: Row(
                    children: [
                      Icon(
                        listening ? Icons.stop_rounded : Icons.mic_none_rounded,
                        size: 16,
                        color: c.pink700,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        listening ? 'Stop' : 'Dictate',
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.5,
                          color: c.pink700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (listening)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
              child: ValueListenableBuilder<String>(
                valueListenable: liveWords,
                builder: (context, words, _) => Text(
                  words.isEmpty ? 'Listening…' : words,
                  style: TextStyle(fontSize: 13, color: c.pink700),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(24),
            child: _typed
                ? Column(
                    children: [
                      SoapTypedSection(
                        letter: 'S',
                        label: 'Subjective',
                        section: SoapSection.subjective,
                        fields: typedFields,
                        answers: answers,
                        onAnswerChanged: onAnswerChanged,
                      ),
                      const SizedBox(height: 22),
                      SoapTypedSection(
                        letter: 'O',
                        label: 'Objective',
                        section: SoapSection.objective,
                        fields: typedFields,
                        answers: answers,
                        onAnswerChanged: onAnswerChanged,
                      ),
                      const SizedBox(height: 22),
                      SoapTypedSection(
                        letter: 'A',
                        label: 'Assessment',
                        section: SoapSection.assessment,
                        fields: typedFields,
                        answers: answers,
                        onAnswerChanged: onAnswerChanged,
                      ),
                      const SizedBox(height: 22),
                      SoapTypedSection(
                        letter: 'P',
                        label: 'Plan',
                        section: SoapSection.plan,
                        fields: typedFields,
                        answers: answers,
                        onAnswerChanged: onAnswerChanged,
                      ),
                    ],
                  )
                : Column(
                    children: [
                      _SoapSectionField(
                        letter: 'S',
                        label: 'Subjective',
                        hint:
                            'Document the client’s reported concerns, history and goals.',
                        controller: subjective,
                        focusNode: subjectiveFocus,
                        onChanged: onChanged,
                      ),
                      const SizedBox(height: 22),
                      _SoapSectionField(
                        letter: 'O',
                        label: 'Objective',
                        hint:
                            'Record observations and measurements, where relevant.',
                        controller: objective,
                        focusNode: objectiveFocus,
                        onChanged: onChanged,
                      ),
                      const SizedBox(height: 22),
                      _SoapSectionField(
                        letter: 'A',
                        label: 'Assessment',
                        hint:
                            'Enter your clinical interpretation and reasoning.',
                        controller: assessment,
                        focusNode: assessmentFocus,
                        onChanged: onChanged,
                      ),
                      const SizedBox(height: 22),
                      _SoapSectionField(
                        letter: 'P',
                        label: 'Plan',
                        hint:
                            'Document agreed next steps and follow-up considerations.',
                        controller: plan,
                        focusNode: planFocus,
                        onChanged: onChanged,
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _SoapSectionField extends StatelessWidget {
  const _SoapSectionField({
    required this.letter,
    required this.label,
    required this.hint,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
  });

  final String letter;
  final String label;
  final String hint;
  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.purple50,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                letter,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.purple700,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(
                fontSize: 14,
                height: 1.5,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          controller: controller,
          focusNode: focusNode,
          minLines: 3,
          maxLines: 8,
          onChanged: onChanged,
          style: TextStyle(fontSize: 14, height: 1.5, color: c.ink),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: c.inkMuted,
            ),
            filled: true,
            fillColor: c.surface,
            contentPadding: const EdgeInsets.all(14),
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
              borderSide: BorderSide(color: c.pink700, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }
}

class _ContextColumn extends StatelessWidget {
  const _ContextColumn({
    required this.noteId,
    required this.chrome,
    required this.filledCount,
    required this.saving,
    required this.noteStatus,
    required this.onRestoreRevision,
  });

  final int noteId;
  final Listenable chrome;
  final int Function() filledCount;
  final ValueListenable<bool> saving;
  final NoteStatus noteStatus;
  final ValueChanged<NoteRevision> onRestoreRevision;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final currentLabel =
        noteStatus == NoteStatus.published ? 'Current published' : 'Current';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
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
                'Revision history',
                style: TextStyle(
                  fontSize: 17,
                  height: 1.5,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: noteStatus == NoteStatus.published
                      ? c.pink50
                      : c.purple50,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  currentLabel,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.5,
                    fontWeight: FontWeight.w500,
                    color: noteStatus == NoteStatus.published
                        ? c.pink700
                        : c.purple700,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _ClinicalCount(
                listenable: chrome,
                filledCount: filledCount,
                fontSize: 12,
                message: (n) => n == 0
                    ? 'No clinical text in the editor yet.'
                    : '$n of 4 sections have clinical text.',
              ),
              const SizedBox(height: 14),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 10),
              _NoteRevisions(
                noteId: noteId,
                saving: saving,
                onRestoreRevision: onRestoreRevision,
              ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Text(
          'Review the client and visit date before entering clinical information.',
          style: TextStyle(
            fontSize: 11,
            height: 1.5,
            color: c.inkMuted,
          ),
        ),
      ],
    );
  }
}

/// Keeps one [AppDatabase.watchNoteRevisions] subscription for [noteId].
/// Creating the stream in the workspace build restarts the query on setState,
/// and a cached single-subscription stream breaks when the wide/narrow tree
/// swaps this widget.
class _NoteRevisions extends StatefulWidget {
  const _NoteRevisions({
    required this.noteId,
    required this.saving,
    required this.onRestoreRevision,
  });

  final int noteId;
  final ValueListenable<bool> saving;
  final ValueChanged<NoteRevision> onRestoreRevision;

  @override
  State<_NoteRevisions> createState() => _NoteRevisionsState();
}

class _NoteRevisionsState extends State<_NoteRevisions> {
  Stream<List<NoteRevision>>? _revisions;
  int? _noteId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureStream();
  }

  @override
  void didUpdateWidget(_NoteRevisions old) {
    super.didUpdateWidget(old);
    if (old.noteId != widget.noteId) _ensureStream();
  }

  void _ensureStream() {
    if (_revisions != null && _noteId == widget.noteId) return;
    _noteId = widget.noteId;
    _revisions =
        AppDatabaseProvider.of(context).watchNoteRevisions(widget.noteId);
  }

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    return StreamBuilder<List<NoteRevision>>(
      stream: _revisions,
      builder: (context, snap) {
        final rows = snap.data ?? const <NoteRevision>[];
        if (rows.isEmpty) {
          return ValueListenableBuilder<bool>(
            valueListenable: widget.saving,
            builder: (context, savingNow, _) => Text(
              savingNow
                  ? 'Saving on this device…'
                  : 'Save draft or Publish to keep a version here.',
              style: TextStyle(
                fontSize: 11,
                height: 1.5,
                color: c.inkMuted,
              ),
            ),
          );
        }
        return Column(
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _RevisionRow(
                revision: rows[i],
                previous: i + 1 < rows.length ? rows[i + 1] : null,
                onTap: () => widget.onRestoreRevision(rows[i]),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _RevisionRow extends StatelessWidget {
  const _RevisionRow({
    required this.revision,
    required this.previous,
    required this.onTap,
  });

  final NoteRevision revision;
  final NoteRevision? previous;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = PelviColors.of(context);
    final published = revision.reason == NoteRevisionReason.publish;
    final preview = soapRevisionPreview(
      subjective: revision.subjective,
      objective: revision.objective,
      assessment: revision.assessment,
      plan: revision.plan,
      previousSubjective: previous?.subjective,
      previousObjective: previous?.objective,
      previousAssessment: previous?.assessment,
      previousPlan: previous?.plan,
    );
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(PelviRadius.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.history, size: 16, color: c.inkMuted),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    formatRevisionDateTime(revision.createdAt),
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      fontWeight: FontWeight.w500,
                      color: c.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: published ? c.pink50 : c.purple50,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      published ? 'Published' : 'Draft save',
                      style: TextStyle(
                        fontSize: 10,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                        color: published ? c.pink700 : c.purple700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    preview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.4,
                      color: c.inkMuted,
                    ),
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
