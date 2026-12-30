import 'package:colmeia/features/agent_queries/data/agent_queries_sql_row_map_reader.dart';
import 'package:colmeia/features/agent_queries/data/agent_sql_catalog_page.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/notas_entrada_filter.dart';

/// Catalog-wide count and purchase total from the shared `Tot` CTE.
abstract final class NotasEntradaSqlPageTotals {
  // SQL limits the window to pageSize. Leave one row of headroom so a
  // full page is distinguishable from a truncated transport response.
  static int transportMaxRows(int pageSize) => pageSize + 1;

  static final List<String> _amountKeys =
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle(
        'TotalValorCompra',
      );

  static int readTotalCount(Map<String, dynamic> row) =>
      AgentSqlCatalogPage.readTotalCount(row);

  static double readTotalValorCompra(Map<String, dynamic> row) {
    final value = AgentQueriesSqlRowMapReader.readRequiredDouble(
      row,
      _amountKeys,
    );
    if (!value.isFinite) {
      throw const FormatException('Invalid TotalValorCompra');
    }
    return value;
  }

  static ({List<T> items, int totalCount, double totalValorCompra}) map<T>({
    required AgentSqlExecutionResult result,
    required NotasEntradaFilter filter,
    required String idColumn,
    required T Function(Map<String, dynamic>) item,
  }) {
    final page = AgentSqlCatalogPage.map(
      result: result,
      offset: filter.offset,
      pageSize: filter.pageSize,
      branchItemId: idColumn,
      additionalTotalKeys: _amountKeys,
      item: item,
    );
    // The amount covers the entire filtered set, including on an empty
    // page beyond the last item. Never sum just the visible page.
    final amount = readTotalValorCompra(result.rows.first);
    if ((page.totalCount == 0 && amount != 0) ||
        result.rows.skip(1).any((row) => readTotalValorCompra(row) != amount)) {
      throw const FormatException('Inconsistent TotalValorCompra');
    }
    return (
      items: page.items,
      totalCount: page.totalCount,
      totalValorCompra: amount,
    );
  }
}
