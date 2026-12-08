import 'package:colmeia/features/agent_queries/domain/cashback/cashback_filters.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_query.dart';

class CashbackSqlStatement {
  CashbackSqlStatement(this.sql, Map<String, Object?> parameters)
    : parameters = Map.unmodifiable(parameters);
  final String sql;
  final Map<String, Object?> parameters;
}

/// SQL Anywhere 16 read-only queries. Dependencies: Customizado.Cashback,
/// Customizado.CashbackMovimento, Customizado.CashbackValeSaldo and Cliente.
/// Each indicator only references its declared dependencies. Scope pairs and
/// inputs are bound; no SQL supplied by the caller is accepted.
abstract final class CashbackSql {
  /// Large materialized budgets can trigger automatic streaming in the agent.
  /// Hitting this cap is rejected by the shared completeness guard, never
  /// interpreted as a complete summary. Restrict scope/period in that case.
  static const int summaryMaxRows = 400;

  /// One spare row prevents a valid maximum-sized summary from being mistaken
  /// for truncation. Distinct totals remain independent SQL aggregations.
  static int summaryRowLimit(CashbackSummaryQuery query) {
    final branchesAndTotal = query.scope.branches.length + 1;
    final period = switch (query) {
      CashbackFlowQuery(:final filter) ||
      CashbackExpiryEstimateQuery(:final filter) => filter.period,
      CashbackCohortQuery(:final filter) => filter.history.period,
      _ => null,
    };
    final groups = switch (query) {
      CashbackSituationsQuery() => 7,
      CashbackReviewQuery(:final filter) =>
        filter.reasons.isEmpty
            ? CashbackReviewReason.values.length
            : filter.reasons.length,
      _ =>
        period == null
            ? 1
            : (period.end.year - period.start.year) * 12 +
                  period.end.month -
                  period.start.month +
                  2,
    };
    return (branchesAndTotal * groups + 1).clamp(2, summaryMaxRows);
  }

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _prefix(
    CashbackScope scope,
    Map<String, Object?> params, {
    CashbackPeriod? period,
    int days = 7,
  }) {
    final pairs = scope.branches.toList()
      ..sort((a, b) {
        final company = a.companyId.compareTo(b.companyId);
        return company == 0 ? a.branchId.compareTo(b.branchId) : company;
      });
    final selects = <String>[];
    for (var i = 0; i < pairs.length; i++) {
      params['company$i'] = pairs[i].companyId;
      params['branch$i'] = pairs[i].branchId;
      selects.add(
        'SELECT CAST(:company$i AS INTEGER) AS CodEmpresa, CAST(:branch$i AS INTEGER) AS CodFilial',
      );
    }
    params['days'] = days;
    if (period != null) {
      params['start'] = _date(period.start);
      params['endExclusive'] = _date(period.endExclusive);
    }
    return '''
WITH ScopeBranches AS (${selects.join(' UNION ALL ')}),
      P AS (SELECT CAST(CURRENT_TIMESTAMP AS DATE) AS Hoje, CAST(:days AS INTEGER) AS Dias
      ${period == null ? '' : ', CAST(:start AS DATE) AS Inicio, CAST(:endExclusive AS DATE) AS FimExclusivo'}),
      CB AS (SELECT c.* FROM Customizado.Cashback c JOIN ScopeBranches b
        ON b.CodEmpresa = c.CodEmpresa AND b.CodFilial = c.CodFilial)''';
  }

  static const _vigente = '''

Vigente AS (
    SELECT cb.*, s.Disponivel AS SaldoConciliado FROM CB cb
    JOIN Customizado.CashbackValeSaldo s ON s.CodCashback = cb.CodCashback AND s.Item = cb.Item
    CROSS JOIN P WHERE cb.Situacao = 'DISPONIVEL'
      AND cb.DataLiberacao < DATEADD(day, 1, P.Hoje)
      AND (cb.DataValidade IS NULL OR cb.DataValidade >= P.Hoje) AND s.Disponivel > 0)''';

  static const _review = '''

Conferencia AS (
    SELECT cb.*, s.Disponivel AS SaldoConciliado,
      CASE WHEN cb.DataValidade < P.Hoje THEN 'expired'
        WHEN cb.DataLiberacao IS NULL THEN 'missingRelease'
        WHEN cb.DataLiberacao >= DATEADD(day, 1, P.Hoje) THEN 'futureRelease'
        WHEN s.CodCashback IS NULL THEN 'missingBalance'
        WHEN s.Disponivel IS NULL THEN 'nullBalance'
        WHEN s.Disponivel <= 0 THEN 'nonPositiveBalance'
        ELSE NULL END AS Motivo
    FROM CB cb LEFT JOIN Customizado.CashbackValeSaldo s
      ON s.CodCashback = cb.CodCashback AND s.Item = cb.Item
    CROSS JOIN P WHERE cb.Situacao = 'DISPONIVEL')''';

