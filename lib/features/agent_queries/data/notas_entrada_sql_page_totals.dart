import 'package:colmeia/features/agent_queries/data/agent_queries_sql_row_map_reader.dart';

/// Catalog-wide count and purchase total from the shared `Tot` CTE.
abstract final class NotasEntradaSqlPageTotals {
  // SQL limits the window to pageSize. Leave one row of headroom so a
  // full page is distinguishable from a truncated transport response.
  static int transportMaxRows(int pageSize) => pageSize + 1;

  static const int emptyCount = 0;
  static const double emptyValorCompra = 0;

  static int readTotalCount(Map<String, dynamic> row) {
    return AgentQueriesSqlRowMapReader.readRequiredInt(
      row,
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle('TotalCount'),
    );
  }

  static double readTotalValorCompra(Map<String, dynamic> row) {
    return AgentQueriesSqlRowMapReader.readRequiredDouble(
      row,
      AgentQueriesSqlRowMapReader.keysCodEmpresaStyle('TotalValorCompra'),
    );
  }
}
