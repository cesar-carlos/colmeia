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
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_labels.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_dia_semana_row.dart';

final class ResumoParcelasDiaSemanaCacheStrategy
    implements
        AgentQueryCacheStrategy<
          ResumoParcelasDiaSemanaFilter,
          ResumoParcelasDiaSemanaRow
        > {
  const ResumoParcelasDiaSemanaCacheStrategy();

  @override
  AgentQueryKey get queryKey => AgentQueryKey.resumoParcelasDiaSemana;

  @override
  AgentQueryFactKind get factKind => AgentQueryFactKind.weekdayPeriod;

  @override
  int get schemaVersion => 3;

  @override
  ConsolidationStorageMode get storageMode =>
      ConsolidationStorageMode.persistClosedBuckets;

  @override
  AgentQueryBucketPlan planBuckets({
    required ResumoParcelasDiaSemanaFilter filter,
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
  ResumoParcelasDiaSemanaFilter filterForBucket({
    required ResumoParcelasDiaSemanaFilter rangeFilter,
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
    return ResumoParcelasDiaSemanaFilter(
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
  bool get supportsRangeCoalesce => false;

  @override
  List<ResumoParcelasDiaSemanaRow> selectRowsForBucket({
    required List<ResumoParcelasDiaSemanaRow> rows,
    required String bucketId,
    required ResumoParcelasDiaSemanaFilter rangeFilter,
  }) {
    throw UnsupportedError(
      'Range coalesce is not supported for '
      'resumo_parcelas_dia_semana buckets (bucketId=$bucketId).',
    );
  }

  @override
  ResumoParcelasDiaSemanaFilter networkCoalesceFilter({
    required ResumoParcelasDiaSemanaFilter rangeFilter,
    required List<String> needNetworkBucketIds,
  }) {
    return rangeFilter;
  }

  @override
  List<ResumoParcelasDiaSemanaRow> decodePayload(List<int> bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! List<dynamic>) {
      return const <ResumoParcelasDiaSemanaRow>[];
    }
    return decoded
        .map((item) {
          final map = item as Map<String, dynamic>;
          final diaSemanaNumero = map['diaSemanaNumero'] as int;
          return ResumoParcelasDiaSemanaRow(
            codEmpresa: map['codEmpresa'] as int,
            codFilial: map['codFilial'] as int,
            diaSemanaNumero: diaSemanaNumero,
            diaSemana:
                map['diaSemana'] as String? ??
                ResumoParcelasDiaSemanaLabels.labelFor(diaSemanaNumero),
            qtdVendas: map['qtdVendas'] as int,
            valorParcela: (map['valorParcela'] as num).toDouble(),
          );
        })
        .toList(growable: false);
  }

  @override
  List<int> encodePayload(List<ResumoParcelasDiaSemanaRow> rows) {
    final jsonList = rows
        .map(
          (row) => <String, Object?>{
            'codEmpresa': row.codEmpresa,
            'codFilial': row.codFilial,
            'diaSemanaNumero': row.diaSemanaNumero,
            'diaSemana': row.diaSemana,
            'qtdVendas': row.qtdVendas,
            'valorParcela': row.valorParcela,
          },
        )
        .toList(growable: false);
    return utf8.encode(jsonEncode(jsonList));
  }

  @override
  String cacheScopeId(ResumoParcelasDiaSemanaFilter filter) {
    return AgentQueryCacheScope.weekdayScope(filter);
  }

  @override
  String storageKey({
    required String userId,
    required String agentId,
    required String bucketId,
    required ResumoParcelasDiaSemanaFilter rangeFilter,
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