  static String _reasons(
    Set<CashbackReviewReason> reasons,
    Map<String, Object?> params,
  ) {
    if (reasons.isEmpty) return 'Motivo IS NOT NULL';
    final sorted = reasons.toList()..sort((a, b) => a.index.compareTo(b.index));
    final names = <String>[];
    for (var i = 0; i < sorted.length; i++) {
      params['reason$i'] = sorted[i].name;
      names.add(':reason$i');
    }
    return 'Motivo IN (${names.join(',')})';
  }

  static CashbackSqlStatement summary(CashbackSummaryQuery query) {
    final params = <String, Object?>{};
    final period = switch (query) {
      CashbackFlowQuery(:final filter) ||
      CashbackRedemptionTimeQuery(:final filter) ||
      CashbackExpiryEstimateQuery(:final filter) => filter.period,
      CashbackCohortQuery(:final filter) => filter.history.period,
      _ => null,
    };
    final days = switch (query) {
      CashbackBalanceQuery(:final filter) => filter.expiryDays,
      CashbackCohortQuery(:final filter) => filter.observationDays,
      _ => 7,
    };
    final prefix = _prefix(query.scope, params, period: period, days: days);
    final (base, metrics, hasMonth, hasCategory) = switch (query) {
      CashbackFlowQuery() => (_flow, _flowMetrics, true, false),
      CashbackBalanceQuery() => (
        '$_vigente, Base AS (SELECT v.*, P.Hoje, P.Dias FROM Vigente v CROSS JOIN P)',
        _balanceMetrics,
        false,
        false,
      ),
      CashbackCohortQuery() => (_cohort, _cohortMetrics, true, false),
      CashbackRedemptionTimeQuery() => (_time, _timeMetrics, false, false),
      CashbackExpiryEstimateQuery() => (_expiry, _expiryMetrics, true, false),
      CashbackReviewQuery(:final filter) => (
        '$_review, Base AS (SELECT *, Motivo AS Category FROM Conferencia WHERE ${_reasons(filter.reasons, params)})',
        'COUNT(*) AS items',
        false,
        true,
      ),
      CashbackSituationsQuery() => (
        _situations,
        _situationMetrics,
        false,
        true,
      ),
    };
    final groups = <String>[];
    for (final grouping
        in hasMonth
            ? ['total', 'branch', 'month', 'branchMonth']
            : ['total', 'branch']) {
      final branch = grouping == 'branch' || grouping == 'branchMonth';
      final month = grouping == 'month' || grouping == 'branchMonth';
      final dimensions = [
        if (branch) ...['CodEmpresa', 'CodFilial'],
        if (month) ...['Ano', 'Mes'],
        if (hasCategory) 'Category',
      ];
      groups.add(
        '''
SELECT '$grouping' AS GroupingKind,
        ${branch ? 'CodEmpresa, CodFilial' : 'CAST(NULL AS INTEGER) AS CodEmpresa, CAST(NULL AS INTEGER) AS CodFilial'},
        ${month ? 'Ano, Mes' : 'CAST(NULL AS INTEGER) AS Ano, CAST(NULL AS INTEGER) AS Mes'},
        ${hasCategory ? 'Category' : 'CAST(NULL AS VARCHAR(60)) AS Category'}, $metrics
        FROM Base ${dimensions.isEmpty ? '' : 'GROUP BY ${dimensions.join(',')}'}''',
      );
    }
    return CashbackSqlStatement(
      '''
$prefix, $base,
      Aggregated AS (${groups.join(' UNION ALL ')})
      SELECT TOP ${summaryRowLimit(query)} a.*, CAST(CURRENT_TIMESTAMP AS DATE) AS ReferenceDate,
        CURRENT_TIMESTAMP AS CollectedAt FROM P LEFT JOIN Aggregated a ON 1=1
      ORDER BY GroupingKind, CodEmpresa, CodFilial, Ano, Mes, Category''',
      params,
    );
  }

