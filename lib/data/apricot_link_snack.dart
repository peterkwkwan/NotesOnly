import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'database.dart';

/// One read of `orgs/{orgId}/appointments/{id}/apricot/link`.
class ApricotLinkSnap {
  const ApricotLinkSnap({
    this.bookingId = '',
    this.bookingCode = '',
    this.removed = false,
    this.error,
    this.updatedAt = '',
    this.creating = false,
    this.noteId = '',
    this.noteCode = '',
    this.hasNote = false,
  });

  final String bookingId;
  final String bookingCode;
  final bool removed;
  final String? error;
  final String updatedAt;
  final bool creating;
  final String noteId;
  final String noteCode;
  final bool hasNote;

  static ApricotLinkSnap fromMap(Map<String, dynamic>? data) {
    String text(dynamic value) => value == null ? '' : value.toString();
    final error = data?['error'];
    return ApricotLinkSnap(
      bookingId: text(data?['bookingId']),
      bookingCode: text(data?['bookingCode']),
      removed: data?['removed'] == true,
      error: error == null ? null : text(error),
      updatedAt: text(data?['updatedAt']),
      creating: data?['creating'] == true,
      noteId: text(data?['noteId']),
      noteCode: text(data?['noteCode']),
      hasNote: data?['hasNote'] == true,
    );
  }
}

/// Snackbar copy for one Apricot outcome. [success] is a green check.
class ApricotSnack {
  const ApricotSnack({
    required this.message,
    required this.success,
    this.detail,
  });

  final String message;
  final String? detail;
  final bool success;
}

/// Shown by [PelviApp] so a save screen can pop and the toast still appears.
typedef ApricotSnackPresenter = void Function(ApricotSnack snack);

ApricotSnackPresenter? apricotSnackPresenter;

/// Outcome of [next] compared with the link as it was at save time.
///
/// Null means keep waiting or stay quiet: the snapshot matches the pre-save
/// link, a create claim is still in progress, or this is not a new outcome.
ApricotSnack? apricotSnackFor(ApricotLinkSnap? before, ApricotLinkSnap? next) {
  if (next == null || _same(before, next)) return null;
  final error = _blankToNull(next.error);
  if (next.creating && error == null) return null;

  final previousError = _blankToNull(before?.error);
  if (error != null && error != previousError) {
    if (error.startsWith('Sync job for SOAP note failed')) {
      return ApricotSnack(message: error, success: false);
    }
    if (error.contains('not guessing')) {
      return const ApricotSnack(
        message: 'More than one Apricot patient matched',
        success: false,
      );
    }
    return ApricotSnack(
      message: 'Apricot sync failed',
      detail: error,
      success: false,
    );
  }

  if (next.noteId.isNotEmpty && error == null && next.hasNote) {
    final previousNote = before?.noteId ?? '';
    if (previousNote.isEmpty || previousNote != next.noteId) {
      final code = next.noteCode.trim();
      return ApricotSnack(
        message: 'SOAP note synced to Apricot',
        detail: code.isEmpty ? null : code,
        success: true,
      );
    }
    if (next.updatedAt.isNotEmpty && next.updatedAt != before!.updatedAt) {
      return const ApricotSnack(
        message: 'Apricot SOAP note updated',
        success: true,
      );
    }
  }

  if (next.removed && before?.removed != true) {
    return const ApricotSnack(message: 'Removed from Apricot', success: true);
  }

  if (next.bookingId.isEmpty || next.removed || error != null) return null;

  final previousId = before?.bookingId ?? '';
  if (previousId.isEmpty || previousId != next.bookingId) {
    final code = next.bookingCode.trim();
    return ApricotSnack(
      message: 'Synced to Apricot',
      detail: code.isEmpty ? null : code,
      success: true,
    );
  }

  if (next.updatedAt.isNotEmpty && next.updatedAt != before!.updatedAt) {
    return const ApricotSnack(
      message: 'Apricot booking updated',
      success: true,
    );
  }
  return null;
}

bool _same(ApricotLinkSnap? before, ApricotLinkSnap next) {
  if (before == null) return false;
  return before.bookingId == next.bookingId &&
      before.removed == next.removed &&
      _blankToNull(before.error) == _blankToNull(next.error) &&
      before.updatedAt == next.updatedAt &&
      before.creating == next.creating &&
      before.noteId == next.noteId &&
      before.noteCode == next.noteCode &&
      before.hasNote == next.hasNote;
}

