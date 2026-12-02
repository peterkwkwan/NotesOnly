import 'dart:convert';

import 'database.dart';

/// Amber Health. Seed this org only, and only when the settings key is absent.
const amberHealthOrgId = '3zQ3VVBA2ZssRYltwpwR';

/// Codes offered under Practice settings → General. Amounts are not converted.
const visitReasonCurrencyChoices = <String>[
  'USD',
  'EUR',
  'GBP',
  'JPY',
  'CNY',
  'HKD',
  'SGD',
  'AUD',
  'CAD',
  'CHF',
  'INR',
  'KRW',
  'TWD',
  'THB',
  'MYR',
];

const visitReasonCurrencyNames = <String, String>{
  'USD': 'US dollar',
  'EUR': 'Euro',
  'GBP': 'British pound',
  'JPY': 'Japanese yen',
  'CNY': 'Chinese yuan',
  'HKD': 'Hong Kong dollar',
  'SGD': 'Singapore dollar',
  'AUD': 'Australian dollar',
  'CAD': 'Canadian dollar',
  'CHF': 'Swiss franc',
  'INR': 'Indian rupee',
  'KRW': 'South Korean won',
  'TWD': 'New Taiwan dollar',
  'THB': 'Thai baht',
  'MYR': 'Malaysian ringgit',
};

String visitReasonCurrencyLabel(String code) {
  final name = visitReasonCurrencyNames[code];
  if (name == null || name.isEmpty) return code;
  return '$code · $name';
}

/// One clinic visit reason. [prices] and each override map omit lengths with no amount.
class VisitReasonTemplate {
  const VisitReasonTemplate({
    required this.id,
    required this.name,
    required this.prices,
    required this.overrides,
  });

  final String id;
  final String name;

  /// Minutes -> whole units of the catalog currency.
  final Map<int, int> prices;

  /// Practitioner uid -> minutes -> whole units. A cell replaces [prices].
  final Map<String, Map<int, int>> overrides;
}

class VisitReasonCatalog {
  const VisitReasonCatalog({this.currency = 'HKD', this.reasons = const []});

  final String currency;
  final List<VisitReasonTemplate> reasons;

  List<String> get names => [for (final reason in reasons) reason.name];
}

/// Amber's two labels. Ids are fixed so two devices write the same JSON.
VisitReasonCatalog amberVisitReasonSeed() {
  return const VisitReasonCatalog(
    reasons: [
      VisitReasonTemplate(
        id: 'amber-physio-msk',
        name: 'Physio-MSK',
        prices: {30: 1400, 45: 1650, 60: 1900},
        overrides: <String, Map<int, int>>{},
      ),
      VisitReasonTemplate(
        id: 'amber-physio-wh',
        name: 'Physio-WH',
        prices: {30: 1200, 45: 1480, 60: 1750, 90: 2960, 120: 3500},
        overrides: <String, Map<int, int>>{},
      ),
    ],
  );
}

/// Practitioner cell, else clinic cell, else no price. Does not snap [minutes].
int? resolveVisitReasonPrice(
  VisitReasonCatalog catalog, {
  required String reason,
  required int minutes,
  String practitionerUid = '',
}) {
  final label = reason.trim();
  if (label.isEmpty) return null;
  VisitReasonTemplate? match;
  for (final row in catalog.reasons) {
    if (row.name == label) {
      match = row;
      break;
    }
  }
  if (match == null) return null;
  final uid = practitionerUid.trim();
  if (uid.isNotEmpty) {
    final over = match.overrides[uid];
    if (over != null && over.containsKey(minutes)) return over[minutes];
  }
  if (match.prices.containsKey(minutes)) return match.prices[minutes];
  return null;
}

/// Null when the catalog can be saved.
String? visitReasonCatalogError(VisitReasonCatalog catalog) {
  final seen = <String>{};
  for (final row in catalog.reasons) {
    final name = row.name.trim();
    if (name.isEmpty) return 'Visit reason name cannot be empty';
    if (!seen.add(name)) return 'Visit reason names must be unique';
  }
  return null;
}

