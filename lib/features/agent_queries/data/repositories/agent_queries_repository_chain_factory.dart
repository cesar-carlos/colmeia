import 'package:colmeia/core/socket/per_agent_concurrency_gate.dart';
import 'package:colmeia/features/agent_queries/data/datasources/agent_queries_remote_datasource.dart';
import 'package:colmeia/features/agent_queries/data/repositories/adaptive_timeout_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/agent_queries_repository_impl.dart';
import 'package:colmeia/features/agent_queries/data/repositories/caching_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/circuit_breaker_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/coalescing_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/deadline_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/gated_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/metrics_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/rest_inflight_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/repositories/retrying_agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/data/scheduling/scheduled_query_snapshots.dart';
import 'package:colmeia/features/agent_queries/domain/ports/agent_queries_cancel_scope.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_queries_repository.dart';
import 'package:colmeia/features/agent_queries/domain/repositories/agent_sql_execution_eligibility_port.dart';

class AgentQueriesRepositoryChain {
  const AgentQueriesRepositoryChain({
    required this.repository,
    required this.decorators,
    required this.metricsRepository,
    required this.cachingRepository,
    required this.coalescingRepository,
  });

  final AgentQueriesRepository repository;

  /// Outermost-to-innermost chain names, useful for logs and tests.
  final List<String> decorators;

  /// Inner metrics decorator (latency / periodic logs). Same instance the
  /// chain wires below [AdaptiveTimeoutAgentQueriesRepository].
  final MetricsAgentQueriesRepository metricsRepository;

  /// In-memory SQL result cache wired outside [MetricsAgentQueriesRepository].
  final CachingAgentQueriesRepository cachingRepository;

  /// In-flight dedupe decorator between cache and retry.
  final CoalescingAgentQueriesRepository coalescingRepository;
}

abstract final class AgentQueriesRepositoryChainFactory {
  static AgentQueriesRepositoryChain build({
    required AgentQueriesRemoteDataSource remoteDataSource,
    required AgentSqlExecutionEligibilityPort eligibility,
    required int maxCacheSize,
    Duration cacheTtl = CachingAgentQueriesRepository.defaultCacheTtl,
    Duration? catalogCacheTtl =
        CachingAgentQueriesRepository.defaultCatalogCacheTtl,
    int agentSqlRestMaxInflightPerAgent = 0,
    int agentSqlRestMaxWaitersPerAgent = 16,
    Duration agentSqlRestAcquireWait = const Duration(seconds: 5),
    void Function(AgentQueriesCancelScope)? bindCancelScope,
    ScheduledQuerySnapshots Function(AgentQueriesRepository)?
    scheduledSnapshots,
    bool diagnosticsEnabled = false,
  }) {
    final base = AgentQueriesRepositoryImpl(remoteDataSource);

    final retryingDelegate = agentSqlRestMaxInflightPerAgent > 0
        ? RestInflightAgentQueriesRepository(
            delegate: base,
            gate: PerAgentConcurrencyGate(
              maxInflightPerAgent: agentSqlRestMaxInflightPerAgent,
              maxWaitersPerAgent: agentSqlRestMaxWaitersPerAgent,
              maxWaitForSlot: agentSqlRestAcquireWait,
            ),
          )
        : base;

    final metrics = MetricsAgentQueriesRepository(
      delegate: retryingDelegate,
    );

    final adaptiveTimeout = AdaptiveTimeoutAgentQueriesRepository(
      delegate: metrics,
    );

    final retrying = RetryingAgentQueriesRepository(
      delegate: adaptiveTimeout,
    );

    // Only the final outcome of a shared execution reflects hub health.
    // Cache hits and additional subscribers must never touch the circuit.
    final circuitBreaker = CircuitBreakerAgentQueriesRepository(
      delegate: retrying,
    );

    final coalescing = CoalescingAgentQueriesRepository(
      delegate: circuitBreaker,
    );

    final caching = CachingAgentQueriesRepository(
      delegate: coalescing,
      cacheTtl: cacheTtl,
      catalogCacheTtl: catalogCacheTtl,
      maxCacheSize: maxCacheSize,
    );
    metrics.sqlCache = caching;

    final gated = GatedAgentQueriesRepository(
      delegate: caching,
      eligibility: eligibility,
    );

    final repository = DeadlineAgentQueriesRepository(
      delegate: scheduledSnapshots?.call(gated) ?? gated,
      bindCancelScope: bindCancelScope,
      diagnosticsEnabled: diagnosticsEnabled,
    );

    final decorators = <String>[
      'DeadlineAgentQueriesRepository',
      if (scheduledSnapshots != null) 'ScheduledQuerySnapshots',
      'GatedAgentQueriesRepository',
      'CachingAgentQueriesRepository',
      'CoalescingAgentQueriesRepository',
      'CircuitBreakerAgentQueriesRepository',
      'RetryingAgentQueriesRepository',
      'AdaptiveTimeoutAgentQueriesRepository',
      'MetricsAgentQueriesRepository',
      if (agentSqlRestMaxInflightPerAgent > 0)
        'RestInflightAgentQueriesRepository',
      'AgentQueriesRepositoryImpl',
    ];

    return AgentQueriesRepositoryChain(
      repository: repository,
      decorators: decorators,
      metricsRepository: metrics,
      cachingRepository: caching,
      coalescingRepository: coalescing,
    );
  }
}
