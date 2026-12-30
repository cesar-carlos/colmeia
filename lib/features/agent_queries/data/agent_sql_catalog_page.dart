import 'package:colmeia/features/agent_queries/data/agent_queries_sql_row_map_reader.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';

/// Catalogs using Tot LEFT JOIN Numbered return one total-only row when
/// the requested window is empty. All other rows must be complete items.
abstract final class AgentSqlCatalogPage {
  static final List<String> _totalKeys =
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle(
        'TotalCount',
      );

  static final List<String> _companyKeys =
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle(
        'CodEmpresa',
      );
  static final List<String> _branchKeys =
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle(
        'CodFilial',
      );
  static final List<String> _rowNumberKeys =
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle(
        'Rn',
      );

  static int _integer(Map<String, dynamic> row, List<String> keys) {
    final raw = AgentQueriesSqlRowMapReader.lookupFirst(row, keys);
    if (raw is int) return raw;
    if (raw is num && (!raw.isFinite || raw != raw.truncate())) {
      throw FormatException('Expected an integer ${keys.first}');
    }
    return AgentQueriesSqlRowMapReader.readRequiredInt(row, keys);
  }

  static int readTotalCount(Map<String, dynamic> row) =>
      _integer(row, _totalKeys);

  static ({List<T> items, int totalCount}) map<T>({
    required AgentSqlExecutionResult result,
    required int offset,
    required int pageSize,
    required T Function(Map<String, dynamic>) item,
    String? branchItemId,
    List<String> additionalTotalKeys = const [],
  }) {
    final rows = result.rows;
    final returned = result.pagination?.returnedRows;
    if (rows.isEmpty ||
        result.rowCount != rows.length ||
        (returned != null && returned != rows.length)) {
      throw const FormatException('Missing or inconsistent catalog rows');
    }
    final total = readTotalCount(rows.first);
    if (total < 0) throw const FormatException('Negative catalog TotalCount');

    if (offset >= total) {
      if (rows.length != 1 ||
          rows.single.entries.any(
            (field) =>
                field.value != null &&
                !_totalKeys.contains(field.key) &&
                !additionalTotalKeys.contains(field.key),
          )) {
        throw const FormatException(
          'Expected one empty catalog row with TotalCount',
        );
      }
      return (items: <T>[], totalCount: total);
    }

    final expected = (total - offset).clamp(1, pageSize);
    if (rows.length != expected) {
      throw const FormatException('Catalog page does not match TotalCount');
    }
    // The same product can occur in several branches. Match the identity
    // used by the progressive loader without dropping any invalid row.
    final idKeys = branchItemId == null
        ? null
        : AgentQueriesSqlRowMapReader.keysCodEmpresaStyle(branchItemId);
    final seen = <(int, int, int)>{};
    final items = List<T>.generate(rows.length, (index) {
      final row = rows[index];
      if (index != 0 && readTotalCount(row) != total) {
        throw const FormatException('Inconsistent catalog TotalCount');
      }
      if (idKeys != null) {
        final company = _integer(row, _companyKeys);
        final branch = _integer(row, _branchKeys);
        final id = _integer(row, idKeys);
        if (company <= 0 ||
            branch < 0 ||
            id <= 0 ||
            !seen.add((company, branch, id))) {
          throw const FormatException('Invalid or duplicate report item');
        }
        if (_rowNumberKeys.any(row.containsKey) &&
            _integer(row, _rowNumberKeys) != offset + index + 1) {
          throw const FormatException('Unexpected report row number');
        }
      }
      return item(row);
    }, growable: false);
    return (items: items, totalCount: total);
  }
}
