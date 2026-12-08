import 'package:colmeia/app/router/app_routes.dart';
import 'package:colmeia/core/di/injector.dart';
import 'package:colmeia/core/di/injector_agent_queries.dart';
import 'package:colmeia/core/errors/retry_after_gate.dart';
import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_cadastro_filial_page_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_grupo_produto_options_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_marca_produto_options_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_margem_produto_page_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_produto_vendido_produto_rank_lucro_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_produto_vendido_tendencia_de_venda_media_movel_page_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_produto_vendido_tendencia_de_venda_media_movel_screen_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_produto_vendido_tendencia_de_venda_screen_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_produto_vendido_tendencia_de_venda_use_case.dart';
import 'package:colmeia/features/agent_queries/application/usecases/load_ranking_produtos_faturamento_use_case.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/notas_entrada_itens_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/notas_entrada_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/notas_entrada_resumo_fornecedor_repository.dart';
import 'package:colmeia/features/sales/application/load_margem_produto_rows_for_share_use_case.dart';
import 'package:colmeia/features/sales/application/load_media_movel_rows_for_share_use_case.dart';
import 'package:colmeia/features/sales/application/load_notas_entrada_resumo_fornecedor_rows_for_share_use_case.dart';
import 'package:colmeia/features/sales/application/load_notas_entrada_rows_for_share_use_case.dart';
import 'package:colmeia/features/sales/application/load_sales_daily_totals_use_case.dart';
import 'package:colmeia/features/sales/application/load_sales_live_map_use_case.dart';
import 'package:colmeia/features/sales/application/load_sales_monthly_pnl_screen_batch_use_case.dart';
import 'package:colmeia/features/sales/application/resolve_sales_agent_client_token_use_case.dart';
import 'package:colmeia/features/sales/application/sales_session_service.dart';
import 'package:colmeia/features/sales/domain/load_available_agents_for_sales.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_cashback_controller.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_live_map_controller.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_notas_entrada_controller.dart';
import 'package:colmeia/features/sales/presentation/controllers/sales_notas_entrada_itens_controller.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_cashback_hub_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_daily_totals_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_hub_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_live_map_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_margem_produto_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_monthly_pnl_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_notas_entrada_itens_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_notas_entrada_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_produto_rank_lucro_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_produto_tendencia_media_movel_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_produto_tendencia_page.dart';
import 'package:colmeia/features/sales/presentation/pages/sales_ranking_produtos_faturamento_page.dart';
import 'package:colmeia/features/sales/presentation/sales_notas_entrada_itens_route_extra.dart';
import 'package:colmeia/l10n/app_localizations.dart';
import 'package:colmeia/shared/widgets/navigation/app_shell_under_construction_page.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

void _wireSalesAgentSqlRelayCancel(AgentQueriesCancelScope scope) {
  wireAgentQueriesCancelScopeHandlers(getIt, scope);
}

