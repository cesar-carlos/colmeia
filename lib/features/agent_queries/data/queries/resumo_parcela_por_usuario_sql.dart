import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/queries/parcela_produto_vendido_detalhe_sql.dart';

/// Parcel resumo aggregated by sale user only (no payment method dimension).
///
/// Used for correct per-operator distinct sale counts and ticket averages
/// across multi-payment sales. Same inner slice as
/// `ResumoParcelaFormaPagamentoSql` for troco semantics.
///
/// The overview uses this aggregate for KPIs. A failed item excludes that
/// agent from the totals to avoid presenting incomplete counts as valid.
abstract final class ResumoParcelaPorUsuarioSql {
  static const String _queryHead =
      '''
    SELECT TOP ${AgentQueriesBoundedResultMaxRows.resumoParcelaPorUsuario}
      CodEmpresa,
      CodFilial,
      NomeUsuario,
      COUNT(DISTINCT Id) AS QtdVendas,
      SUM(ValorParcela - ValorTrocoParcela) AS ValorParcela
    FROM (
''';

  static const String _queryMiddleSelect = '''
      SELECT
        CodEmpresa,
        CodFilial,
        Id,
        Origem,
        GeraFinanceiro,
        PreVenda,
        DataVenda,
        NomeUsuario,
        ValorTrocoParcela,
        ValorParcela
      FROM (
''';

  static const String _queryTail = '''
      ) Detalhe
    ) ResumoParcelaPorUsuario
    WHERE DataVenda >= CAST(:dataVendaInicio AS DATE)
      AND DataVenda < DATEADD(day, 1, CAST(:dataVendaFim AS DATE))
      AND Origem = :origem
      AND GeraFinanceiro = :geraFinanceiro
      AND PreVenda = :preVenda
    GROUP BY
      CodEmpresa,
      CodFilial,
      NomeUsuario
    ORDER BY
      CodEmpresa,
      CodFilial,
      ValorParcela DESC
  ''';

  static const String query =
      _queryHead +
      _queryMiddleSelect +
      ParcelaProdutoVendidoDetalheSql
          .selectFromParcelLinesForOverviewAggregate +
      _queryTail;
}
