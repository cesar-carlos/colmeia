import 'package:colmeia/features/agent_queries/data/facts/hive_agent_query_facts_store.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_query_load_policy.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_parcelas_mensal_row.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_row.dart';
import 'package:colmeia/features/overview/data/overview_batch_facts_persister.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../agent_queries/data/facts/memory_agent_query_facts_store.dart';

void main() {
  late MemoryAppCacheStore memory;
  late OverviewBatchFactsPersister persister;

  final clock = DateTime(2026, 4, 8);

  setUp(() {
    memory = MemoryAppCacheStore();
    persister = OverviewBatchFactsPersister(
      factsStore: HiveAgentQueryFactsStore(memory),
      clock: () => clock,
    );
  });

  test('should update the index once for daily and monthly facts', () async {
    await persister.persistRows(
      userId: 'user-1',
      agentId: 'agent-1',
      daily: (
        filter: ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 4),
          dataVendaFim: clock,
        ),
        rows: [
          for (final day in [1, 3, 7, 8])
            ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: DateTime(2026, 4, day),
              qtdVendas: 1,
              valorTotalDiarioVenda: 50,
            ),
        ],
      ),
      monthly: (
        filter: ResumoParcelasMensalFilter(
          dataVendaInicio: DateTime(2026, 3),
          dataVendaFim: DateTime(2026, 3, 31),
        ),
        rows: const [
          ResumoParcelasMensalRow(
            codEmpresa: 1,
            codFilial: 1,
            ano: 2026,
            mes: 3,
            anoMes: '2026/03',
            qtdVendas: 1,
            valorParcela: 10,
          ),
        ],
      ),
    );
    expect(memory.reads, [endsWith('__lru_v1')]);
    expect(
      memory.writes.where((key) => key.contains(':monthlyParcels:')),
      hasLength(1),
    );
    expect(
      memory.writes.where((key) => key.endsWith('__lru_v1')),
      hasLength(1),
    );
    expect(
      memory.writes.where((key) => key.contains(':dailySales:')),
      hasLength(3),
    );
  });

  test(
    'overview scans daily rows once and stores only requested closed days',
    () async {
      final rows = CountingRows([
        for (final day in [7, 1, 8, 3, 7])
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 4, day, 14),
            qtdVendas: 1,
            valorTotalDiarioVenda: 50,
          ),
      ]);
      await persister.persistRows(
        userId: 'user-1',
        agentId: 'agent-1',
        daily: (
          filter: ResumoTotalDiarioVendasFilter(
            dataVendaInicio: DateTime(2026, 4, 2),
            dataVendaFim: clock,
          ),
          rows: rows,
        ),
      );
      expect(rows.reads, rows.length);
      expect(
        memory.writes.where((key) => key.contains(':dailySales:')),
        unorderedEquals([endsWith('2026-04-03'), endsWith('2026-04-07')]),
      );
    },
  );

  test('should write closed day buckets only', () async {
    final filter = ResumoTotalDiarioVendasFilter(
      dataVendaInicio: DateTime(2026, 4),
      dataVendaFim: DateTime(2026, 4, 7),
    );

    await persister.persistRows(
      userId: 'user-1',
      agentId: 'agent-1',
      daily: (
        filter: filter,
        rows: [
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 4, 7),
            qtdVendas: 2,
            valorTotalDiarioVenda: 50,
          ),
        ],
      ),
    );

    expect(memory.writes, hasLength(2));
  });

  test(
    'reports a failed replacement so overview can retry the agent',
    () async {
      final day = DateTime(2026, 4, 7);
      Future<bool> refresh(int sales) => persister.persistRows(
        userId: 'user-1',
        agentId: 'agent-1',
        daily: (
          filter: ResumoTotalDiarioVendasFilter(
            dataVendaInicio: day,
            dataVendaFim: day,
          ),
          rows: [
            ResumoTotalDiarioVendasRow(
              codEmpresa: 1,
              codFilial: 1,
              dataVenda: day,
              qtdVendas: sales,
              valorTotalDiarioVenda: 50,
            ),
          ],
        ),
        cachePolicy: AgentQueryLoadPolicy.forceRefresh,
      );
      expect(await refresh(1), isTrue);
      final key = memory.writes.first;
      memory.failedWriteKey = key;
      expect(await refresh(2), isFalse);
      expect(await memory.getString(key), isNull);
      memory.failedWriteKey = null;
      expect(await refresh(3), isTrue);
      expect(await memory.getString(key), isNotNull);
    },
  );

  test('should replace closed daily facts on forceRefresh', () async {
    await persister.persistRows(
      userId: 'user-1',
      agentId: 'agent-1',
      daily: (
        filter: ResumoTotalDiarioVendasFilter(
          dataVendaInicio: DateTime(2026, 4),
          dataVendaFim: DateTime(2026, 4, 7),
        ),
        rows: [
          ResumoTotalDiarioVendasRow(
            codEmpresa: 1,
            codFilial: 1,
            dataVenda: DateTime(2026, 4, 7),
            qtdVendas: 2,
            valorTotalDiarioVenda: 50,
          ),
        ],
      ),
      cachePolicy: AgentQueryLoadPolicy.forceRefresh,
    );

    expect(memory.writes, [endsWith(':2026-04-07'), endsWith('__lru_v1')]);
  });

  for (final policy in [
    AgentQueryLoadPolicy.defaultLoad,
    AgentQueryLoadPolicy.forceRefresh,
  ]) {
    test(
      'monthly facts exclude both partial boundaries of a custom range ($policy)',
      () async {
        await persister.persistRows(
          cachePolicy: policy,
          userId: 'user-1',
          agentId: 'agent-1',
          monthly: (
            filter: ResumoParcelasMensalFilter(
              dataVendaInicio: DateTime(2026, 1, 20),
              dataVendaFim: DateTime(2026, 3, 10),
            ),
            rows: [
              for (final month in [1, 2, 3])
                ResumoParcelasMensalRow(
                  codEmpresa: 1,
                  codFilial: 1,
                  ano: 2026,
                  mes: month,
                  anoMes: '2026/0$month',
                  qtdVendas: 1,
                  valorParcela: 10,
                ),
            ],
          ),
        );
        final writes = memory.writes.where((key) => !key.endsWith('__lru_v1'));
        expect(writes.single, endsWith(':2026-02'));
      },
    );
  }

  test('should write closed month buckets', () async {
    final filter = ResumoParcelasMensalFilter(
      dataVendaInicio: DateTime(2026),
      dataVendaFim: DateTime(2026, 3, 31),
    );

    await persister.persistRows(
      userId: 'user-1',
      agentId: 'agent-1',
      monthly: (
        filter: filter,
        rows: const [
          ResumoParcelasMensalRow(
            codEmpresa: 1,
            codFilial: 1,
            ano: 2026,
            mes: 2,
            anoMes: '2026/02',
            qtdVendas: 1,
            valorParcela: 10,
          ),
        ],
      ),
    );

    expect(memory.writes, hasLength(2));
  });
}