VisitReasonCatalog parseVisitReasonCatalog(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return const VisitReasonCatalog();
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) return const VisitReasonCatalog();
    final currencyRaw = (decoded['currency'] as String?)?.trim() ?? '';
    final currency = currencyRaw.isEmpty ? 'HKD' : currencyRaw.toUpperCase();
    final list = decoded['reasons'];
    if (list is! List) return VisitReasonCatalog(currency: currency);
    final reasons = <VisitReasonTemplate>[];
    for (final item in list) {
      if (item is! Map) continue;
      final name = (item['name'] as String?)?.trim() ?? '';
      if (name.isEmpty) continue;
      var id = (item['id'] as String?)?.trim() ?? '';
      if (id.isEmpty) id = name;
      reasons.add(
        VisitReasonTemplate(
          id: id,
          name: name,
          prices: _prices(item['prices']),
          overrides: _overrides(item['overrides']),
        ),
      );
    }
    return VisitReasonCatalog(currency: currency, reasons: reasons);
  } catch (_) {
    return const VisitReasonCatalog();
  }
}

String encodeVisitReasonCatalog(VisitReasonCatalog catalog) {
  final trimmed = catalog.currency.trim().toUpperCase();
  final currency = trimmed.isEmpty ? 'HKD' : trimmed;
  return jsonEncode({
    'currency': currency,
    'reasons': [for (final row in catalog.reasons) _reasonJson(row)],
  });
}

Map<String, Object> _reasonJson(VisitReasonTemplate row) {
  final overrides = <String, Map<String, int>>{};
  for (final entry in row.overrides.entries) {
    final prices = _priceJson(entry.value);
    if (prices.isEmpty) continue;
    overrides[entry.key] = prices;
  }
  return <String, Object>{
    'id': row.id,
    'name': row.name.trim(),
    'prices': _priceJson(row.prices),
    if (overrides.isNotEmpty) 'overrides': overrides,
  };
}

Future<void> setVisitReasonTemplates(
  AppDatabase db,
  VisitReasonCatalog catalog,
) {
  return db.setSetting(
    AppDatabase.visitReasonTemplatesKey,
    encodeVisitReasonCatalog(catalog),
  );
}

/// Writes the Amber seed when this device may edit practice settings.
/// A present key, including an empty list, is left alone.
Future<bool> seedAmberVisitReasonsIfAbsent(
  AppDatabase db, {
  required bool canWrite,
}) async {
  if (!canWrite) return false;
  final orgId = await db.getSetting(AppDatabase.activeOrgIdKey);
  if (orgId != amberHealthOrgId) return false;
  final existing = await db.getSetting(AppDatabase.visitReasonTemplatesKey);
  if (existing != null) return false;
  await setVisitReasonTemplates(db, amberVisitReasonSeed());
  return true;
}

Map<int, int> _prices(Object? raw) {
  if (raw is! Map) return {};
  final out = <int, int>{};
  for (final entry in raw.entries) {
    final minutes = int.tryParse(entry.key.toString());
    if (minutes == null ||
        !AppDatabase.appointmentDurationChoices.contains(minutes)) {
      continue;
    }
    final amount = _amount(entry.value);
    if (amount == null) continue;
    out[minutes] = amount;
  }
  return out;
}

Map<String, Map<int, int>> _overrides(Object? raw) {
  if (raw is! Map) return {};
  final out = <String, Map<int, int>>{};
  for (final entry in raw.entries) {
    final uid = entry.key.toString().trim();
    if (uid.isEmpty) continue;
    final prices = _prices(entry.value);
    if (prices.isEmpty) continue;
    out[uid] = prices;
  }
  return out;
}

int? _amount(Object? raw) {
  if (raw is int) return raw >= 0 ? raw : null;
  if (raw is num && raw == raw.roundToDouble()) {
    final n = raw.toInt();
    return n >= 0 ? n : null;
  }
  if (raw is String) {
    final n = int.tryParse(raw.trim());
    if (n != null && n >= 0) return n;
  }
  return null;
}

Map<String, int> _priceJson(Map<int, int> prices) {
  final out = <String, int>{};
  for (final minutes in AppDatabase.appointmentDurationChoices) {
    final amount = prices[minutes];
    if (amount == null || amount < 0) continue;
    out['$minutes'] = amount;
  }
  return out;
}
