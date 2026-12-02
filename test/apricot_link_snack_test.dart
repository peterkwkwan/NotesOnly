import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/data/apricot_link_snack.dart';
import 'package:pelvi_crm/theme/colors.dart';
import 'package:pelvi_crm/widgets/show_snack.dart';

void main() {
  const stored = ApricotLinkSnap(
    bookingId: 'booking-1',
    bookingCode: 'BK-1',
    updatedAt: '2026-12-01T08:00:00.000Z',
  );

  test('create, update, cancel, and errors', () {
    final created = apricotSnackFor(
      null,
      const ApricotLinkSnap(bookingId: 'booking-1', bookingCode: 'BK-1'),
    );
    expect(created!.message, 'Synced to Apricot');
    expect(created.detail, 'BK-1');
    expect(created.success, isTrue);

    final updated = apricotSnackFor(
      stored,
      const ApricotLinkSnap(
        bookingId: 'booking-1',
        bookingCode: 'BK-1',
        updatedAt: '2026-12-01T09:00:00.000Z',
      ),
    );
    expect(updated!.message, 'Apricot booking updated');
    expect(updated.success, isTrue);

    final removed = apricotSnackFor(
      stored,
      const ApricotLinkSnap(
        bookingId: 'booking-1',
        removed: true,
        updatedAt: '2026-12-01T09:00:00.000Z',
      ),
    );
    expect(removed!.message, 'Removed from Apricot');
    expect(removed.success, isTrue);

    final mismatch = apricotSnackFor(
      null,
      const ApricotLinkSnap(
        error: '2 clinic patients matched; not guessing and not creating another',
      ),
    );
    expect(mismatch!.message, 'More than one Apricot patient matched');
    expect(mismatch.detail, isNull);
    expect(mismatch.success, isFalse);

    final failed = apricotSnackFor(
      stored,
      const ApricotLinkSnap(
        bookingId: 'booking-1',
        error: 'Apricot checkClash was not empty; booking was not changed',
        updatedAt: '2026-12-01T09:00:00.000Z',
      ),
    );
    expect(failed!.message, 'Apricot sync failed');
    expect(
      failed.detail,
      'Apricot checkClash was not empty; booking was not changed',
    );
    expect(failed.success, isFalse);
  });

  test('does not invent a snack for quiet outcomes', () {
    expect(apricotSnackFor(stored, stored), isNull);
    expect(apricotSnackFor(null, null), isNull);
    expect(
      apricotSnackFor(null, const ApricotLinkSnap(creating: true)),
      isNull,
    );
    final alreadyRemoved = const ApricotLinkSnap(
      bookingId: 'booking-1',
      removed: true,
      updatedAt: 't',
    );
    expect(apricotSnackFor(alreadyRemoved, alreadyRemoved), isNull);
    expect(
      apricotSnackFor(
        alreadyRemoved,
        const ApricotLinkSnap(
          bookingId: 'booking-1',
          removed: true,
          updatedAt: 'later',
        ),
      ),
      isNull,
    );
    expect(
      apricotSnackFor(
        const ApricotLinkSnap(error: 'Apricot update returned HTTP 500'),
        const ApricotLinkSnap(
          error: 'Apricot update returned HTTP 500',
          updatedAt: 'later',
        ),
      ),
      isNull,
    );
  });

  test('listener ignores the pre-save link and a create claim', () async {
    final events = StreamController<ApricotLinkSnap?>();
    final snacks = <ApricotSnack>[];
    final cancel = listenForApricotLinkSnack(
      baseline: stored,
      snapshots: events.stream,
      onSnack: snacks.add,
      timeout: const Duration(seconds: 2),
    );
    events.add(stored);
    events.add(const ApricotLinkSnap(
      bookingId: 'booking-1',
      bookingCode: 'BK-1',
      updatedAt: '2026-12-01T08:00:00.000Z',
      creating: true,
    ));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(snacks, isEmpty);

    events.add(const ApricotLinkSnap(
      bookingId: 'booking-1',
      bookingCode: 'BK-1',
      updatedAt: '2026-12-01T09:00:00.000Z',
    ));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(snacks, hasLength(1));
    expect(snacks.single.message, 'Apricot booking updated');

    events.add(const ApricotLinkSnap(
      bookingId: 'booking-1',
      removed: true,
      updatedAt: '2026-12-01T10:00:00.000Z',
    ));
    await Future<void>.delayed(Duration.zero);
    expect(snacks, hasLength(1));
    cancel();
    await events.close();
  });

  test('listener stays quiet when nothing is written', () async {
    final events = StreamController<ApricotLinkSnap?>();
    final snacks = <ApricotSnack>[];
    listenForApricotLinkSnack(
      baseline: null,
      snapshots: events.stream,
      onSnack: snacks.add,
      timeout: const Duration(milliseconds: 20),
    );
    events.add(null);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    events.add(const ApricotLinkSnap(bookingId: 'late'));
    await Future<void>.delayed(Duration.zero);
    expect(snacks, isEmpty);
    await events.close();
  });

  test('soap link snacks use the stored lookup text and a green check', () {
    const miss = 'Sync job for SOAP note failed - booking lookup returned no note';
    const many =
        'Sync job for SOAP note failed - booking lookup returned more than one note';
    expect(
      apricotSnackFor(null, const ApricotLinkSnap(error: miss))!.message,
      miss,
    );
    expect(
      apricotSnackFor(null, const ApricotLinkSnap(error: many))!.success,
      isFalse,
    );
    final synced = apricotSnackFor(
      null,
      const ApricotLinkSnap(
        noteId: '6b102c3be7d15d0009745231',
        noteCode: 'CN-20261202-00056',
        hasNote: true,
      ),
    );
    expect(synced!.message, 'SOAP note synced to Apricot');
    expect(synced.detail, 'CN-20261202-00056');
    expect(synced.success, isTrue);

    final failed = apricotSnackFor(
      null,
      const ApricotLinkSnap(error: 'Apricot savePack returned HTTP 500'),
    );
    expect(failed!.message, 'Apricot sync failed');
    expect(failed.detail, 'Apricot savePack returned HTTP 500');
    expect(failed.success, isFalse);
  });

  testWidgets('mobile apricot snack shows a green check', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showPelviSnackBar(
                context,
                'Synced to Apricot',
                detail: 'BK-1',
                tone: PelviSnackTone.success,
                icon: Icons.check,
              ),
              child: const Text('Show'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(find.text('Synced to Apricot'), findsOneWidget);
    expect(find.text('BK-1'), findsOneWidget);
    final icon = tester.widget<Icon>(find.byIcon(Icons.check));
    expect(icon.color, const Color(0xFF1B9E4B));
  });

  testWidgets('desktop apricot failure shows a red cross and the stored error',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showPelviSnackBar(
                context,
                'Apricot sync failed',
                detail: 'Apricot update returned HTTP 500',
                tone: PelviSnackTone.error,
                icon: Icons.close,
              ),
              child: const Text('Show'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();
    expect(find.text('Apricot sync failed'), findsOneWidget);
    expect(find.text('Apricot update returned HTTP 500'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsWidgets);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Container &&
            widget.decoration is BoxDecoration &&
            (widget.decoration as BoxDecoration).color == PelviColors.danger,
      ),
      findsOneWidget,
    );
  });
}
