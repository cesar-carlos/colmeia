import 'dart:async';

import 'package:colmeia/core/errors/app_failure.dart';
import 'package:colmeia/core/errors/app_result.dart';
import 'package:colmeia/features/agent_queries/data/repositories/cadastro_filial_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/margem_produto_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/produto_vendido_produto_rank_lucro_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/produto_vendido_tendencia_de_venda_media_movel_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/produto_vendido_tendencia_de_venda_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/ranking_produtos_faturamento_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_produto_venda_lucratividade_mensal_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_produto_venda_lucratividade_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_total_diario_vendas_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/resumo_total_vendas_municipio_filial_periodo_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execute_request.dart';
import 'package:colmeia/features/agent_queries/domain/entities/agent_sql_execution_result.dart';
import 'package:colmeia/features/agent_queries/domain/entities/cadastro_filial_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/margem_produto_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/produto_vendido_produto_rank_lucro_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/produto_vendido_tendencia_de_venda_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/produto_vendido_tendencia_de_venda_media_movel_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/ranking_produtos_faturamento_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_produto_venda_lucratividade_mensal_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_diario_vendas_filter.dart';
import 'package:colmeia/features/agent_queries/domain/entities/resumo_total_vendas_municipio_filial_periodo_filter.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:result_dart/result_dart.dart';

class _EmptyBridge extends Fake implements AgentQueriesRepository {
  int calls = 0;
  int? cancelOnCall;

  @override
  Future<AppResult<AgentSqlExecutionResult>> executeSql(
    AgentSqlExecuteRequest request, {
    AgentQueriesCancelScope? cancelScope,
  }) async {
    calls++;
    if (calls == cancelOnCall) cancelScope!.cancelAll();
    return const Success<AgentSqlExecutionResult, AppFailure>(
      AgentSqlExecutionResult(rows: [], rowCount: 0),
    );
  }
}

