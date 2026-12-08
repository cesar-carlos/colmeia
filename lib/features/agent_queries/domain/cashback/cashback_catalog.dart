enum CashbackIndicator {
  flow,
  purchases,
  balance,
  customers,
  cohort,
  redemptionTime,
  expiryEstimate,
  reviewSummary,
  reviewItems,
  situations,
}

enum CashbackTemporalKind { historical, current, cohort }

enum CashbackUnit { money, count, days, percent }

enum CashbackMetric {
  generated,
  redeemedGross,
  reversed,
  redeemedNet,
  creditedCustomers,
  redeemedCustomers,
  balance,
  expiringBalance,
  expiringCustomers,
  today,
  nextSevenDays,
  eightToThirtyDays,
  afterThirtyDays,
  noExpiry,
  observedCustomers,
  participatingCustomers,
  sampleItems,
  totalDays,
  minDays,
  maxDays,
  leftoverItems,
  leftoverBalance,
  items,
  nominalValue,
  expiredItems,
}

class CashbackDescriptor {
  const CashbackDescriptor(
    this.indicator,
    this.temporalKind,
    this.metrics,
    this.tables, {
    this.paged = false,
    this.estimated = false,
  });
  final CashbackIndicator indicator;
  final CashbackTemporalKind temporalKind;
  final List<CashbackMetric> metrics;
  final Set<String> tables;
  final bool paged;
  final bool estimated;
  int get version => 1;
  String get id => 'cashback.${indicator.name}.v$version';
  bool get requiresBusinessValidation => estimated;
  List<String> get limitations => [
    'customerCountsArePerDatabase',
    if (temporalKind == CashbackTemporalKind.current)
      'currentPositionNotHistorical',
    if (estimated) ...[
      'expiryMovementsRequireBusinessValidation',
      'usesCurrentlyRegisteredExpiryDate',
      'sameDayWriteOffCanReduceEstimate',
      'expiredStatusIsNotRequired',
    ],
    if (indicator == CashbackIndicator.customers) 'mobilePresenceIsNotValidity',
    if (indicator == CashbackIndicator.cohort ||
        indicator == CashbackIndicator.redemptionTime)
      'grossUseIncludesLaterReversals',
    if (indicator == CashbackIndicator.situations) 'nominalValueIsNotBalance',
  ];
  List<String> get columns => switch (indicator) {
    CashbackIndicator.purchases => [
      'saleId',
      'date',
      'customerId',
      'customerName',
      'amount',
      'cashback',
      'otherPayments',
      'reconciliationDifference',
      'cashbackPercent',
    ],
    CashbackIndicator.customers => [
      'branch',
      'customerId',
      'name',
      'nextExpiry',
      'nextExpiryAmount',
      'windowAmount',
      'expiringItems',
      'hasMobile',
    ],
    CashbackIndicator.reviewItems => [
      'branch',
      'cashbackId',
      'item',
      'reason',
      'releaseDate',
      'expiryDate',
      'balance',
    ],
    _ => [
      'grouping',
      'branch',
      'year',
      'month',
      'category',
      ...metrics.map((m) => m.name),
      if (indicator == CashbackIndicator.cohort) 'redemptionPercent',
      if (indicator == CashbackIndicator.redemptionTime) 'averageDays',
    ],
  };
  List<String> get parameters => [
    'agentId',
    'branches',
    if (temporalKind != CashbackTemporalKind.current) 'start',
    if (temporalKind != CashbackTemporalKind.current) 'end',
    if (indicator == CashbackIndicator.balance ||
        indicator == CashbackIndicator.customers)
      'expiryDays',
    if (indicator == CashbackIndicator.cohort) 'observationDays',
    if (indicator == CashbackIndicator.customers) ...['search', 'mobile'],
    if (indicator == CashbackIndicator.reviewItems ||
        indicator == CashbackIndicator.reviewSummary)
      'reasons',
    if (indicator == CashbackIndicator.purchases) 'search',
    if (paged) ...['page', 'pageSize', 'sort', 'direction'],
  ];
}