  static const _flow = '''

Base AS (
    SELECT cb.CodEmpresa, cb.CodFilial, cb.CodCliente,
      YEAR(m.DataLancamento) AS Ano, MONTH(m.DataLancamento) AS Mes,
      m.MotivoMovimento, m.Valor
    FROM CB cb JOIN Customizado.CashbackMovimento m
      ON m.CodCashback = cb.CodCashback AND m.ItemCashback = cb.Item CROSS JOIN P
    WHERE m.DataLancamento >= P.Inicio AND m.DataLancamento < P.FimExclusivo
      AND ((m.MotivoMovimento = 'GERACAO' AND m.TipoMovimento = 'CREDITO')
        OR (m.MotivoMovimento = 'RESGATE' AND m.TipoMovimento = 'DEBITO')
        OR (m.MotivoMovimento = 'ESTORNO_RESGATE' AND m.TipoMovimento = 'CREDITO')))''';
  static const _flowMetrics = '''

COALESCE(SUM(CASE WHEN MotivoMovimento = 'GERACAO' THEN Valor ELSE 0 END),0) AS generated,
    COALESCE(SUM(CASE WHEN MotivoMovimento = 'RESGATE' THEN Valor ELSE 0 END),0) AS redeemedGross,
    COALESCE(SUM(CASE WHEN MotivoMovimento = 'ESTORNO_RESGATE' THEN Valor ELSE 0 END),0) AS reversed,
    COALESCE(SUM(CASE WHEN MotivoMovimento = 'RESGATE' THEN Valor WHEN MotivoMovimento = 'ESTORNO_RESGATE' THEN -Valor ELSE 0 END),0) AS redeemedNet,
    COUNT(DISTINCT CASE WHEN MotivoMovimento = 'GERACAO' THEN CodCliente END) AS creditedCustomers,
    COUNT(DISTINCT CASE WHEN MotivoMovimento = 'RESGATE' THEN CodCliente END) AS redeemedCustomers''';
  static const _balanceMetrics = '''

COALESCE(SUM(SaldoConciliado),0) AS balance,
    COALESCE(SUM(CASE WHEN DataValidade < DATEADD(day,Dias+1,Hoje) THEN SaldoConciliado ELSE 0 END),0) AS expiringBalance,
    COUNT(DISTINCT CASE WHEN DataValidade < DATEADD(day,Dias+1,Hoje) THEN CodCliente END) AS expiringCustomers,
    COALESCE(SUM(CASE WHEN DataValidade < DATEADD(day,1,Hoje) THEN SaldoConciliado ELSE 0 END),0) AS today,
    COALESCE(SUM(CASE WHEN DataValidade >= DATEADD(day,1,Hoje) AND DataValidade < DATEADD(day,8,Hoje) THEN SaldoConciliado ELSE 0 END),0) AS nextSevenDays,
    COALESCE(SUM(CASE WHEN DataValidade >= DATEADD(day,8,Hoje) AND DataValidade < DATEADD(day,31,Hoje) THEN SaldoConciliado ELSE 0 END),0) AS eightToThirtyDays,
    COALESCE(SUM(CASE WHEN DataValidade >= DATEADD(day,31,Hoje) THEN SaldoConciliado ELSE 0 END),0) AS afterThirtyDays,
    COALESCE(SUM(CASE WHEN DataValidade IS NULL THEN SaldoConciliado ELSE 0 END),0) AS noExpiry''';
  static const _cohort = '''

Geracoes AS (
    SELECT m.CodCashback,m.ItemCashback,MIN(m.DataLancamento) AS DataCredito
    FROM Customizado.CashbackMovimento m JOIN CB cb ON cb.CodCashback=m.CodCashback AND cb.Item=m.ItemCashback
    WHERE m.MotivoMovimento='GERACAO' AND m.TipoMovimento='CREDITO' AND m.Valor>0
    GROUP BY m.CodCashback,m.ItemCashback),
    Itens AS (SELECT cb.*, CASE WHEN CAST(g.DataCredito AS DATE)>CAST(cb.DataLiberacao AS DATE)
      THEN CAST(g.DataCredito AS DATE) ELSE CAST(cb.DataLiberacao AS DATE) END AS InicioUso
      FROM CB cb JOIN Geracoes g ON g.CodCashback=cb.CodCashback AND g.ItemCashback=cb.Item
      WHERE cb.DataLiberacao IS NOT NULL AND cb.CodCliente IS NOT NULL),
    Base AS (SELECT i.*, YEAR(i.InicioUso) AS Ano,MONTH(i.InicioUso) AS Mes,
      CASE WHEN EXISTS (SELECT 1 FROM Customizado.CashbackMovimento m
        WHERE m.CodCashback=i.CodCashback AND m.ItemCashback=i.Item
        AND m.MotivoMovimento='RESGATE' AND m.TipoMovimento='DEBITO' AND m.Valor>0
        AND m.DataLancamento>=i.InicioUso AND m.DataLancamento<DATEADD(day,P.Dias,i.InicioUso)) THEN 1 ELSE 0 END AS Usou
      FROM Itens i CROSS JOIN P WHERE i.InicioUso>=P.Inicio AND i.InicioUso<P.FimExclusivo
      AND DATEADD(day,P.Dias,i.InicioUso)<=P.Hoje
      AND (i.DataValidade IS NULL OR CAST(i.DataValidade AS DATE)>=DATEADD(day,P.Dias-1,i.InicioUso)))''';
  static const _cohortMetrics = '''

COUNT(DISTINCT CodCliente) AS observedCustomers,
    COUNT(DISTINCT CASE WHEN Usou=1 THEN CodCliente END) AS participatingCustomers''';
  static const _time = '''

Resgates AS (
    SELECT m.CodCashback,m.ItemCashback,MIN(m.DataLancamento) AS PrimeiroResgate
    FROM Customizado.CashbackMovimento m JOIN CB cb ON cb.CodCashback=m.CodCashback AND cb.Item=m.ItemCashback
    WHERE m.MotivoMovimento='RESGATE' AND m.TipoMovimento='DEBITO' AND m.Valor>0
    GROUP BY m.CodCashback,m.ItemCashback),
    Base AS (SELECT cb.CodEmpresa,cb.CodFilial,DATEDIFF(day,cb.DataLiberacao,r.PrimeiroResgate) AS DiasAteResgate
    FROM CB cb JOIN Resgates r ON r.CodCashback=cb.CodCashback AND r.ItemCashback=cb.Item CROSS JOIN P
    WHERE r.PrimeiroResgate>=P.Inicio AND r.PrimeiroResgate<P.FimExclusivo
    AND cb.DataLiberacao IS NOT NULL AND CAST(r.PrimeiroResgate AS DATE)>=CAST(cb.DataLiberacao AS DATE))''';
  static const _timeMetrics = '''

COUNT(*) AS sampleItems, COALESCE(SUM(CAST(DiasAteResgate AS DECIMAL(18,2))),0) AS totalDays,
    MIN(DiasAteResgate) AS minDays,MAX(DiasAteResgate) AS maxDays''';
  static const _expiry = '''

Saldos AS (
    SELECT cb.CodEmpresa,cb.CodFilial,cb.CodCashback,cb.Item,cb.DataValidade,
      SUM(CASE WHEN m.TipoMovimento='CREDITO' THEN m.Valor WHEN m.TipoMovimento='DEBITO' THEN -m.Valor ELSE 0 END) AS Saldo
    FROM CB cb JOIN Customizado.CashbackMovimento m ON m.CodCashback=cb.CodCashback AND m.ItemCashback=cb.Item CROSS JOIN P
    WHERE cb.DataValidade>=P.Inicio AND cb.DataValidade<P.FimExclusivo AND cb.DataValidade<P.Hoje
      AND m.DataLancamento<DATEADD(day,1,CAST(cb.DataValidade AS DATE))
    GROUP BY cb.CodEmpresa,cb.CodFilial,cb.CodCashback,cb.Item,cb.DataValidade),
    Base AS (SELECT *,YEAR(DataValidade) AS Ano,MONTH(DataValidade) AS Mes FROM Saldos WHERE Saldo>0)''';
  static const _expiryMetrics =
      'COUNT(*) AS leftoverItems,COALESCE(SUM(Saldo),0) AS leftoverBalance';
  static const _situations = '''

Base AS (SELECT cb.*, CASE
    WHEN cb.Situacao IN ('PENDENTE','BLOQUEADO','DISPONIVEL','RESGATADO','CANCELADO','EXPIRADO') THEN cb.Situacao
    ELSE 'UNKNOWN' END AS Category FROM CB cb)''';
  static const _situationMetrics = '''

COUNT(*) AS items,COALESCE(SUM(ValorCashback),0) AS nominalValue,
    COALESCE(SUM(CASE WHEN Situacao='DISPONIVEL' AND DataValidade<CAST(CURRENT_TIMESTAMP AS DATE) THEN 1 ELSE 0 END),0) AS expiredItems''';

