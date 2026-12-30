import 'dart:convert';

/// Empty network results are never persisted as reusable facts.
List<Map<String, dynamic>> decodeAgentQueryFactRows(List<int> bytes) {
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! List<dynamic> || decoded.isEmpty) {
    throw const FormatException('Expected a non-empty list of cached facts');
  }
  return decoded.cast<Map<String, dynamic>>();
}