abstract final class CashbackCatalog {
  static const _cb = 'Customizado.Cashback';
  static const _mov = 'Customizado.CashbackMovimento';
  static const _saldo = 'Customizado.CashbackValeSaldo';
  static const entries = <CashbackDescriptor>[
    CashbackDescriptor(
      CashbackIndicator.purchases,
      CashbackTemporalKind.historical,
      [],
      {
        'ProdutoVendido',
        'ParcelaProdutoVendido',
        'Vale',
        'ProdutoVendidoTrocoFormaPagamento',
        'TipoOperacaoSaida',
      },
      paged: true,
    ),
    CashbackDescriptor(
      CashbackIndicator.flow,
      CashbackTemporalKind.historical,
      [
        CashbackMetric.generated,
        CashbackMetric.redeemedGross,
        CashbackMetric.reversed,
        CashbackMetric.redeemedNet,
        CashbackMetric.creditedCustomers,
        CashbackMetric.redeemedCustomers,
      ],
      {_cb, _mov},
    ),
    CashbackDescriptor(
      CashbackIndicator.balance,
      CashbackTemporalKind.current,
      [
        CashbackMetric.balance,
        CashbackMetric.expiringBalance,
        CashbackMetric.expiringCustomers,
        CashbackMetric.today,
        CashbackMetric.nextSevenDays,
        CashbackMetric.eightToThirtyDays,
        CashbackMetric.afterThirtyDays,
        CashbackMetric.noExpiry,
      ],
      {_cb, _saldo},
    ),
    CashbackDescriptor(
      CashbackIndicator.customers,
      CashbackTemporalKind.current,
      [],
      {_cb, _saldo, 'Cliente'},
      paged: true,
    ),
    CashbackDescriptor(
      CashbackIndicator.cohort,
      CashbackTemporalKind.cohort,
      [CashbackMetric.observedCustomers, CashbackMetric.participatingCustomers],
      {_cb, _mov},
    ),
    CashbackDescriptor(
      CashbackIndicator.redemptionTime,
      CashbackTemporalKind.historical,
      [
        CashbackMetric.sampleItems,
        CashbackMetric.totalDays,
        CashbackMetric.minDays,
        CashbackMetric.maxDays,
      ],
      {_cb, _mov},
    ),
    CashbackDescriptor(
      CashbackIndicator.expiryEstimate,
      CashbackTemporalKind.historical,
      [CashbackMetric.leftoverItems, CashbackMetric.leftoverBalance],
      {_cb, _mov},
      estimated: true,
    ),
    CashbackDescriptor(
      CashbackIndicator.reviewSummary,
      CashbackTemporalKind.current,
      [CashbackMetric.items],
      {_cb, _saldo},
    ),
    CashbackDescriptor(
      CashbackIndicator.reviewItems,
      CashbackTemporalKind.current,
      [],
      {_cb, _saldo},
      paged: true,
    ),
    CashbackDescriptor(
      CashbackIndicator.situations,
      CashbackTemporalKind.current,
      [
        CashbackMetric.items,
        CashbackMetric.nominalValue,
        CashbackMetric.expiredItems,
      ],
      {_cb},
    ),
  ];
  static CashbackDescriptor describe(CashbackIndicator indicator) =>
      entries.singleWhere((e) => e.indicator == indicator);
  static CashbackUnit unit(CashbackMetric metric) => switch (metric) {
    CashbackMetric.totalDays ||
    CashbackMetric.minDays ||
    CashbackMetric.maxDays => CashbackUnit.days,
    CashbackMetric.creditedCustomers ||
    CashbackMetric.redeemedCustomers ||
    CashbackMetric.expiringCustomers ||
    CashbackMetric.observedCustomers ||
    CashbackMetric.participatingCustomers ||
    CashbackMetric.sampleItems ||
    CashbackMetric.leftoverItems ||
    CashbackMetric.items ||
    CashbackMetric.expiredItems => CashbackUnit.count,
    _ => CashbackUnit.money,
  };
}