  static CashbackSqlStatement customers(CashbackCustomersFilter filter) {
    final params = <String, Object?>{};
    final prefix = _prefix(
      filter.balance.scope,
      params,
      days: filter.balance.expiryDays,
    );
    final conditions = <String>[];
    if (filter.normalizedSearch case final String search) {
      params['search'] =
          '%${search.replaceAll('!', '!!').replaceAll('%', '!%').replaceAll('_', '!_')}%';
      conditions.add(
        "(UPPER(COALESCE(NomeCliente,'')) LIKE UPPER(SearchParams.Pattern) ESCAPE '!' OR CAST(CodCliente AS VARCHAR(30)) LIKE SearchParams.Pattern ESCAPE '!')",
      );
    }
    if (filter.mobile != CashbackMobileFilter.all) {
      conditions.add(
        'TemCelular = ${filter.mobile == CashbackMobileFilter.present ? 1 : 0}',
      );
    }
    final column = switch (filter.sort) {
      CashbackCustomerSort.expiry => 'ProximoVencimento',
      CashbackCustomerSort.amount => 'ValorAVencerNaJanela',
      CashbackCustomerSort.customerName => 'NomeCliente',
      CashbackCustomerSort.customerId => 'CodCliente',
    };
    final order =
        '$column ${filter.direction == CashbackSortDirection.ascending ? 'ASC' : 'DESC'}, ValorAVencerNaJanela DESC, CodEmpresa, CodFilial, CodCliente';
    final base =
        '''
$_vigente,
      Fila AS (SELECT CodEmpresa,CodFilial,CodCliente,MIN(CAST(DataValidade AS DATE)) AS ProximoVencimento,
        SUM(SaldoConciliado) AS ValorAVencerNaJanela,COUNT(*) AS ItensAVencer
        FROM Vigente CROSS JOIN P WHERE DataValidade<DATEADD(day,P.Dias+1,P.Hoje)
        GROUP BY CodEmpresa,CodFilial,CodCliente),
      Clientes AS (SELECT f.*,c.Nome AS NomeCliente,
        (SELECT SUM(v.SaldoConciliado) FROM Vigente v WHERE v.CodEmpresa=f.CodEmpresa AND v.CodFilial=f.CodFilial
          AND (v.CodCliente=f.CodCliente OR (v.CodCliente IS NULL AND f.CodCliente IS NULL))
          AND v.DataValidade>=f.ProximoVencimento AND v.DataValidade<DATEADD(day,1,f.ProximoVencimento)) AS ValorNoProximoVencimento,
        CASE WHEN LTRIM(RTRIM(COALESCE(c.Telefone,'')))<>'' THEN 1 ELSE 0 END AS TemCelular
        FROM Fila f LEFT JOIN Cliente c ON c.CodCliente=f.CodCliente),
      ${filter.normalizedSearch == null ? '' : 'SearchParams AS (SELECT CAST(:search AS VARCHAR(1000)) AS Pattern),'}
      Base AS (SELECT Clientes.* FROM Clientes ${filter.normalizedSearch == null ? '' : 'CROSS JOIN SearchParams'}
        ${conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}'})''';
    return _page(prefix, base, order, params, filter.page);
  }

