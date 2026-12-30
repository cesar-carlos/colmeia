import 'dart:convert';

import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_parcelas_dia_semana_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_parcelas_mensal_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_produto_venda_lucratividade_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_diario_vendas_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/data/cache/strategies/resumo_total_vendas_municipio_filial_periodo_cache_strategy.dart';
import 'package:colmeia/features/agent_queries/domain/cache/agent_query_cache_strategy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final strategy in const <AgentQueryCacheStrategy<Object, Object>>[
    ResumoParcelasDiaSemanaCacheStrategy(),
    ResumoParcelasMensalCacheStrategy(),
    ResumoProdutoVendaLucratividadeCacheStrategy(),
    ResumoTotalDiarioVendasCacheStrategy(),
    ResumoTotalVendasMunicipioFilialPeriodoCacheStrategy(),
  ]) {
    test('should reject a non-list payload for ${strategy.queryKey.name}', () {
      for (final invalid in ['{}', 'null', 'false', '"cached"']) {
        expect(
          () => strategy.decodePayload(utf8.encode(invalid)),
          throwsFormatException,
          reason: invalid,
        );
      }
    });
  }
}
