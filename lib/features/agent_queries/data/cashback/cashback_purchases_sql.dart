import 'package:colmeia/features/agent_queries/data/cashback/cashback_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/parcela_produto_vendido_detalhe_sql.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';

/// Read-only sales/parcel/vale report. No Customizado dependencies.
/// Change allocation uses the same expression as payment-method reports.
/// Payments are grouped before joining sale values to avoid duplicate revenue.
abstract final class CashbackPurchasesSql {
  static const summaryLimit = 402;
  static Map<String, Object?> parameters(CashbackPurchasesFilter filter) {
    String date(DateTime d) => d.toIso8601String().substring(0, 10);
    return {
      'company': filter.branch.companyId,
      'branch': filter.branch.branchId,
      'start': date(filter.period.start),
      'endExclusive': date(filter.period.endExclusive),
    };
  }

  static const _base =
      '''
WITH SalesScope AS (
 SELECT pv.CodEmpresa,pv.CodFilial,pv.CodProdutoVendido,pv.DataVenda,
        CASE WHEN pv.CodCliente > 0 THEN pv.CodCliente ELSE NULL END AS CodCliente,
        pv.NomeCliente,pv.ValorLiquido,pv.CodOrigem,tos.GeraFinanceiro
 FROM ProdutoVendido pv
 JOIN TipoOperacaoSaida tos ON tos.CodEmpresa=pv.CodEmpresa AND tos.CodTipoOperacaoSaida=pv.CodTipoOperacaoSaida
 WHERE pv.CodEmpresa=:company AND pv.CodFilial=:branch
   AND pv.DataVenda>=CAST(:start AS DATE) AND pv.DataVenda<CAST(:endExclusive AS DATE)
   AND pv.PreVenda='N' AND tos.GeraFinanceiro='S'
   AND EXISTS (SELECT 1 FROM ParcelaProdutoVendido p
     JOIN Vale v ON v.CodEmpresa=p.CodEmpresa AND v.CodVale=p.CodVale
     WHERE p.CodEmpresa=pv.CodEmpresa AND p.CodProdutoVendido=pv.CodProdutoVendido AND v.Origem='CB')
), ParcelTotals AS (
 SELECT p.CodEmpresa,p.CodProdutoVendido,SUM(p.ValorParcela) AS ValorTotalParcelas,
 SUM(CASE WHEN p.TipoForma IN ('DH','CH','VL','PX','PIX') THEN p.ValorParcela ELSE 0 END) AS ValorTotalParcelasRateioTroco
 FROM ParcelaProdutoVendido p JOIN SalesScope s ON s.CodEmpresa=p.CodEmpresa AND s.CodProdutoVendido=p.CodProdutoVendido
 GROUP BY p.CodEmpresa,p.CodProdutoVendido
), ChangeTotals AS (
 SELECT t.CodEmpresa,t.CodProdutoVendido,SUM(t.Valor) AS Amount
 FROM ProdutoVendidoTrocoFormaPagamento t JOIN SalesScope s ON s.CodEmpresa=t.CodEmpresa AND s.CodProdutoVendido=t.CodProdutoVendido
 GROUP BY t.CodEmpresa,t.CodProdutoVendido
), VoucherChange AS (
 SELECT v.CodEmpresa,v.CodOrigem,SUM(v.Valor) AS Amount FROM Vale v
 WHERE v.Origem='OB' AND EXISTS (SELECT 1 FROM SalesScope s WHERE s.CodEmpresa=v.CodEmpresa AND s.CodOrigem=v.CodOrigem)
 GROUP BY v.CodEmpresa,v.CodOrigem
), PaymentLines AS (
 SELECT p.CodEmpresa,p.CodProdutoVendido,p.TipoForma,p.ValorParcela,
 COALESCE(SUBSTRING(p.GeraFinanceiro,1,1),s.GeraFinanceiro) AS Financial,
 CASE WHEN EXISTS (SELECT 1 FROM Vale v WHERE v.CodEmpresa=p.CodEmpresa AND v.CodVale=p.CodVale AND v.Origem='CB') THEN 1 ELSE 0 END AS IsCashback,
 t.ValorTotalParcelas,t.ValorTotalParcelasRateioTroco,
 COALESCE(c.Amount,0)+COALESCE(v.Amount,0) AS ValorTotalTrocoVenda
 FROM ParcelaProdutoVendido p JOIN SalesScope s ON s.CodEmpresa=p.CodEmpresa AND s.CodProdutoVendido=p.CodProdutoVendido
 JOIN ParcelTotals t ON t.CodEmpresa=p.CodEmpresa AND t.CodProdutoVendido=p.CodProdutoVendido
 LEFT JOIN ChangeTotals c ON c.CodEmpresa=p.CodEmpresa AND c.CodProdutoVendido=p.CodProdutoVendido
 LEFT JOIN VoucherChange v ON v.CodEmpresa=s.CodEmpresa AND v.CodOrigem=s.CodOrigem
), NetLines AS (
 SELECT det.*, det.ValorParcela - (${ParcelaProdutoVendidoDetalheSql.trocoExpression}) AS NetAmount
 FROM PaymentLines det
), Payments AS (
 SELECT CodEmpresa,CodProdutoVendido,
 SUM(CASE WHEN IsCashback=1 THEN NetAmount ELSE 0 END) AS CashbackAmount,
 SUM(CASE WHEN IsCashback=0 THEN NetAmount ELSE 0 END) AS OtherAmount
 FROM NetLines WHERE Financial='S' GROUP BY CodEmpresa,CodProdutoVendido
), Sales AS (
 SELECT s.*,p.CashbackAmount,p.OtherAmount FROM SalesScope s
 JOIN Payments p ON p.CodEmpresa=s.CodEmpresa AND p.CodProdutoVendido=s.CodProdutoVendido
 WHERE p.CashbackAmount>0
)
''';
  static const _metrics = '''
COUNT(*) AS SalesCount, COALESCE(SUM(s.ValorLiquido),0) AS SalesAmount,
 COUNT(DISTINCT s.CodCliente) AS Customers,
 COALESCE(SUM(CASE WHEN s.CodCliente IS NOT NULL THEN 1 ELSE 0 END),0) AS IdentifiedSales,
 COALESCE(SUM(CASE WHEN s.CodCliente IS NOT NULL THEN s.ValorLiquido ELSE 0 END),0) AS IdentifiedAmount,
 COALESCE(SUM(s.CashbackAmount),0) AS CashbackAmount, COALESCE(SUM(s.OtherAmount),0) AS OtherAmount,
 COALESCE(SUM(CASE WHEN ABS(s.ValorLiquido-s.CashbackAmount-s.OtherAmount)>0.01 THEN 1 ELSE 0 END),0) AS UnreconciledSales''';
  static CashbackSqlStatement summary(CashbackPurchasesFilter filter) =>
      CashbackSqlStatement('''
$_base, Groups AS (
 SELECT 'total' AS Kind,CAST(NULL AS INTEGER) AS Ano,CAST(NULL AS INTEGER) AS Mes,$_metrics FROM Sales s
 UNION ALL
 SELECT 'month',YEAR(s.DataVenda),MONTH(s.DataVenda),$_metrics FROM Sales s GROUP BY YEAR(s.DataVenda),MONTH(s.DataVenda)
)
SELECT g.*,COUNT(*) OVER() AS ResultCount,CAST(CURRENT_TIMESTAMP AS DATE) AS ReferenceDate,CURRENT_TIMESTAMP AS CollectedAt
FROM Groups g ORDER BY Kind,Ano,Mes
''', parameters(filter));
  static CashbackSqlStatement sales(CashbackSalesFilter filter) {
    final sort = switch (filter.sort) {
      CashbackSaleSort.date => 'DataVenda',
      CashbackSaleSort.saleId => 'CodProdutoVendido',
      CashbackSaleSort.customer => 'NomeCliente',
      CashbackSaleSort.amount => 'ValorLiquido',
      CashbackSaleSort.cashback => 'CashbackAmount',
    };
    final direction = filter.direction == CashbackSortDirection.ascending
        ? 'ASC'
        : 'DESC';
    final search = filter.search
        .trim()
        .replaceAll('!', '!!')
        .replaceAll('%', '!%')
        .replaceAll('_', '!_');
    return CashbackSqlStatement(
      '''
$_base, Filtered AS (
 SELECT * FROM Sales WHERE (:emptySearch=1 OR NomeCliente LIKE :search ESCAPE '!' OR CAST(CodProdutoVendido AS VARCHAR(30)) LIKE :search ESCAPE '!' OR CAST(CodCliente AS VARCHAR(30)) LIKE :search ESCAPE '!')
), Numbered AS (
 SELECT *,ROW_NUMBER() OVER(ORDER BY CASE WHEN $sort IS NULL THEN 1 ELSE 0 END,$sort $direction,CodEmpresa,CodFilial,CodProdutoVendido) AS Rn FROM Filtered
), Totals AS (SELECT COUNT(*) AS TotalCount FROM Filtered)
SELECT n.*,t.TotalCount,CAST(CURRENT_TIMESTAMP AS DATE) AS ReferenceDate,CURRENT_TIMESTAMP AS CollectedAt
FROM Totals t LEFT JOIN Numbered n ON n.Rn BETWEEN :firstRow AND :lastRow ORDER BY n.Rn
''',
      {
        ...parameters(filter.purchases),
        'emptySearch': search.isEmpty ? 1 : 0,
        'search': '%$search%',
        'firstRow': filter.page.startRow,
        'lastRow': filter.page.endRow,
      },
    );
  }
}
