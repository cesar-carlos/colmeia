import 'package:checks/checks.dart';
import 'package:colmeia/features/agent_queries/data/agent_queries_bounded_result_max_rows.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcela_forma_pagamento_diario_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcela_forma_pagamento_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcela_forma_pagamento_sql_v2.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcela_por_usuario_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_anual_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_dia_semana_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_dia_semana_usuario_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_forma_pagamento_por_mes_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_parcelas_mensal_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_total_diario_vendas_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_total_vendas_municipio_filial_diario_sql.dart';
import 'package:colmeia/features/agent_queries/data/queries/resumo_vendas_diarias_por_vendedor_sql.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final samples = <String>[
    ResumoParcelaFormaPagamentoSql.query,
    ResumoParcelaFormaPagamentoDiarioSql.query,
    ResumoParcelaPorUsuarioSql.query,
    ResumoParcelasAnualSql.query(),
    ResumoParcelasDiaSemanaSql.query(),
    ResumoParcelasDiaSemanaUsuarioSql.query(),
    ResumoParcelasFormaPagamentoPorMesSql.query(),
    ResumoParcelasMensalSql.query(),
    ResumoVendasDiariasPorVendedorSql.query(),
  ];

  test('parcel and seller summaries use half-open DataVenda predicates', () {
    for (final sql in samples) {
      check(sql).contains('DataVenda >= CAST(:dataVendaInicio AS DATE)');
      check(sql).contains(
        'DataVenda < DATEADD(day, 1, CAST(:dataVendaFim AS DATE))',
      );
      check(sql.contains('DataVenda BETWEEN')).isFalse();
    }
  });

  test(
    'sales summaries use their transport caps instead of the catalog limit',
    () {
      final capped = <String, int>{
        ResumoParcelaPorUsuarioSql.query:
            AgentQueriesBoundedResultMaxRows.resumoParcelaPorUsuario,
        ResumoParcelasAnualSql.query():
            AgentQueriesBoundedResultMaxRows.resumoParcelasAnual,
        ResumoParcelasDiaSemanaUsuarioSql.query():
            AgentQueriesBoundedResultMaxRows.resumoParcelasDiaSemanaUsuario,
        ResumoVendasDiariasPorVendedorSql.query():
            AgentQueriesBoundedResultMaxRows.resumoVendasDiariasPorVendedor,
        ResumoTotalDiarioVendasSql.query:
            AgentQueriesBoundedResultMaxRows.resumoTotalDiarioVendas,
        ResumoTotalVendasMunicipioFilialDiarioSql.query:
            AgentQueriesBoundedResultMaxRows
                .resumoTotalVendasMunicipioFilialDiario,
      };
      for (final entry in capped.entries) {
        expect(entry.value, greaterThan(100));
        expect(entry.key.trimLeft(), startsWith('SELECT TOP ${entry.value}\n'));
      }
    },
  );

  test('payment summaries keep their bounded outer results', () {
    for (final sql in [
      ResumoParcelaFormaPagamentoSql.query,
      ResumoParcelaFormaPagamentoSqlV2.query,
      ResumoParcelasFormaPagamentoPorMesSql.query(),
    ]) {
      check(sql).contains(
        'SELECT TOP ${AgentQueriesBoundedResultMaxRows.resumoParcelaFormaPagamento}',
      );
    }
    check(ResumoParcelaFormaPagamentoDiarioSql.query).contains(
      'SELECT TOP ${AgentQueriesBoundedResultMaxRows.resumoParcelaFormaPagamentoDiario}',
    );
    check(ResumoParcelasDiaSemanaSql.query().contains('SELECT TOP 100'))
        .isFalse();
    check(ResumoParcelasMensalSql.query().contains('SELECT TOP 100')).isFalse();
  });
}
