import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pelvi_crm/data/database.dart';
import 'package:pelvi_crm/data/visit_reason_prices.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const senior = 'senior';
  const junior = 'junior';

  VisitReasonCatalog sample() {
    return const VisitReasonCatalog(
      reasons: [
        VisitReasonTemplate(
          id: 'msk',
          name: 'Physio-MSK',
          prices: {30: 1400, 60: 1900},
          overrides: {
            senior: {60: 2100, 90: 3000},
          },
        ),
      ],
    );
  }

  test('price ladder uses the practitioner cell, then the clinic cell', () {
    final catalog = sample();
    expect(
      resolveVisitReasonPrice(catalog, reason: 'Physio-MSK', minutes: 60),
      1900,
    );
    expect(
      resolveVisitReasonPrice(
        catalog,
        reason: 'Physio-MSK',
        minutes: 60,
        practitionerUid: senior,
      ),
      2100,
    );
    expect(
      resolveVisitReasonPrice(
        catalog,
        reason: 'Physio-MSK',
        minutes: 30,
        practitionerUid: senior,
      ),
      1400,
    );
    expect(
      resolveVisitReasonPrice(
        catalog,
        reason: 'Physio-MSK',
        minutes: 90,
        practitionerUid: senior,
      ),
      3000,
    );
    expect(
      resolveVisitReasonPrice(
        catalog,
        reason: 'Physio-MSK',
        minutes: 45,
        practitionerUid: senior,
      ),
      isNull,
    );
    expect(
      resolveVisitReasonPrice(
        catalog,
        reason: 'Physio-MSK',
        minutes: 60,
        practitionerUid: junior,
      ),
      1900,
    );
    expect(
      resolveVisitReasonPrice(catalog, reason: 'Physio-MSK', minutes: 90),
      isNull,
    );
    expect(
      resolveVisitReasonPrice(catalog, reason: 'Follow up', minutes: 60),
      isNull,
    );
    expect(resolveVisitReasonPrice(catalog, reason: '  ', minutes: 60), isNull);
    expect(
      resolveVisitReasonPrice(catalog, reason: 'physio-msk', minutes: 60),
      isNull,
    );
    expect(
      resolveVisitReasonPrice(
        const VisitReasonCatalog(
          reasons: [
            VisitReasonTemplate(
              id: 'free',
              name: 'Free',
              prices: {60: 0},
              overrides: {},
            ),
          ],
        ),
        reason: 'Free',
        minutes: 60,
      ),
      0,
    );
  });

  test('parse keeps whole non-negative amounts on known lengths', () {
    final catalog = parseVisitReasonCatalog(
      '{"currency":"HKD","reasons":[{"id":"msk","name":" Physio-MSK ",'
      '"prices":{"60":1900,"90":-1,"15":10,"45":1650.5,"30":1400.0},'
      '"overrides":{"senior":{"60":2100,"45":""}}}]}',
    );
    expect(catalog.reasons.single.name, 'Physio-MSK');
    expect(catalog.reasons.single.prices, {60: 1900, 30: 1400});
    expect(catalog.reasons.single.overrides[senior], {60: 2100});
    expect(
      visitReasonCatalogError(
        const VisitReasonCatalog(
          reasons: [
            VisitReasonTemplate(
              id: 'a',
              name: 'Physio-MSK',
              prices: {},
              overrides: {},
            ),
            VisitReasonTemplate(
              id: 'b',
              name: 'Physio-MSK',
              prices: {},
              overrides: {},
            ),
          ],
        ),
      ),
      'Visit reason names must be unique',
    );
    expect(
      visitReasonCatalogError(
        const VisitReasonCatalog(
          reasons: [
            VisitReasonTemplate(id: 'a', name: '  ', prices: {}, overrides: {}),
          ],
        ),
      ),
      'Visit reason name cannot be empty',
    );
  });

  test('Amber seed is stable and only fills a missing key', () async {
    expect(
      encodeVisitReasonCatalog(amberVisitReasonSeed()),
      encodeVisitReasonCatalog(amberVisitReasonSeed()),
    );
    final seed = parseVisitReasonCatalog(
      encodeVisitReasonCatalog(amberVisitReasonSeed()),
    );
    expect(seed.reasons.map((r) => r.name), ['Physio-MSK', 'Physio-WH']);
    expect(seed.reasons.every((r) => r.overrides.isEmpty), isTrue);
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-MSK', minutes: 30),
      1400,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-MSK', minutes: 45),
      1650,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-MSK', minutes: 60),
      1900,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-MSK', minutes: 90),
      isNull,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-MSK', minutes: 120),
      isNull,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-WH', minutes: 30),
      1200,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-WH', minutes: 45),
      1480,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-WH', minutes: 60),
      1750,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-WH', minutes: 90),
      2960,
    );
    expect(
      resolveVisitReasonPrice(seed, reason: 'Physio-WH', minutes: 120),
      3500,
    );

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    expect(await seedAmberVisitReasonsIfAbsent(db, canWrite: true), isFalse);

    await db.setSetting(AppDatabase.activeOrgIdKey, 'other-clinic');
    expect(await seedAmberVisitReasonsIfAbsent(db, canWrite: true), isFalse);
    expect(await db.getSetting(AppDatabase.visitReasonTemplatesKey), isNull);

    await db.setSetting(AppDatabase.activeOrgIdKey, amberHealthOrgId);
    expect(await seedAmberVisitReasonsIfAbsent(db, canWrite: false), isFalse);
    expect(await db.getSetting(AppDatabase.visitReasonTemplatesKey), isNull);

    expect(await seedAmberVisitReasonsIfAbsent(db, canWrite: true), isTrue);
    expect(await seedAmberVisitReasonsIfAbsent(db, canWrite: true), isFalse);

    await db.setSetting(
      AppDatabase.visitReasonTemplatesKey,
      '{"currency":"HKD","reasons":[]}',
    );
    expect(await seedAmberVisitReasonsIfAbsent(db, canWrite: true), isFalse);
    expect(
      parseVisitReasonCatalog(
        await db.getSetting(AppDatabase.visitReasonTemplatesKey),
      ).reasons,
      isEmpty,
    );
  });

  test('missing currency defaults to HKD and a new code keeps amounts', () {
    expect(parseVisitReasonCatalog(null).currency, 'HKD');
    expect(visitReasonCurrencyChoices, contains('HKD'));
    expect(visitReasonCurrencyChoices.length, greaterThanOrEqualTo(10));
    final priced = parseVisitReasonCatalog(
      encodeVisitReasonCatalog(
        VisitReasonCatalog(
          currency: 'usd',
          reasons: amberVisitReasonSeed().reasons,
        ),
      ),
    );
    expect(priced.currency, 'USD');
    expect(
      resolveVisitReasonPrice(priced, reason: 'Physio-MSK', minutes: 60),
      1900,
    );
    expect(
      resolveVisitReasonPrice(priced, reason: 'Physio-WH', minutes: 120),
      3500,
    );
    expect(
      resolveVisitReasonPrice(priced, reason: 'Physio-MSK', minutes: 90),
      isNull,
    );
  });
}
