/// Strict bridge-row decoding. Missing fields are not silently treated as zero.
class CashbackRowReader {
  CashbackRowReader(Map<String, dynamic> row)
    : _row = {for (final e in row.entries) e.key.toLowerCase(): e.value};
  final Map<String, dynamic> _row;
  Object? value(String key) {
    if (!_row.containsKey(key.toLowerCase())) {
      throw FormatException('Missing cashback field: $key');
    }
    return _row[key.toLowerCase()];
  }

  num? number(String key) {
    final raw = value(key);
    if (raw == null) return null;
    final n = raw is num
        ? raw
        : raw is String
        ? num.tryParse(raw)
        : null;
    if (n == null || !n.isFinite) {
      throw FormatException('Invalid cashback number: $key');
    }
    return n;
  }

  num requiredNumber(String key) =>
      number(key) ?? (throw FormatException('Null cashback number: $key'));
  int? integer(String key) {
    final n = number(key);
    if (n == null) return null;
    if (n != n.toInt()) {
      throw FormatException('Non-integer cashback field: $key');
    }
    return n.toInt();
  }

  int requiredInt(String key) =>
      integer(key) ?? (throw FormatException('Null cashback integer: $key'));
  String? text(String key) {
    final raw = value(key);
    if (raw == null || raw is String) return raw as String?;
    throw FormatException('Invalid cashback text: $key');
  }

  DateTime? date(String key) {
    final raw = value(key);
    if (raw == null) return null;
    final parsed = raw is DateTime
        ? raw
        : raw is String
        ? DateTime.tryParse(raw)
        : null;
    if (parsed == null) throw FormatException('Invalid cashback date: $key');
    return parsed;
  }

  DateTime requiredDate(String key) =>
      date(key) ?? (throw FormatException('Null cashback date: $key'));
}
