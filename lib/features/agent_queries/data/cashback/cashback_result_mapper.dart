import 'package:colmeia/features/agent_queries/data/cashback/cashback_row_reader.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_sql.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_catalog.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_results.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';

abstract final class CashbackResultMapper {
  static CashbackMetadata metadata(
    AgentSqlExecutionResult response,
    CashbackExecution execution,
    CashbackIndicator indicator,
    CashbackSqlStatement sql,
  ) {
    if (response.rows.isEmpty) {
      throw const FormatException('Missing cashback result metadata');
    }
    final row = CashbackRowReader(response.rows.first);
    return CashbackMetadata(
      indicator: indicator,
      userId: execution.userId,
      agentId: execution.agentId,
      referenceDate: row.requiredDate('ReferenceDate'),
      collectedAt: row.requiredDate('CollectedAt'),
      effectiveParameters: sql.parameters,
    );
  }

  static CashbackSummary summary(
    AgentSqlExecutionResult response,
    CashbackExecution execution,
    CashbackIndicator indicator,
    CashbackSqlStatement sql,
    CashbackScope scope, {
    Set<CashbackReviewReason>? reviewReasons,
  }) {
    final meta = metadata(response, execution, indicator, sql);
    final descriptor = CashbackCatalog.describe(indicator);
    final rows = <CashbackSummaryRow>[];
    for (final raw in response.rows) {
      final row = CashbackRowReader(raw);
      final grouping = row.text('GroupingKind');
      if (grouping == null) continue;
      final kind = CashbackGrouping.values
          .where((g) => g.name == grouping)
          .firstOrNull;
      if (kind == null) {
        throw const FormatException('Invalid cashback grouping');
      }
      final company = row.integer('CodEmpresa');
      final branch = row.integer('CodFilial');
      if ((company == null) != (branch == null)) {
        throw const FormatException('Incomplete cashback branch');
      }
      if (company != null &&
          !scope.branches.contains((companyId: company, branchId: branch!))) {
        throw const FormatException(
          'Cashback result outside requested branch scope',
        );
      }
      final metrics = <CashbackMetric, num?>{};
      for (final metric in descriptor.metrics) {
        final value = row.number(metric.name);
        if (value == null &&
            metric != CashbackMetric.minDays &&
            metric != CashbackMetric.maxDays) {
          throw FormatException('Missing cashback metric: ${metric.name}');
        }
        if (value != null &&
            CashbackCatalog.unit(metric) == CashbackUnit.count &&
            (value < 0 || value != value.toInt())) {
          throw const FormatException('Invalid cashback count');
        }
        metrics[metric] = value;
      }
      rows.add(
        CashbackSummaryRow(
          grouping: kind,
          branch: company == null
              ? null
              : (companyId: company, branchId: branch!),
          year: row.integer('Ano'),
          month: row.integer('Mes'),
          category: row.text('Category'),
          metrics: metrics,
        ),
      );
    }
    if (indicator == CashbackIndicator.situations ||
        indicator == CashbackIndicator.reviewSummary) {
      for (final branch in <CashbackBranch?>[null, ...scope.branches]) {
        final categories = indicator == CashbackIndicator.situations
            ? [
                'PENDENTE',
                'BLOQUEADO',
                'DISPONIVEL',
                'RESGATADO',
                'CANCELADO',
                'EXPIRADO',
                'UNKNOWN',
              ]
            : (reviewReasons == null || reviewReasons.isEmpty
                      ? CashbackReviewReason.values
                      : reviewReasons)
                  .map((r) => r.name)
                  .toList();
        for (final category in categories) {
          if (rows.any((r) => r.branch == branch && r.category == category)) {
            continue;
          }
          rows.add(
            CashbackSummaryRow(
              grouping: branch == null
                  ? CashbackGrouping.total
                  : CashbackGrouping.branch,
              branch: branch,
              category: category,
              metrics: {for (final m in descriptor.metrics) m: 0},
            ),
          );
        }
      }
    }
    for (final branch in scope.branches) {
      if (indicator == CashbackIndicator.situations ||
          indicator == CashbackIndicator.reviewSummary) {
        break;
      }
      if (rows.any(
        (r) => r.grouping == CashbackGrouping.branch && r.branch == branch,
      )) {
        continue;
      }
      rows.add(
        CashbackSummaryRow(
          grouping: CashbackGrouping.branch,
          branch: branch,
          metrics: {
            for (final metric in descriptor.metrics)
              metric:
                  metric == CashbackMetric.minDays ||
                      metric == CashbackMetric.maxDays
                  ? null
                  : 0,
          },
        ),
      );
    }
    return CashbackSummary(metadata: meta, rows: rows);
  }

  static CashbackPageResult<T> page<T>(
    AgentSqlExecutionResult response,
    CashbackExecution execution,
    CashbackIndicator indicator,
    CashbackSqlStatement sql,
    CashbackPage page,
    T Function(CashbackRowReader) decode,
  ) {
    final meta = metadata(response, execution, indicator, sql);
    final count = CashbackRowReader(response.rows.first)
        .requiredInt('TotalCount');
    if (count < 0) throw const FormatException('Negative cashback total');
    final items = <T>[];
    for (final raw in response.rows) {
      final row = CashbackRowReader(raw);
      if (row.requiredInt('TotalCount') != count) {
        throw const FormatException('Inconsistent cashback total');
      }
      final rn = row.integer('Rn');
      if (rn == null) continue;
      if (rn != page.startRow + items.length) {
        throw const FormatException('Non-contiguous cashback page');
      }
      items.add(decode(row));
    }
    final expected = (count - (page.startRow - 1)).clamp(0, page.size);
    if (items.length != expected) {
      throw const FormatException('Incomplete cashback page');
    }
    return CashbackPageResult(
      metadata: meta,
      items: items,
      totalCount: count,
      page: page,
    );
  }

  static CashbackCustomer customer(CashbackRowReader row) => CashbackCustomer(
    branch: (
      companyId: row.requiredInt('CodEmpresa'),
      branchId: row.requiredInt('CodFilial'),
    ),
    customerId: row.integer('CodCliente'),
    name: row.text('NomeCliente'),
    nextExpiry: row.requiredDate('ProximoVencimento'),
    nextExpiryAmount: row.requiredNumber('ValorNoProximoVencimento'),
    windowAmount: row.requiredNumber('ValorAVencerNaJanela'),
    expiringItems: row.requiredInt('ItensAVencer'),
    hasMobile: switch (row.requiredInt('TemCelular')) {
      0 => false,
      1 => true,
      _ => throw const FormatException('Invalid mobile indicator'),
    },
  );

  static CashbackReviewItem reviewItem(CashbackRowReader row) =>
      CashbackReviewItem(
        branch: (
          companyId: row.requiredInt('CodEmpresa'),
          branchId: row.requiredInt('CodFilial'),
        ),
        cashbackId: row.requiredInt('CodCashback'),
        item: row.requiredInt('Item'),
        reason:
            CashbackReviewReason.values
                .where((r) => r.name == row.text('Motivo'))
                .firstOrNull ??
            (throw const FormatException('Unknown review reason')),
        releaseDate: row.date('DataLiberacao'),
        expiryDate: row.date('DataValidade'),
        balance: row.number('SaldoConciliado'),
      );
}
