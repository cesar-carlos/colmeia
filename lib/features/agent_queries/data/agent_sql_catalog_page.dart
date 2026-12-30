import 'package:colmeia/features/agent_queries/data/agent_queries_sql_row_map_reader.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';

/// Catalogs using Tot LEFT JOIN Numbered return one total-only row when
/// the requested window is empty. All other rows must be complete items.
abstract final class AgentSqlCatalogPage {
  static final List<String> _totalKeys =
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle(
        'TotalCount',
      );

  static int _total(Map<String, dynamic> row) {
    final raw = AgentQueriesSqlRowMapReader.lookupFirst(row, _totalKeys);
    if (raw is num && (!raw.isFinite || raw != raw.truncate())) {
      throw const FormatException('Expected an integer TotalCount');
    }
    return AgentQueriesSqlRowMapReader.readRequiredInt(row, _totalKeys);
  }

  static ({List<T> items, int totalCount}) map<T>({
    required AgentSqlExecutionResult result,
    required int offset,
    required int pageSize,
    required T Function(Map<String, dynamic>) item,
  }) {
    final rows = result.rows;
    final returned = result.pagination?.returnedRows;
    if (rows.isEmpty ||
        result.rowCount != rows.length ||
        (returned != null && returned != rows.length)) {
      throw const FormatException('Missing or inconsistent catalog rows');
    }
    final total = _total(rows.first);
    if (total < 0) throw const FormatException('Negative catalog TotalCount');

    if (offset >= total) {
      if (rows.length != 1 ||
          rows.single.entries.any(
            (field) => !_totalKeys.contains(field.key) && field.value != null,
          )) {
        throw const FormatException(
          'Expected one empty catalog row with TotalCount',
        );
      }
      return (items: <T>[], totalCount: total);
    }

    final expected = (total - offset).clamp(1, pageSize);
    if (rows.length != expected ||
        rows.skip(1).any((row) => _total(row) != total)) {
      throw const FormatException('Catalog page does not match TotalCount');
    }
    return (items: rows.map(item).toList(growable: false), totalCount: total);
  }
}
