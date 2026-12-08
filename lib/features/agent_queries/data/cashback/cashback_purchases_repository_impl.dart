import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_execution.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_purchases_sql.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_result_mapper.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_row_reader.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';

class CashbackPurchasesRepositoryImpl implements CashbackPurchasesRepository {
  const CashbackPurchasesRepositoryImpl(this._execution);
  final CashbackQueryExecution _execution;
  @override
  Future<AppResult<CashbackPurchasesSummary>> loadSummary({
    required CashbackExecution execution,
    required CashbackPurchasesFilter filter,
  }) => _execution.run(
    execution: execution,
    indicator: CashbackIndicator.purchases,
    validationError: filter.validationError(),
    statement: () => CashbackPurchasesSql.summary(filter),
    maxRows: CashbackPurchasesSql.summaryLimit,
    decode: (response, sql) {
      final metadata = CashbackResultMapper.metadata(
        response,
        execution,
        CashbackIndicator.purchases,
        sql,
      );
      CashbackPurchaseTotals? total;
      final months = <CashbackPurchaseMonth>[];
      final keys = <String>{};
      for (final raw in response.rows) {
        final row = CashbackRowReader(raw);
        if (row.requiredInt('ResultCount') != response.rows.length) {
          throw const FormatException('Incomplete purchase summary');
        }
        final values = readTotals(row);
        final kind = row.text('Kind');
        if (kind == 'total' && total == null) {
          total = values;
        } else if (kind == 'month') {
          final year = row.requiredInt('Ano');
          final month = row.requiredInt('Mes');
          final date = DateTime.utc(year, month);
          if (month < 1 ||
              month > 12 ||
              date.isBefore(
                DateTime.utc(
                  filter.period.start.year,
                  filter.period.start.month,
                ),
              ) ||
              !date.isBefore(filter.period.endExclusive) ||
              !keys.add('$year/$month')) {
            throw const FormatException('Invalid purchase month');
          }
          months.add(
            CashbackPurchaseMonth(year: year, month: month, totals: values),
          );
        } else {
          throw const FormatException('Invalid purchase grouping');
        }
      }
      if (total == null ||
          months.fold<int>(0, (n, m) => n + m.totals.sales) != total.sales) {
        throw const FormatException('Missing purchase totals or months');
      }
      months.sort(
        (a, b) =>
            DateTime(a.year, a.month).compareTo(DateTime(b.year, b.month)),
      );
      return CashbackPurchasesSummary(
        metadata: metadata,
        totals: total,
        months: months,
      );
    },
  );
  static CashbackPurchaseTotals readTotals(CashbackRowReader r) {
    final totals = CashbackPurchaseTotals(
      sales: r.requiredInt('SalesCount'),
      amount: r.requiredNumber('SalesAmount'),
      customers: r.requiredInt('Customers'),
      identifiedSales: r.requiredInt('IdentifiedSales'),
      identifiedAmount: r.requiredNumber('IdentifiedAmount'),
      cashback: r.requiredNumber('CashbackAmount'),
      otherPayments: r.requiredNumber('OtherAmount'),
      unreconciledSales: r.requiredInt('UnreconciledSales'),
    );
    if (totals.sales < 0 ||
        totals.customers < 0 ||
        totals.identifiedSales < totals.customers ||
        totals.identifiedSales > totals.sales ||
        totals.unreconciledSales < 0 ||
        totals.unreconciledSales > totals.sales) {
      throw const FormatException('Invalid purchase counts');
    }
    return totals;
  }

  @override
  Future<AppResult<CashbackPageResult<CashbackSale>>> loadSales({
    required CashbackExecution execution,
    required CashbackSalesFilter filter,
  }) => _execution.run(
    execution: execution,
    indicator: CashbackIndicator.purchases,
    validationError: filter.validationError(),
    statement: () => CashbackPurchasesSql.sales(filter),
    maxRows: filter.page.size + 1,
    decode: (response, sql) {
      final ids = <int>{};
      return CashbackResultMapper.page(
        response,
        execution,
        CashbackIndicator.purchases,
        sql,
        filter.page,
        (r) {
          final branch = (
            companyId: r.requiredInt('CodEmpresa'),
            branchId: r.requiredInt('CodFilial'),
          );
          final id = r.requiredInt('CodProdutoVendido');
          final date = r.requiredDate('DataVenda');
          final day = DateTime.utc(date.year, date.month, date.day);
          if (branch != filter.purchases.branch ||
              !ids.add(id) ||
              day.isBefore(
                DateTime.utc(
                  filter.purchases.period.start.year,
                  filter.purchases.period.start.month,
                  filter.purchases.period.start.day,
                ),
              ) ||
              !day.isBefore(filter.purchases.period.endExclusive)) {
            throw const FormatException('Sale outside scope or duplicated');
          }
          return CashbackSale(
            branch: branch,
            saleId: id,
            date: date,
            customerId: r.integer('CodCliente'),
            customerName: r.text('NomeCliente'),
            amount: r.requiredNumber('ValorLiquido'),
            cashback: r.requiredNumber('CashbackAmount'),
            otherPayments: r.requiredNumber('OtherAmount'),
          );
        },
      );
    },
  );
}
