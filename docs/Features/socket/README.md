# Agent queries and transport

## Query path

Start in [agent_queries](../../../lib/features/agent_queries/) with the affected
report name. For payload changes and required SQL repository E2E coverage use
[the SQL rule](../../../.cursor/rules/project_agent_sql.mdc).

| Symptom | Entry point | Focused checks |
| --- | --- | --- |
| Wrong parameter, total or row | [Queries](../../../lib/features/agent_queries/data/queries/), then matching [repository](../../../lib/features/agent_queries/data/repositories/) and model | [Data tests](../../../test/features/agent_queries/data/) and corresponding [live test](../../../test/integration/e2e/) |
| Cross-agent merge or partial result | [Executor](../../../lib/features/agent_queries/application/orchestration/agent_query_executor.dart) and [strategy matrix](../../bridge_agent_sql_api_options.md#mergeall-executor-matrix-reference) | [Executor tests](../../../test/features/agent_queries/data/orchestration/agent_query_executor_test.dart) |
| Duplicate request, stale response, deadline or retry | [Repository chain](../../../lib/features/agent_queries/data/repositories/agent_queries_repository_chain_factory.dart) | [Decorator order](../../../test/features/agent_queries/data/repositories/agent_queries_repository_chain_factory_test.dart) |
| RPC fields or batch semantics | [Envelope](../../bridge_agent_sql_api_options.md#shared-command-envelope), [execute](../../bridge_agent_sql_api_options.md#sqlexecute) or [batch](../../bridge_agent_sql_api_options.md#sqlexecutebatch) | [Datasource tests](../../../test/features/agent_queries/data/datasources/) |
| Error shown to a user | [Presenter](../../../lib/features/agent_queries/presentation/agent_query_failure_presentation.dart) and [localization](../../../lib/features/agent_queries/presentation/localization/) | [Failure presentation tests](../../../test/features/agent_queries/presentation/) |

## Transport

- **Presence** starts in the [socket stream](../../../lib/features/client_agents/data/socket/socket_agent_presence_stream.dart)
  and [poller](../../../lib/features/client_agents/application/services/agent_presence_poller.dart).
  Check [controller reconciliation](../../../test/features/client_agents/presentation/controllers/client_agents_controller_presence_test.dart).
  An offline agent alone cannot determine browser connectivity.
- **REST, Socket and relay selection** starts at [transport DI](../../../lib/core/di/injector_agent_queries_transport.dart)
  and the matching [datasource](../../../lib/features/agent_queries/data/datasources/).
  Compare [client flags](../../plug_server_docs_index_for_colmeia.md#colmeia--hub-feature-flags)
  with [relay wiring tests](../../../test/core/di/injector_agent_queries_relay_test.dart).
- **Connection and dispatch** use [core/socket](../../../lib/core/socket/) and
  [focused tests](../../../test/core/socket/). Read the [Socket contract](../../plug_server_docs_index_for_colmeia.md#socket-contract-used-by-colmeia)
  only for wire behavior.

## Open checks

The [cancel command](../../../lib/core/socket/agent_sql_cancel_command.dart) sends
`stream_id`. The [last hub review](sql_cancel_contract_colmeia_map.md#confirmed-wire-gap)
requires an execution or request identity. Verify today's contract and remote
acknowledgment before claiming an abort. For rollout and progressive-query
checks use [integration gaps](../../plug_server_docs_index_for_colmeia.md#integration-gaps-and-follow-ups).

## Design history

For earlier decisions only, see [channel plan](socket_consumer_channel_plan.md),
[connection](consumer_socket_connection_design.md), [presence](agent_presence_realtime_design.md),
[dispatcher](socket_command_dispatcher_design.md), [batch coordinator](agent_command_batch_coordinator_design.md),
[relay proposal](relay_batch_future_spec.md), [performance](socket_channel_performance_review.md),
[rollout](socket_production_rollout_runbook.md), [notes](project-notes.md),
[hub snapshots](../../plug_server/README.md) and [server handoffs](../../server_adjustments/README.md).