void main() {
  final start = DateTime(2026, 4);
  final end = DateTime(2026, 4, 7);
  final trend = ProdutoVendidoTendenciaDeVendaFilter(
    periodoAtualInicio: start,
    periodoAtualFim: end,
    periodoAnteriorInicio: DateTime(2026, 3, 25),
    periodoAnteriorFim: DateTime(2026, 3, 31),
  );
  const moving = ProdutoVendidoTendenciaDeVendaMediaMovelFilter(
    quantidadeDias: 7,
  );

  late _EmptyBridge bridge;
  late AgentQueriesCancelScope scope;
  setUp(() {
    bridge = _EmptyBridge();
    scope = AgentQueriesCancelScope();
  });

  Future<AppResult<Object>> loadBranches() =>
      CadastroFilialRepositoryImpl(bridge).loadPage(
        userId: 'u',
        agentId: 'a',
        cancelScope: scope,
        filter: const CadastroFilialFilter(),
      );

  Future<AppResult<Object>> loadRanking() =>
      RankingProdutosFaturamentoRepositoryImpl(bridge).load(
        userId: 'u',
        agentId: 'a',
        cancelScope: scope,
        filter: RankingProdutosFaturamentoFilter(
          dataVendaInicio: start,
          dataVendaFim: end,
          quantidadeProdutos: 3,
        ),
      );

  final loads = <String, Future<AppResult<Object>> Function()>{
    'CadastroFilial.loadPage': loadBranches,
    'MargemProduto.loadPage': () =>
        MargemProdutoRepositoryImpl(bridge).loadPage(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: const MargemProdutoFilter(),
        ),
    'ProdutoVendidoProdutoRankLucro.loadAll': () =>
        ProdutoVendidoProdutoRankLucroRepositoryImpl(bridge).loadAll(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: ProdutoVendidoProdutoRankLucroFilter(
            dataVendaInicio: start,
            dataVendaFim: end,
          ),
        ),
    'ProdutoVendidoTendenciaDeVenda.loadPage': () =>
        ProdutoVendidoTendenciaDeVendaRepositoryImpl(bridge).loadPage(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: trend,
        ),
    'ProdutoVendidoTendenciaDeVenda.loadSummary': () =>
        ProdutoVendidoTendenciaDeVendaRepositoryImpl(bridge).loadSummary(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: trend,
        ),
    'ProdutoVendidoTendenciaDeVenda.loadPageAndSummary': () =>
        ProdutoVendidoTendenciaDeVendaRepositoryImpl(bridge).loadPageAndSummary(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          pageFilter: trend,
          summaryFilter: trend,
        ),
    'ProdutoVendidoTendenciaDeVendaMediaMovel.loadPage': () =>
        ProdutoVendidoTendenciaDeVendaMediaMovelRepositoryImpl(bridge).loadPage(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: moving,
        ),
    'ProdutoVendidoTendenciaDeVendaMediaMovel.loadSummary': () =>
        ProdutoVendidoTendenciaDeVendaMediaMovelRepositoryImpl(bridge)
            .loadSummary(
              userId: 'u',
              agentId: 'a',
              cancelScope: scope,
              filter: moving,
            ),
    'RankingProdutosFaturamento.load': loadRanking,
    'ResumoProdutoVendaLucratividade.loadAll': () =>
        ResumoProdutoVendaLucratividadeRepositoryImpl(bridge).loadAll(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: ResumoProdutoVendaLucratividadeFilter(
            dataVendaInicio: start,
            dataVendaFim: end,
          ),
        ),
    'ResumoProdutoVendaLucratividadeMensal.loadAll': () =>
        ResumoProdutoVendaLucratividadeMensalRepositoryImpl(bridge).loadAll(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: ResumoProdutoVendaLucratividadeMensalFilter(
            dataVendaInicio: start,
            dataVendaFim: end,
          ),
        ),
    'ResumoTotalDiarioVendas.load': () =>
        ResumoTotalDiarioVendasRepositoryImpl(bridge).load(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: ResumoTotalDiarioVendasFilter(
            dataVendaInicio: start,
            dataVendaFim: end,
          ),
        ),
    'ResumoTotalVendasMunicipioFilialPeriodo.load': () =>
        ResumoTotalVendasMunicipioFilialPeriodoRepositoryImpl(bridge).load(
          userId: 'u',
          agentId: 'a',
          cancelScope: scope,
          filter: ResumoTotalVendasMunicipioFilialPeriodoFilter(
            dataVendaInicio: start,
            dataVendaFim: end,
          ),
        ),
  };

  for (final load in loads.entries) {
    test('${load.key} cancels during empty retry without another SQL call', () {
      fakeAsync((time) {
        AppResult<Object>? result;
        unawaited(load.value().then<void>((value) => result = value));
        time.elapse(const Duration(milliseconds: 10));
        expect(bridge.calls, 1);
        expect(result, isNull);

        scope.cancelAll();
        time.flushMicrotasks();
        expect(result?.exceptionOrNull(), isA<OperationCancelledFailure>());
        expect(time.nonPeriodicTimerCount, 0);
        time.elapse(const Duration(seconds: 3));
        expect(bridge.calls, 1);
      });
    });
  }

  test(
    'cancellation during the first SQL call prevents scheduling a retry',
    () {
      fakeAsync((time) {
        bridge.cancelOnCall = 1;
        AppResult<Object>? result;
        unawaited(loadRanking().then<void>((value) => result = value));
        time.flushMicrotasks();
        expect(result?.exceptionOrNull(), isA<OperationCancelledFailure>());
        expect(time.nonPeriodicTimerCount, 0);
        expect(bridge.calls, 1);
      });
    },
  );

  test('branch fallback stops if the second empty response was cancelled', () {
    fakeAsync((time) {
      bridge.cancelOnCall = 2;
      AppResult<Object>? result;
      unawaited(loadBranches().then<void>((value) => result = value));
      time.elapse(const Duration(seconds: 2));
      expect(bridge.calls, 2);
      expect(result?.exceptionOrNull(), isA<OperationCancelledFailure>());
    });
  });

  test('an active scope allows exactly one retry after the original delay', () {
    fakeAsync((time) {
      AppResult<Object>? result;
      unawaited(loadRanking().then<void>((value) => result = value));
      time.elapse(const Duration(milliseconds: 1999));
      expect(bridge.calls, 1);
      expect(result, isNull);
      time.elapse(const Duration(milliseconds: 1));
      expect(result?.isSuccess(), isTrue);
      expect(bridge.calls, 2);
    });
  });
}