  static CashbackSqlStatement review(CashbackReviewPageFilter filter) {
    final params = <String, Object?>{};
    final prefix = _prefix(filter.review.scope, params);
    final column = switch (filter.sort) {
      CashbackReviewSort.expiry => 'DataValidade',
      CashbackReviewSort.reason => 'Motivo',
      CashbackReviewSort.balance => 'SaldoConciliado',
      CashbackReviewSort.item => 'Item',
    };
    final order =
        'CASE WHEN $column IS NULL THEN 1 ELSE 0 END, $column ${filter.direction == CashbackSortDirection.ascending ? 'ASC' : 'DESC'}, CodEmpresa,CodFilial,CodCashback,Item';
    return _page(
      prefix,
      '$_review, Base AS (SELECT * FROM Conferencia WHERE ${_reasons(filter.review.reasons, params)})',
      order,
      params,
      filter.page,
    );
  }

  static CashbackSqlStatement _page(
    String prefix,
    String base,
    String order,
    Map<String, Object?> params,
    CashbackPage page,
  ) {
    params['startRow'] = page.startRow;
    params['endRow'] = page.endRow;
    return CashbackSqlStatement(
      '''
$prefix, $base,
      Tot AS (SELECT COUNT(*) AS TotalCount FROM Base),
      Numbered AS (SELECT Base.*,ROW_NUMBER() OVER (ORDER BY $order) AS Rn FROM Base)
      SELECT Tot.TotalCount, n.*,CAST(CURRENT_TIMESTAMP AS DATE) AS ReferenceDate,CURRENT_TIMESTAMP AS CollectedAt
      FROM Tot LEFT JOIN Numbered n ON n.Rn BETWEEN :startRow AND :endRow ORDER BY n.Rn''',
      params,
    );
  }
}
