import 'package:colmeia/core/network/auth_session_events.dart';
import 'package:colmeia/features/agent_queries/application/cashback/load_cashback_across_agents.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_executor.dart';
import 'package:colmeia/features/agent_queries/application/orchestration/agent_query_plan_builder.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_details_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_execution.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_purchases_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/cashback/cashback_summary_repository_impl.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_consolidated.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_purchases.dart';
import 'package:colmeia/features/agent_queries/domain/cashback/cashback_repositories.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_query_target_resolver.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/client_agents/domain/repositories/agent_client_token_reader.dart';
import 'package:get_it/get_it.dart';

void registerInjectorCashback(GetIt sl) {
  sl.registerLazySingleton<CashbackQueryExecution>(
    () => CashbackQueryExecution(
      sl<AgentQueriesRepository>(),
      sl<AgentClientTokenReader>(),
      sl<AuthSessionEvents>(),
    ),
    dispose: (value) => value.dispose(),
  );
  sl.registerLazySingleton<CashbackSummaryRepository>(
    () => CashbackSummaryRepositoryImpl(sl<CashbackQueryExecution>()),
  );
  sl.registerLazySingleton<CashbackDetailsRepository>(
    () => CashbackDetailsRepositoryImpl(sl<CashbackQueryExecution>()),
  );
  sl.registerLazySingleton<CashbackPurchasesRepository>(
    () => CashbackPurchasesRepositoryImpl(sl<CashbackQueryExecution>()),
  );
  sl.registerFactory<LoadCashbackAcrossAgents>(
    () => LoadCashbackAcrossAgents(
      sl<AgentQueryTargetResolver>(),
      sl<AgentQueryPlanBuilder>(),
      AgentQueryExecutor<CashbackAgentOutcome>(),
      sl<CashbackSummaryRepository>(),
      sl<AuthSessionEvents>(),
    ),
  );
}