List<RouteBase> buildSalesRoutes() {
  final sessionService = getIt<SalesSessionService>();
  final loadSalesAvailableAgentsUseCase = getIt<LoadAvailableAgentsForSales>();
  final resolveSalesAgentClientTokenUseCase =
      getIt<ResolveSalesAgentClientTokenUseCase>();

  return <RouteBase>[
    GoRoute(
      name: AppRoute.sales.name,
      path: AppRoute.sales.path,
      builder: (context, state) => const SalesHubPage(),
    ),
    GoRoute(
      name: AppRoute.salesMonitoring.name,
      path: AppRoute.salesMonitoring.path,
      builder: (context, state) =>
          ChangeNotifierProvider<SalesLiveMapController>(
            create: (_) => SalesLiveMapController(
              sessionService: sessionService,
              loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
              loadSalesLiveMapUseCase: getIt<LoadSalesLiveMapUseCase>(),
              retryAfterGate: getIt<RetryAfterGate>(),
              relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
            ),
            child: const SalesLiveMapPage(),
          ),
    ),
    GoRoute(
      name: AppRoute.salesNotasEntradaItens.name,
      path: AppRoute.salesNotasEntradaItens.path,
      builder: (context, state) {
        final extra = SalesNotasEntradaItensRouteExtra.tryParse(state.extra);
        final pathCompraId = int.tryParse(
          state.pathParameters['compraId'] ?? '',
        );
        final compraId = extra?.note.compraId ?? pathCompraId ?? 0;
        return ChangeNotifierProvider<SalesNotasEntradaItensController>(
          create: (_) => SalesNotasEntradaItensController(
            sessionService: sessionService,
            resolveSalesAgentClientToken: resolveSalesAgentClientTokenUseCase,
            repository: getIt<NotasEntradaItensRepository>(),
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
            compraId: compraId,
            initialAgentId: extra?.agentId,
            note: extra?.note,
          ),
          child: const SalesNotasEntradaItensPage(),
        );
      },
    ),
    GoRoute(
      name: AppRoute.salesCard.name,
      path: AppRoute.salesCard.path,
      builder: (context, state) {
        final cardId = state.pathParameters['cardId'];
        final l10n = AppLocalizations.of(context);
        if (cardId == null) {
          return AppShellUnderConstructionPage(
            sectionTitle: l10n.shellNavSalesLabel,
          );
        }

        if (cardId == 'cashback') {
          return ChangeNotifierProvider<SalesCashbackController>(
            create: (_) => SalesCashbackController(
              targets: getIt<AgentQueryTargetResolver>(),
              branches: getIt<LoadCadastroFilialPageUseCase>(),
              summaries: getIt<CashbackSummaryRepository>(),
              details: getIt<CashbackDetailsRepository>(),
              purchases: getIt<CashbackPurchasesRepository>(),
              events: getIt<AuthSessionEvents>(),
              cancelBinder: _wireSalesAgentSqlRelayCancel,
            ),
            child: const SalesCashbackHubPage(),
          );
        }

        if (cardId == 'produto_rank_lucro') {
          return SalesProdutoRankLucroPage(
            sessionService: sessionService,
            loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
            resolveSalesAgentClientTokenUseCase:
                resolveSalesAgentClientTokenUseCase,
            loadProdutoVendidoProdutoRankLucroUseCase:
                getIt<LoadProdutoVendidoProdutoRankLucroUseCase>(),
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
          );
        }

        if (cardId == 'ranking_produtos_faturamento') {
          return SalesRankingProdutosFaturamentoPage(
            sessionService: sessionService,
            loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
            resolveSalesAgentClientTokenUseCase:
                resolveSalesAgentClientTokenUseCase,
            loadRankingProdutosFaturamentoUseCase:
                getIt<LoadRankingProdutosFaturamentoUseCase>(),
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
          );
        }

        if (cardId == 'margem_produto') {
          return SalesMargemProdutoPage(
            sessionService: sessionService,
            loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
            resolveSalesAgentClientTokenUseCase:
                resolveSalesAgentClientTokenUseCase,
            loadMargemProdutoPageUseCase: getIt<LoadMargemProdutoPageUseCase>(),
            loadRowsForShareUseCase:
                getIt<LoadMargemProdutoRowsForShareUseCase>(),
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
          );
        }

        if (cardId == 'monthly_pnl' || cardId == 'parcelas_mensal_12m') {
          return SalesMonthlyPnlPage(
            sessionService: sessionService,
            loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
            loadSalesMonthlyPnlScreenBatchUseCase:
                getIt<LoadSalesMonthlyPnlScreenBatchUseCase>(),
            resolveSalesAgentClientTokenUseCase:
                resolveSalesAgentClientTokenUseCase,
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
          );
        }

        if (cardId == 'resumo_total_diario_vendas') {
          return SalesDailyTotalsPage(
            sessionService: sessionService,
            loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
            loadSalesDailyTotalsUseCase: getIt<LoadSalesDailyTotalsUseCase>(),
            resolveSalesAgentClientTokenUseCase:
                resolveSalesAgentClientTokenUseCase,
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
          );
        }

        if (cardId == 'produto_tendencia_venda') {
          return SalesProdutoTendenciaPage(
            sessionService: sessionService,
            loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
            resolveSalesAgentClientTokenUseCase:
                resolveSalesAgentClientTokenUseCase,
            loadTrendScreenUseCase:
                getIt<LoadProdutoVendidoTendenciaDeVendaScreenUseCase>(),
            loadTrendPageUseCase:
                getIt<LoadProdutoVendidoTendenciaDeVendaUseCase>(),
            loadGrupoProdutoOptionsUseCase:
                getIt<LoadGrupoProdutoOptionsUseCase>(),
            loadMarcaProdutoOptionsUseCase:
                getIt<LoadMarcaProdutoOptionsUseCase>(),
            loadCadastroFilialPageUseCase:
                getIt<LoadCadastroFilialPageUseCase>(),
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
          );
        }

        if (cardId == 'produto_tendencia_venda_media_movel') {
          return SalesProdutoTendenciaMediaMovelPage(
            sessionService: sessionService,
            loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
            resolveSalesAgentClientTokenUseCase:
                resolveSalesAgentClientTokenUseCase,
            loadTrendScreenUseCase:
                getIt<
                  LoadProdutoVendidoTendenciaDeVendaMediaMovelScreenUseCase
                >(),
            loadTrendPageUseCase:
                getIt<
                  LoadProdutoVendidoTendenciaDeVendaMediaMovelPageUseCase
                >(),
            loadGrupoProdutoOptionsUseCase:
                getIt<LoadGrupoProdutoOptionsUseCase>(),
            loadMarcaProdutoOptionsUseCase:
                getIt<LoadMarcaProdutoOptionsUseCase>(),
            loadCadastroFilialPageUseCase:
                getIt<LoadCadastroFilialPageUseCase>(),
            loadRowsForShareUseCase: getIt<LoadMediaMovelRowsForShareUseCase>(),
            relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
          );
        }

        if (cardId == 'notas_entrada') {
          return ChangeNotifierProvider<SalesNotasEntradaController>(
            create: (_) => SalesNotasEntradaController(
              sessionService: sessionService,
              loadSalesAvailableAgentsUseCase: loadSalesAvailableAgentsUseCase,
              resolveSalesAgentClientToken: resolveSalesAgentClientTokenUseCase,
              notasEntradaRepository: getIt<NotasEntradaRepository>(),
              resumoFornecedorRepository:
                  getIt<NotasEntradaResumoFornecedorRepository>(),
              loadRowsForShare: getIt<LoadNotasEntradaRowsForShareUseCase>(),
              loadSummaryRowsForShare:
                  getIt<LoadNotasEntradaResumoFornecedorRowsForShareUseCase>(),
              relayCancelScopeBinder: _wireSalesAgentSqlRelayCancel,
            ),
            child: const SalesNotasEntradaPage(),
          );
        }

        return AppShellUnderConstructionPage(
          sectionTitle: l10n.shellNavSalesLabel,
        );
      },
    ),
  ];
}