String? _blankToNull(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Listens until [snapshots] shows a new outcome, then calls [onSnack] once.
///
/// [baseline] is the link at save time. The first snapshot is not special:
/// a replay of that baseline stays quiet, and a later write is the toast.
void Function() listenForApricotLinkSnack({
  required ApricotLinkSnap? baseline,
  required Stream<ApricotLinkSnap?> snapshots,
  required void Function(ApricotSnack snack) onSnack,
  void Function()? onFinish,
  Duration timeout = const Duration(seconds: 45),
}) {
  var done = false;
  late final StreamSubscription<ApricotLinkSnap?> sub;
  late final Timer timer;

  void finish() {
    if (done) return;
    done = true;
    timer.cancel();
    sub.cancel();
    onFinish?.call();
  }

  timer = Timer(timeout, finish);
  sub = snapshots.listen((next) {
    final snack = apricotSnackFor(baseline, next);
    if (snack == null) return;
    onSnack(snack);
    finish();
  }, onError: (_, _) => finish());
  return finish;
}

final Map<String, void Function()> _live = {};

/// After a local appointment save, listen for the function's link write.
void watchApricotAfterSave(AppDatabase db, int appointmentId) {
  unawaited(_watch(db, appointmentId));
}

/// After a note is published, listen for the SOAP sync link write.
void watchApricotAfterNotePublish(AppDatabase db, int noteId) {
  unawaited(_watchNote(db, noteId));
}

Future<void> _watch(AppDatabase db, int appointmentId) async {
  final orgId = (await db.getSetting(AppDatabase.activeOrgIdKey))?.trim() ?? '';
  if (orgId.isEmpty) return;
  final appt = await db.getAppointment(appointmentId);
  final remoteId = appt?.remoteId.trim() ?? '';
  if (remoteId.isEmpty) return;

  final ref = FirebaseFirestore.instance
      .collection('orgs')
      .doc(orgId)
      .collection('appointments')
      .doc(remoteId)
      .collection('apricot')
      .doc('link');
  ApricotLinkSnap? baseline;
  try {
    final snap = await ref.get();
    baseline = snap.exists ? ApricotLinkSnap.fromMap(snap.data()) : null;
  } catch (_) {
    return;
  }

  final key = '$orgId/$remoteId';
  final previous = _live.remove(key);
  previous?.call();
  final holder = <void Function()?>[null];
  holder[0] = listenForApricotLinkSnack(
    baseline: baseline,
    snapshots: ref.snapshots().map(
      (snap) => snap.exists ? ApricotLinkSnap.fromMap(snap.data()) : null,
    ),
    onSnack: (snack) => apricotSnackPresenter?.call(snack),
    onFinish: () {
      if (_live[key] == holder[0]) _live.remove(key);
    },
  );
  _live[key] = holder[0]!;
}

Future<void> _watchNote(AppDatabase db, int noteId) async {
  final orgId = (await db.getSetting(AppDatabase.activeOrgIdKey))?.trim() ?? '';
  if (orgId.isEmpty) return;
  final note = await db.getNote(noteId);
  final remoteId = note?.remoteId.trim() ?? '';
  if (remoteId.isEmpty) return;

  final ref = FirebaseFirestore.instance
      .collection('orgs')
      .doc(orgId)
      .collection('notes')
      .doc(remoteId)
      .collection('apricot')
      .doc('link');
  ApricotLinkSnap? baseline;
  try {
    final snap = await ref.get();
    baseline = snap.exists ? ApricotLinkSnap.fromMap(snap.data()) : null;
  } catch (_) {
    return;
  }

  final key = 'note:$orgId/$remoteId';
  final previous = _live.remove(key);
  previous?.call();
  final holder = <void Function()?>[null];
  holder[0] = listenForApricotLinkSnack(
    baseline: baseline,
    snapshots: ref.snapshots().map(
      (snap) => snap.exists ? ApricotLinkSnap.fromMap(snap.data()) : null,
    ),
    onSnack: (snack) => apricotSnackPresenter?.call(snack),
    onFinish: () {
      if (_live[key] == holder[0]) _live.remove(key);
    },
  );
  _live[key] = holder[0]!;
}

void stopApricotLinkSnacks() {
  final cancels = _live.values.toList();
  _live.clear();
  for (final cancel in cancels) {
    cancel();
  }
}
