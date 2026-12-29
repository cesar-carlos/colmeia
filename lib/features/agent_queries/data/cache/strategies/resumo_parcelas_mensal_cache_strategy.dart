import 'dart:convert';

import 'package:colmeia/core/cache/app_kv_cache_key_prefixes.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_bucket_plan.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_cache_scope.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_fact_kind.dart';
import 'package:colmeia/features/agent_queries/domain/cache/calendar_bucket_closure.dart';
import 'package:colmeia/features/agent_queries/domain/cache/consolidation_storage_mode.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_key.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_row.dart';

final class ResumoParcelasMensalCacheStrategy
    implements
        AgentQueryCacheStrategy<
          ResumoParcelasMensalFilter,
          ResumoParcelasMensalRow
        > {
  const ResumoParcelasMensalCacheStrategy();

  @override
  AgentQueryKey get queryKey => AgentQueryKey.resumoParcelasMensal;

  @override
  AgentQueryFactKind get factKind => AgentQueryFactKind.monthlyParcels;

  @override
  int get schemaVersion => 3;

  @override
  ConsolidationStorageMode get storageMode =>
      ConsolidationStorageMode.persistClosedBuckets;

  @override
  AgentQueryBucketPlan planBuckets({
    required ResumoParcelasMensalFilter filter,
    required DateTime clock,
    required AgentQueryLoadPolicy policy,
  }) {
    return AgentQueryBucketPlan.calendarMonths(
      start: filter.dataVendaInicio,
      end: filter.dataVendaFim,
      clock: clock,
      policy: policy,
    );
  }

  @override
  ResumoParcelasMensalFilter filterForBucket({
    required ResumoParcelasMensalFilter rangeFilter,
    required String bucketId,
  }) {
    final parsed = CalendarBucketClosure.parseMonthBucketId(bucketId);
    if (parsed == null) {
      return rangeFilter;
    }
    final slice = CalendarBucketClosure.monthSlice(
      month: parsed,
      start: rangeFilter.dataVendaInicio,
      end: rangeFilter.dataVendaFim,
    );
    return ResumoParcelasMensalFilter(
      dataVendaInicio: slice.start,
      dataVendaFim: slice.end,
      origem: rangeFilter.origem,
      geraFinanceiro: rangeFilter.geraFinanceiro,
      preVenda: rangeFilter.preVenda,
      codEmpresa: rangeFilter.codEmpresa,
      codFilial: rangeFilter.codFilial,
      codVendedor: rangeFilter.codVendedor,
    );
  }

  @override
  bool get supportsRangeCoalesce => true;

  @override
  List<ResumoParcelasMensalRow> selectRowsForBucket({
    required List<ResumoParcelasMensalRow> rows,
    required String bucketId,
    required ResumoParcelasMensalFilter rangeFilter,
  }) {
    final parsed = CalendarBucketClosure.parseMonthBucketId(bucketId);
    if (parsed == null) {
      return const <ResumoParcelasMensalRow>[];
    }
    return rows
        .where((row) => row.ano == parsed.year && row.mes == parsed.month)
        .toList(growable: false);
  }

  @override
  ResumoParcelasMensalFilter networkCoalesceFilter({
    required ResumoParcelasMensalFilter rangeFilter,
    required List<String> needNetworkBucketIds,
  }) {
    if (needNetworkBucketIds.isEmpty) {
      return rangeFilter;
    }
    final sorted = List<String>.from(needNetworkBucketIds)..sort();
    final startParsed = CalendarBucketClosure.parseMonthBucketId(sorted.first);
    final endParsed = CalendarBucketClosure.parseMonthBucketId(sorted.last);
    if (startParsed == null || endParsed == null) {
      return rangeFilter;
    }
    final first = filterForBucket(
      rangeFilter: rangeFilter,
      bucketId: sorted.first,
    );
    final last = filterForBucket(
      rangeFilter: rangeFilter,
      bucketId: sorted.last,
    );
    return ResumoParcelasMensalFilter(
      dataVendaInicio: first.dataVendaInicio,
      dataVendaFim: last.dataVendaFim,
      origem: rangeFilter.origem,
      geraFinanceiro: rangeFilter.geraFinanceiro,
      preVenda: rangeFilter.preVenda,
      codEmpresa: rangeFilter.codEmpresa,
      codFilial: rangeFilter.codFilial,
      codVendedor: rangeFilter.codVendedor,
    );
  }

  @override
  List<ResumoParcelasMensalRow> decodePayload(List<int> bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! List<dynamic>) {
      return const <ResumoParcelasMensalRow>[];
    }
    return decoded
        .map((item) {
          final map = item as Map<String, dynamic>;
          return ResumoParcelasMensalRow(
            codEmpresa: map['codEmpresa'] as int,
            codFilial: map['codFilial'] as int,
            ano: map['ano'] as int,
            mes: map['mes'] as int,
            anoMes: map['anoMes'] as String,
            qtdVendas: map['qtdVendas'] as int,
            valorParcela: (map['valorParcela'] as num).toDouble(),
          );
        })
        .toList(growable: false);
  }

  @override
  List<int> encodePayload(List<ResumoParcelasMensalRow> rows) {
    final jsonList = rows
        .map(
          (row) => <String, Object?>{
            'codEmpresa': row.codEmpresa,
            'codFilial': row.codFilial,
            'ano': row.ano,
            'mes': row.mes,
            'anoMes': row.anoMes,
            'qtdVendas': row.qtdVendas,
            'valorParcela': row.valorParcela,
          },
        )
        .toList(growable: false);
    return utf8.encode(jsonEncode(jsonList));
  }

  @override
  String cacheScopeId(ResumoParcelasMensalFilter filter) {
    return AgentQueryCacheScope.mensalScope(filter);
  }

  @override
  String storageKey({
    required String userId,
    required String agentId,
    required String bucketId,
    required ResumoParcelasMensalFilter rangeFilter,
  }) {
    return '${AppKvCacheKeyPrefixes.agentQueryFacts}$userId:$agentId:${factKind.name}:${cacheScopeId(rangeFilter)}:$bucketId';
  }

  @override
  bool isBucketClosed({required String bucketId, required DateTime clock}) {
    final parsed = CalendarBucketClosure.parseMonthBucketId(bucketId);
    if (parsed == null) {
      return false;
    }
    return CalendarBucketClosure.isCalendarMonthClosed(
      year: parsed.year,
      month: parsed.month,
      clock: clock,
    );
  }
}
