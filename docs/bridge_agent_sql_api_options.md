# Bridge Agent SQL API options

This is the Colmeia-facing summary for SQL bridge payloads. The normative
contract lives in `plug_server/docs/api/api_rest_bridge.md`. Reviewed against
the local hub checkout on 2026-11-08; deployed behavior still requires smoke
validation. [Integration gaps and sources](plug_server_docs_index_for_colmeia.md)
cover versioning, authorization and cross-repository follow-ups.

## Shared command envelope

REST `POST /api/v1/agents/commands` and socket `agents:command` use the same
top-level body:

```json
{
  "agentId": "agent-id",
  "command": {
    "jsonrpc": "2.0",
    "method": "sql.execute",
    "id": "client-rpc-id",
    "api_version": "2.10",
    "params": {}
  },
  "timeoutMs": 30000,
  "payloadFrameCompression": "default"
}
```

- `agentId` is required.
- `command` can be a single JSON-RPC object on REST/`agents:command`.
- REST/`agents:command` may support JSON-RPC batch arrays. Relay unary accepts
  one RPC per `relay:rpc.request`; multi-RPC relay batch requires
  `SOCKET_RELAY_BATCH_ENABLED` on hub and client (see below).
- Relay sends one JSON-RPC command inside the PayloadFrame for
  `relay:rpc.request`. Do not wrap it in the REST top-level body; the decoded
  frame starts at `{ "jsonrpc": "2.0", "method": "...", "id": ..., "params": ... }`.
- Do not send relay notifications (`id: null`); relay requires correlation.
- REST and legacy `agents:command` reject repeated `command.id` values through
  the hub's two-minute anti-replay guard (`-32014`, `replay_detected`). Colmeia
  generates a fresh wire ID for each attempt on these transports. Relay retains
  the logical operation ID across retries under its separate idempotency contract.
- Relay responses are forwarded as JSON-RPC (`result` or `error`) inside
  `relay:rpc.response`; Colmeia adapts that response to the local bridge
  envelope before invoking `AgentSqlBridgeResponse`.
- In Colmeia, `useRelay: true` selects the relay transport. `relayMode`
  selects unary vs streaming for `sql.execute`; the default is unary.
- Colmeia defaults to `api_version: "2.10"` for `sql.execute` and
  `sql.executeBatch`. Override per request only for a known legacy agent.

## Deadlines, errors and negotiated limits

- `options.timeout_ms` controls SQL execution. Body/envelope `timeoutMs`
  controls requested hub wait. The hub computes the greater of that wait and
  SQL timeout plus five seconds, capped at 360,000 ms. Without an explicit
  relay envelope timeout, its configured default is 30,000 ms.
- Colmeia's `totalTimeoutMs` is a local operation deadline covering queues,
  retries and fallback; it is not a wire field and does not extend hub waiting.
- HTTP 200 is not sufficient for success: inspect `response.item.error` and
  per-item batch errors. A known disconnected agent can return JSON-RPC
  `-32000` / `agent_offline` with `agent_disconnected_at_dispatch` under HTTP 200.
  Keep that distinct from HTTP 503 overload or mid-request disconnect.
- `relay:rpc.accepted` with `success: false` is terminal for the correlated
  attempt; do not wait for a later result and misreport the rejection as timeout.
- Effective row/batch limits depend on both hub and agent capabilities. Hub
  ceilings are not a promise of agent capacity. Observe announced relay batch
  availability and size, and existing local gates, before increasing concurrency.
- Automatic retries described here apply to analytical reads. Do not apply
  them to new side-effecting RPC methods with an unknown outcome.

## `sql.execute`

`command.method` is `sql.execute`. `params` contains:

- `sql`: normalized one-line SQL string. Colmeia must remove multiline
  whitespace before sending.
- `params`: named SQL parameters, if any.
- `client_token`: required when the agent enforces client-token policy.
- `options`: execution options.

Common `options`:

- `timeout_ms`: bridge/agent timeout in milliseconds.
- `max_rows`: result guardrail for bounded reports. The cadastro filial
  catalog uses the same cap as `CadastroFilialFilter.maxPageSize` (500) per
  `sql.execute` so `loadAll` across agents paginates in larger chunks.
- `page`, `page_size`, `cursor`: pagination fields when applicable.
- `execution_mode`: agent-specific execution behavior.
- `prefer_db_streaming`: bridge hint for DB-side streaming when the agent
  supports it; Colmeia enables it on large report/chart relay streaming
  queries. The REST datasource changes an explicit `true` to `false` on its
  outgoing copy, including REST fallback. It preserves row limits, SQL timeout,
  execution mode, parameters and the original request used by Relay. REST
  consumes one materialized response; it does not expose incremental progress.

On 2026-11-21, the same four bounded reports (per-user parcels, daily branch
municipality sales, payment-method V2 and payment-method by month) returned
5/6/9/21 rows in 170–301 ms without the explicit DB-streaming hint. With the
hint, all four reached a 20-second bridge timeout. Earlier repository runs
waited 120 seconds and received HTTP 503. This is evidence for the deployed
REST compatibility adjustment, not a SQL optimization or a guarantee about
other agents. The seven affected repository/across-agent E2E cases passed
after the change; Relay retains its streaming hint and collector.
- `multi_result`: only when the agent method explicitly supports it.

Top-level `pagination` belongs to REST/`agents:command` single `sql.execute`;
relay does not use the top-level REST pagination envelope.

## `sql.executeBatch`

`command.method` is `sql.executeBatch`. `params` contains:

- `commands`: ordered list of SQL commands.
- `commands[].sql`: normalized one-line SQL string.
- `commands[].params`: named SQL parameters, if any.
- `commands[].execution_order`: when required by the caller.
- `client_token`: required when policy is enabled.
- `options`: batch-level controls.

Common batch `options`:

- `timeout_ms`
- `max_rows`
- `transaction`
- `max_parallel_read_only_batch_items`: positive integer. Colmeia starts
  overview read-only batches at `4`; the agent keeps the final safety cap.

Batch item failures are domain results. Bridge/RPC failures still map to
transport or repository failures.

Repository audit (REST): overview and filter-options paths already use
`sql.executeBatch` where independent read-only statements share one round-trip.
Remaining `AgentSqlRepositoryExecution.execute` call sites are single-query
loads or relay streaming screens where batching does not apply without a
product change.

## Choosing batch vs `multi_result` vs JSON-RPC batch

| Mechanism | What it does | Colmeia overview |
|-----------|--------------|------------------|
| `sql.executeBatch` | Multiple `commands[]`, each with its own `params`; optional `max_parallel_read_only_batch_items` for read-only parallelism (see `plug_server/docs/snippets/agent_command_performance_options.ts`). | Main batch runs **forma pagamento** + **per-user** resumo (`OverviewBatchLoader`); section batch runs monthly/weekday/daily/etc. Filter-options and moving-average screens batch independent statements; product trend uses one combined query instead. |
| `multi_result` | Single `sql.execute`, one SQL string with multiple statements; **cannot** be combined with named `params` or pagination (`plug_server/docs/api/api_rest_bridge.md`). | **Not used** for overview (all resumo queries use `:named` binds). |
| JSON-RPC `command: []` | Up to 32 independent RPC objects in one REST body. | Not used for overview batch; relay unary still uses one RPC per `relay:rpc.request` unless relay batch is enabled (below). |

## Relay batch vs `SOCKET_BATCH_ENABLED`

Two different batch mechanisms apply on socket builds. Do not conflate them.

| Mechanism | Env flag | Transport event | What gets batched |
| --- | --- | --- | --- |
| **`agents:command` JSON-RPC batch** | `SOCKET_BATCH_ENABLED` (default `true` in bundled `default.env`) | `agents:command` with `command: [rpc, …]` (max 32) | Independent `sql.execute` / other JSON-RPC objects addressed to the **same** `agentId` within the coordinator window (`SOCKET_BATCH_WINDOW_MS`, default 8 ms). `AgentCommandBatchCoordinator` keeps one cancellable local future per caller even when callers share a wire item. Does **not** apply to `useRelay: true` SQL. |
| **Relay JSON-RPC batch** | `SOCKET_RELAY_BATCH_ENABLED` (default `true` in bundled `default.env`; code fallback `false`) | `relay:rpc.request.batch` (hub v1 shipped **2026-05-28**, ADR 0008) | Eligible unary JSON-RPC commands for one agent share a relay envelope. The connected hub advertises `relay.batch.enabled/maxItems` in `connection:ready`; the coordinator bypasses to unary when disabled and honors the announced cap. Streaming, `sql.executeBatch`, `sql.cancel`, `multi_result`, and `prefer_db_streaming` bypass it. `RelayBatchProtocolGuard` rejects explicit multi-item batches when the flag is off. |

**When to use which**

- Overview and semantic `sql.executeBatch` (`commands[]` inside one RPC) are
  unchanged — neither flag replaces `sql.executeBatch`.
- Cross-agent fan-out over **relay** benefits from `SOCKET_RELAY_BATCH_ENABLED`
  once hub staging validates batch envelopes (see
  [`docs/server_adjustments/relay_rpc_batch_protocol.md`](server_adjustments/relay_rpc_batch_protocol.md)).
- Non-relay socket SQL that still goes through `agents:command` can use
  `SOCKET_BATCH_ENABLED` without touching relay batch.
- REST transport ignores both socket batch flags; REST may still send JSON-RPC
  batch arrays on `POST /api/v1/agents/commands` per hub limits.

**Relay batch metadata:** envelope-level `requestServerTimings` and `fastPath`
propagate per batch item. Colmeia emits `fastPath` for eligible batches when
`SOCKET_RELAY_FAST_PATH_ENABLED=true`; the hub may still disable it through its
own operational kill switch. See `plug_server/docs/socket/socket_relay_protocol.md`.

### Cancellation and response ownership in `agents:command` batch

Batch coalescing does not make callers share cancellation ownership. Each
logical caller has its own local result:

- before flush, cancelling the last caller for an item removes that item from
  the queued batch;
- after flush, the caller receives a local cancellation while the physical
  batch continues for its siblings; a late response for that caller is safely
  discarded;
- `sql.cancel` bypasses batching so it is not delayed behind a coordinator
  window.

See [`Features/socket/sql_cancel_contract_colmeia_map.md`](Features/socket/sql_cancel_contract_colmeia_map.md)
for the cancellation scope order, streaming lifecycle, and QA expectations.

## `payloadFrameCompression`

This field is a bridge policy passed through REST/`agents:command` bodies or
the `relay:rpc.request` envelope. It controls how the hub re-encodes frames
toward the agent; it does not change Colmeia's consumer-to-hub PayloadFrame
contract.

Allowed values:

- `default`: auto gzip above 4096 bytes only when smaller and within 10x
  inflation guard.
- `none`: never gzip hub-to-agent frames.
- `always`: prefer gzip when eligible, still respecting the 10x guard.

## Socket behavior in Colmeia

- `AGENT_BRIDGE_TRANSPORT=socket` selects socket for agent query transport.
- Relay SQL should set `useRelay: true`; streaming-heavy SQL must also set
  `relayMode: streaming`. Plain `useRelay: true` uses relay unary by default.
- Rollout policy: large report/chart queries use relay streaming with
  `options.prefer_db_streaming: true`; lookup/options queries stay relay unary
  to avoid streaming overhead on small payloads.
- **Known unary report exceptions:**
  `RankingProdutosFaturamentoRepositoryImpl`,
  `ProdutoVendidoProdutoRankLucroRepositoryImpl`,
  `ResumoProdutoVendaLucratividadeMensalRepositoryImpl`,
  `ResumoProdutoVendaLucratividadeRepositoryImpl`,
  `ResumoProdutoVendaRepositoryImpl`,
  `MargemProdutoRepositoryImpl`,
  `ProdutoVendidoTendenciaDeVendaRepositoryImpl` (`loadPage` / `loadSummary`),
  `ProdutoVendidoTendenciaDeVendaMediaMovelRepositoryImpl`
  (`loadPage` / `loadSummary`), `ResumoTotalDiarioVendasRepositoryImpl`, and
  `ResumoTotalVendasMunicipioFilialPeriodoRepositoryImpl` (live-map parallel
  path) keep `relayMode: unary` and `prefer_db_streaming: false` because SQL
  Anywhere streaming (and older nested-subquery shapes) returned empty success
  payloads. Guarded by `agent_sql_execute_request_use_relay_guard_test.dart`.
  Revisit after an agent/hub fix. The current Colmeia unary path does not
  dispatch remote SQL cancellation; this is a client coverage gap, not absence
  of an upstream `sql.cancel` contract.
- The monthly profitability query matches the period lucratividade nested-
  subquery join shape, with `YEAR`/`MONTH` applied in a middle layer (same
  pattern as parcelas mensal) and `AnoMes` via `MAX(...)`.
  `AgentQueriesBoundedResultMaxRows.resumoProdutoVendaLucratividadeMensal` is
  400 — on the E2E SQL Anywhere agent, values around 1600+ returned empty
  success for heavy report shapes (same class of issue as billing ranking).
  It also sets `skipTransportCache: true` and retries once on empty success so
  agent replay empties do not stick on the sales chart. The short transport
  SQL cache skips caching empty success payloads globally.
- Product sales trend and moving-average trend
  (`ProdutoVendidoTendenciaDeVenda` / `…MediaMovel`) use the same
  `skipTransportCache` + empty-success retry on standalone page/summary loads;
  their screen batch paths (`sql.executeBatch`) also set `skipTransportCache`.
- Daily sales totals (`ResumoTotalDiarioVendas`), live-map period aggregates
  (`ResumoTotalVendasMunicipioFilialPeriodo`), period product profitability
  (`ResumoProdutoVendaLucratividade`), paged product sales
  (`ResumoProdutoVenda`), and the paged product-margin catalog
  (`MargemProduto`) follow unary + `skipTransportCache`. Period
  profitability also retries once on empty success; the paged product sales
  and product-margin catalog paths do not, because a legitimate empty page is
  a `TotalCount = 0` sentinel row. The live-map merged `sql.executeBatch`
  path also sets `skipTransportCache`.
- Overview read-only `sql.executeBatch` calls set
  `options.max_parallel_read_only_batch_items: 4`.
- Local performance knobs:
  - `AGENT_SQL_CACHE_TTL_MS` defaults to `5000`; use `0` to effectively
    disable cross-call reuse while preserving coalescing and the repository
    chain shape.
  - `AGENT_SQL_OVERVIEW_BATCH_MAX_PARALLEL_READ_ONLY_ITEMS` defaults to `4`;
    raise cautiously when the target agent and database have spare read
    capacity.
  - `AGENT_SQL_RELAY_STREAMING_MAX_CONCURRENT_PER_AGENT` defaults to `4`;
    reduce to `1` for fragile hubs/DBs, and validate changes with the E2E
    comparator before increasing further.
  - `AGENT_SQL_REST_MAX_INFLIGHT_PER_AGENT` defaults to `8` on REST (per-agent
    cap on concurrent `POST .../agents/commands`); set `0` to disable.
- Client protocol opt-ins: `SOCKET_RELAY_BATCH_ENABLED` (`true` in bundled
    `default.env`; code fallback `false`), `SOCKET_RELAY_FAST_PATH_ENABLED`,
    `SOCKET_REQUEST_SERVER_TIMINGS_ENABLED`. Fast-path is `true` in bundled
    `default.env` with code fallback `false`; server timings is `false`.
    See [`plug_server_docs_index_for_colmeia.md`](plug_server_docs_index_for_colmeia.md)
    ("Colmeia ↔ hub feature flags" and **Staging validation checklist**).
    Committed staging overlay (no secrets): `assets/env/staging.env`.
  - `SOCKET_CONNECTION_POOL_SIZE` must remain `1` in production. Values above
    one fail socket infrastructure registration because production DI routes a
    single `ConsumerSocketConnection`; the optional secondary pool surface is
    for explicitly constructed experiments only, not a rollout tuning knob.
- **SQL cache counters (diagnostics):** `CachingAgentQueriesRepository` exposes
  `cacheHits`, `cacheMisses`, `batchCacheHits`, `batchCacheMisses`, and
  `cacheSize` for tests and ad-hoc inspection. Production observability should
  pair those with `MetricsAgentQueriesRepository` timings and hub-side rate
  limits rather than expecting a separate in-app export job.
- `meta.outbound_compression` is not the primary tuning knob today; the
  current server runtime documents it as a no-op for response compression.
- Colmeia treats `stream_id` from legacy `agents:command_response` as
  `SocketDispatchLegacyStreamingUnsupported`; it does not pull
  `agents:command_stream_*` and does not fallback to REST for that condition.

## Measuring REST vs socket

Use `tool/compare_e2e_transports.py` for repeatable local measurements. Per-file
mode isolates slow tests; suite mode measures the full stack with one Flutter
test process and better captures socket session reuse:

```powershell
python tool/compare_e2e_transports.py --scope suite --transport both --timeout-seconds 180
```

### E2E env A/B (performance tuning)

1. Copy the performance block from `assets/env/.env.example` into
   `assets/env/local.env` (gitignored).
2. Change **one** variable per run (`AGENT_SQL_CACHE_TTL_MS`,
   `AGENT_SQL_OVERVIEW_BATCH_MAX_PARALLEL_READ_ONLY_ITEMS`,
   `AGENT_SQL_REST_MAX_INFLIGHT_PER_AGENT`, etc.).
3. Run `flutter test test/integration/e2e/ --concurrency=1` and/or the
   comparator above; optionally set `E2E_LOG_TRANSIENT=1` in the process
   environment to print mapped hub transient lines.
4. Append a row to the table in `dart_test.yaml` (E2E env A/B section) so the
   repo keeps a reproducible measurement log.

### Product trend and overview persistence

The product-trend combined path uses one tagged `UNION ALL` query; moving-average
trend retains `sql.executeBatch`. See [the implementation audit](#residual-sqlexecute-audit--product-trend)
for the distinction rather than treating both as semantic batches.

The legacy `OverviewLocalDataSource` snapshot path was removed. Historical
facts and explicitly selected PWA packages have separate storage and authorization
rules; see [cache architecture](cache_repo/architecture.md). Do not reuse a
legacy snapshot TTL as an offline permission lease.

## `mergeAll` executor matrix (reference)

`AgentQueryExecutor.mergeAllConcurrency` defaults to **16** in
[`agent_query_executor.dart`](../lib/features/agent_queries/application/orchestration/agent_query_executor.dart)
when a call site omits the parameter. Colmeia overrides that default only where
executors are registered in
[`injector_agent_queries.dart`](../lib/core/di/injector_agent_queries.dart).

**Transport (`AGENT_BRIDGE_TRANSPORT`):** merge-all waves run on top of the
shared `AgentQueriesRepository` chain (REST, socket, or socket+REST fallback).
Concurrency caps affect how many per-agent bridge calls are in flight per wave;
they do not switch transport.

| Registration block | `mergeAllConcurrency` | Row / option types (executor `T`) |
| --- | --- | --- |
| `_registerAcrossAgentQueryRepositories` | **8** | `ResumoParcelaFormaPagamentoRow`, `ResumoParcelaPorUsuarioRow`, `ResumoVendaProdutoDiarioRow`, `ResumoParcelasDiaSemanaRow`, `ResumoParcelasDiaSemanaUsuarioRow`, `ResumoParcelasAnualRow`, `ResumoParcelasFormaPagamentoPorMesRow`, `ResumoParcelasMensalRow`, `ResumoVendasDiariasPorVendedorRow`, `ResumoTotalDiarioVendasRow`, `CadastroFilialRow`, `ResumoTotalVendasMunicipioFilialDiarioRow`, `ResumoTotalVendasMunicipioFilialPeriodoRow` |
| `_registerFilterOptionsRepositories` | **8** | `ResumoVendasDiariasPorVendedorVendedorOption`, `ResumoVendasDiariasPorVendedorTextOption`, `ResumoVendasDiariasPorVendedorFilterOptionsPerAgentBatch` |

When changing concurrency, compare `MetricsAgentQueriesRepository` logs and
E2E wall-clock; see the E2E env A/B section above.

### Residual `sql.execute` audit — product trend

[`produto_vendido_tendencia_de_venda_repository_impl.dart`](../lib/features/agent_queries/data/repositories/produto_vendido_tendencia_de_venda_repository_impl.dart)
uses one unary query per page or summary attempt. `loadAll` is the first-page
compatibility entry point. The combined UI path uses **`loadPageAndSummary`**,
which executes a single tagged `UNION ALL` query over a shared CTE for the page,
summary and top movers. Moving-average `loadPageAndSummary` retains the existing
`sql.executeBatch` strategy. These unary exceptions keep `preferDbStreaming: false`;
complete catalog progress publishes validated pages without changing their SQL.


## Revisão de vendas por forma de pagamento (2026-11-23)

- Período inclusivo por data de calendário: início `>= início` e fim
  `< DATEADD(day, 1, fim)`. A validação ignora horários no mesmo dia,
  coerente com os parâmetros `yyyy-MM-dd` enviados ao agente.
- O troco é rateado exclusivamente entre DH/CH/VL/PX/PIX quando essas
  parcelas cobrem o troco. As demais formas recebem troco zero nesse caso.
  Quando o conjunto elegível é insuficiente, o rateio usa todas as parcelas.
  Isso corrige o desconto duplicado em vendas com formas mistas. O fragmento
  compartilhado também corrige os resumos mensal, semanal e por usuário.
- Valor por forma = soma das parcelas menos o troco rateado. Quantidade é
  `COUNT(DISTINCT Id)` por forma: uma venda com duas formas participa das duas
  contagens. Essa soma não equivale à quantidade global de vendas únicas.
- Preservados os filtros padrão `FrenteLoja`, `GeraFinanceiro=S` e
  `PreVenda=N`. O indicador financeiro da parcela prevalece sobre o da
  operação. Não foi inventado um filtro de cancelamento sem contrato do ERP.
- Substituído `TOP 100` por limites correspondentes ao transporte: 5.000
  grupos nos resumos por forma (V1/V2/mês), 10.000 no detalhe diário.
  Ao atingir o limite, ou divergir a contagem declarada das linhas recebidas,
  os repositórios rejeitam o resultado como incompleto. A consulta por forma
  da Visão geral aplica a mesma proteção no lote, considerando também um
  limite de transporte inferior. Não há paginação automática desses agregados;
  o limite é conservador, inclusive quando a cardinalidade é exatamente igual.
- Fatos mensais e semanais passam ao schema 2 para não reutilizar o rateio
  antigo. Snapshots de consultas têm chaves dependentes da SQL. Pacotes offline
  já publicados precisam ser atualizados online para incorporar novos valores.

Validação local: 189 testes Dart passaram, incluindo consultas, filtros,
repositórios, mapeamento de lote e cache. O teste
`tool/tests/parcel_troco_sql_test.py` executa a expressão CASE de produção em
SQLite: cinco testes cobrem formas mistas, rateio alternativo, tipos elegíveis,
ausência de troco e ausência de formas elegíveis. Isso comprova a aritmética,
não o plano de execução ou a integração SQL Anywhere. Há também um cenário
numérico no E2E V2 para executar a expressão pelo bridge.

Os 66 testes de dados da Visão geral também passaram; análise estática sem
avisos. Na tentativa real desta revisão, o teste diário recebeu HTTP 503
`Timed out waiting for agent response` após aproximadamente 120 segundos.
Os testes legados aceitam falhas transitórias: passar nesses casos não comprova
os totais reais. O cenário numérico marca explicitamente como não executado
quando o bridge retorna uma falha externa aceita pela política E2E.
Não houve alteração no plug_server nem publicação em produção nesta revisão.

A reexecução isolada do cenário numérico, inclusive pelo mesmo relay streaming
usado pelo repositório V2, retornou `RpcFailure: Not authorized`. Essa rejeição
não é suprimida pelo teste. Portanto, permanece uma falha E2E externa e a
validação dos valores no banco real está pendente de autorização/resposta do
agente. Não foram alteradas credenciais, políticas ou permissões para contornar
a rejeição. Nenhum app debug estava disponível no DTD para hot reload.

## Cashback: query contracts and current UI

Implemented in `agent_queries/{domain,data,application}/cashback`, initially based
on the eight queries in `cashback_indicadores_sql_anywhere16_v2.sql`, with the
additional purchases queries. The UI is available through Reports → Cashback
(`/sales/cashback`). No tables, indexes, business operations or Plug Server changes
are introduced.

`CashbackCatalog` contains ten indicators: flow, purchases, balance, expiring
customers, cohort, redemption time, expiry estimate, review summary, review items
and ERP situations. Purchases exposes separate summary and paginated-sales
operations. The expiry estimate remains excluded from the UI pending ERP business
validation; catalog membership does not imply availability on every database.

Current behavior is described below; dated validation entries record the scope
of each check at that time. For the published version and final release checks,
see the [release guide](install/release_guide.md) and
[production evidence](install/web_guide.md#production-release-18043--2026-12-08).

| Contrato | Entrada | Saída |
| --- | --- | --- |
| `CashbackSummaryRepository.load` | `CashbackExecution` e `CashbackSummaryQuery` selada | `CashbackSummary` |
| `CashbackDetailsRepository.loadCustomers` | execução e `CashbackCustomersFilter` | página de `CashbackCustomer` |
| `CashbackDetailsRepository.loadReviewItems` | execução e `CashbackReviewPageFilter` | página de `CashbackReviewItem` |
| `CashbackPurchasesRepository.loadSummary` | execution and `CashbackPurchasesFilter` | totals and monthly series |
| `CashbackPurchasesRepository.loadSales` | execution and `CashbackSalesFilter` | server-paginated sales |
| `LoadCashbackAcrossAgents.call` | usuário e consultas por agentId | `CashbackConsolidated`, com estado por agente |

`CashbackExecution` exige usuário e agente. `agentId` é o destino do RPC, não um
parâmetro SQL. O token é resolvido pela infraestrutura; a opção explícita serve
à orquestração e aos testes, não a componentes visuais. A execução usa a cadeia
existente de autorização, presença, limites, REST/relay e cancelamento. Logout
cancela trabalhos e impede publicação tardia, inclusive da consolidação.

### Escopo e parâmetros

- `CashbackScope` contém pares de empresa/filial por agente. Escopo vazio é
  rejeitado: a aplicação deve resolver a seleção autorizada antes de consultar.
- Histórico usa datas de calendário inclusivas, sem horário; o fim é vinculado
  como o início do dia seguinte. Datas com horário não são arredondadas.
- Saldo e clientes recebem `expiryDays` (1–365; padrão 7). Coorte recebe
  `observationDays` (1–365; padrão 7). Posição atual não aceita período histórico.
- Clientes aceitam busca literal por nome/código, presença de telefone e
  ordenação tipada. Conferência aceita conjunto de motivos e ordenação tipada.
- Página começa em 1, padrão 20 linhas, máximo 500. Filtros precedem `COUNT` e
  `ROW_NUMBER`; uma página vazia ainda retorna o total. Não há paginação global
  entre agentes nem garantia de snapshot entre páginas sucessivas.
- Valores são vinculados; nomes de colunas de ordenação vêm de enumerações.
  Restrições de tamanho dos parâmetros do bridge continuam sendo validadas.

### Semântica e consumo

Resumos não são paginados. Retornam grupos `total` e `branch`; fluxo, coorte e
estimativa também retornam `month` e `branchMonth`. Os totais distintos são
calculados diretamente na base, não pela soma de meses ou filiais. A coorte
preserva uso bruto e janela completa; estorno posterior não apaga o primeiro uso.

Saldo vigente vem de `CashbackValeSaldo.Disponivel`. Faixas são não sobrepostas:
hoje, dias 1–7, 8–30, acima de 30 e sem validade. O valor na janela configurada é
separado. Situações retornam as seis conhecidas e `UNKNOWN`, inclusive zeros;
valor nominal não representa saldo. Conferência inclui saldo conciliado nulo.

Metadados incluem usuário, agente, indicador/versão, parâmetros efetivos, data
local do banco e horário de coleta do banco (sem inferir fuso UTC). Dados
financeiros não são strings formatadas. `redemptionPercent` e `averageDays`
retornam null sem denominador/amostra. A UI não deve convertê-los para zero.

A consolidação aceita somente filtros analíticos equivalentes, preserva os
resultados e horários de cada agente e expõe completude. Médias são ponderadas;
percentuais são recalculados pelos componentes. Contagens de clientes entre
bases são por base, sem deduplicação global. Bases espelhadas não devem ser
selecionadas como fontes independentes. Datas de referência diferentes ficam
acessíveis em `referenceDates`/`hasMixedReferenceDates`.

A estimativa de vencimento permanece com `requiresBusinessValidation=true`:
sucesso técnico da SQL não comprova o tratamento de baixas de expiração pelo ERP.
Não habilitar esse KPI como valor definitivo. Nenhuma consulta comprova recompra,
ROI ou receita incremental.

### Indisponibilidade e cache

Objeto opcional ausente é classificado por diagnóstico explícito e dependências
do indicador: `cashbackResourceUnavailable`; coluna conhecida ausente:
`cashbackIncompatibleSchema`. O erro técnico e a correlação são preservados.
Permissão, política, sintaxe, timeout e conexão permanecem estados diferentes.
Classificação de um item de batch usa o mesmo mapper, sem invalidar outros itens.
As mensagens estão nos locales en/pt/pt_BR e no presenter compartilhado.

Ausência do recurso não altera presença do agente nem retorna lista vazia.
É uma falha não transitória, com verificação manual disponível. Não há cache
negativo permanente. Posição atual/coorte ignora cache de transporte; históricos
reutilizam a cadeia existente e aceitam `forceRefresh`. O limite de segurança
dos resumos é calculado pelos grupos possíveis: filiais e total, meses e total
do período, ou categorias de conferência/situação. Há uma linha extra para
detectar truncamento, com teto de 400 linhas. Atingir o limite ou receber
resultado truncado gera falha de completude e exige restringir período/filiais;
não publica totais parciais. Não houve inclusão automática em agendamentos ou pacotes
offline e não há persistência de fatos novos de cashback.

### Evidências de validação

- Testes unitários cobrem filtros, parâmetros, contagens, paginação, isolamento,
  localização, indisponibilidade, resposta incompleta e cancelamento/logout.
- E2E: `cashback_summary_repository_e2e_test.dart` e
  `cashback_details_repository_e2e_test.dart`, usando o bootstrap existente.
- A primeira base real configurada é SQL Server e não possui cashback. As nove
  operações reconheceram `cashbackResourceUnavailable`; os cenários de dados
  foram marcados como skipped, não como comprovação dos indicadores financeiros.
- Essa execução revelou a incompatibilidade de `CURRENT DATE`; a implementação
  usa `CAST(CURRENT_TIMESTAMP AS DATE)` e teste de telefone sem `LENGTH`.
- Em 08/12/2026, após trocar a base do agente E2E, o catálogo autorizado
  confirmou `isHubConnected=true` e `status=active`. A leitura limitada de
  `Customizado.Cashback` confirmou acesso real à tabela.
- O limite fixo de 10.000 linhas dos resumos reproduziu HTTP 503 por espera
  de resposta e abertura do circuito. A mesma consulta de situações retornou
  10 linhas em menos de um segundo com orçamento de 100. O agente pode ativar
  streaming automaticamente pelo `max_rows`, mesmo com poucos grupos e
  `prefer_db_streaming=false` no REST. O orçamento agora acompanha a
  cardinalidade, sem alterar os cálculos nem o `plug_server`.
- Após a correção, os nove E2E estritos passaram sem skips: sete resumos e
  duas listas. Escopo empresa/filial `(1,1)`, histórico de 01/11/2026 a
  08/12/2026 inclusivos e referência atual retornada pelo banco em 08/12/2026.
  Todos os resumos tiveram grupos com métricas não nulas e diferentes de zero.
  Foram conferidos resgate líquido, composição das faixas de saldo, coorte,
  média dentro de mínimo/máximo e reconciliação dos totais monetários de fluxo
  e estimativa com os agrupamentos mensais e por filial.
- Clientes a vencer: 37 registros, com 20 na primeira página; conferência:
  um item. Os E2E também verificam a segunda página, ausência de sobreposição
  e preservação da contagem em página vazia, exigindo dados estáveis no ERP.
- A consulta 06 passou na execução real e na reconciliação de seus grupos,
  mas permanece explicitamente uma estimativa. A validação funcional das
  baixas de expiração do ERP continua pendente; sucesso técnico não libera
  automaticamente essa estimativa para apresentação como saldo definitivo.
- A investigação adicional em 08/12/2026, na empresa/filial `(1,1)`, encontrou
  215 movimentos `GERACAO/CREDITO` e quatro `RESGATE/DEBITO`; nenhum movimento
  ocorreu no dia da validade ou depois. Há um item vencido ainda `DISPONIVEL`
  e nenhum item `EXPIRADO` nesse escopo. Não há amostra de baixa de expiração
  para determinar seu motivo, horário ou eventual estorno.
- O E2E `cashback_expiry_estimate_repository_e2e_test.dart` lê uma amostra
  limitada dos movimentos dos itens vencidos no mesmo período/escopo e
  reconstrói em Dart o saldo até o fim do dia da validade, comparando-o com
  o resumo SQL. A execução real conciliou um item com um movimento de geração.
  O teste rejeita amostra truncada e não registra identidades ou valores.
- Nenhum motivo de débito foi excluído por suposição. A consulta 06 continua
  somando créditos e subtraindo débitos até o dia da validade inclusive,
  usando a validade atualmente cadastrada, sem exigir situação `EXPIRADO`.
  Uma baixa no próprio dia, se existir, pode diminuir/zerar a estimativa sem
  representar consumo. Essas limitações estão explícitas no catálogo:
  `usesCurrentlyRegisteredExpiryDate`, `sameDayWriteOffCanReduceEstimate` e
  `expiredStatusIsNotRequired`. `requiresBusinessValidation` permanece ativo.
  Para homologar uma regra específica de baixa, falta um item real com esse
  movimento ou a definição da rotina do ERP; não é necessário gerar uma
  baixa artificial na base de produção.
- Após essa investigação, passaram dez E2E estritos e 37 testes locais de
  cashback (47 no total), incluindo a nova reconciliação independente.
- Revalidação desta correção: 37 testes locais e nove E2E (46 no total).
  Os E2E usam timeout de bridge de 30 segundos, cancelamento por teste e
  diagnóstico técnico nas falhas; nenhum dado financeiro ou identidade de
  cliente é impresso pelas evidências de sucesso.
- Verificação local em 08/12/2026: 35 testes de cashback e 61 testes de regressão
  de DI, apresentação de falhas e transporte passaram. Análise estática do
  cashback sem avisos. Builds Web release, Windows debug e Android debug
  concluídos; empacotamento PWA com 52 arquivos. Não houve publicação.
- O build Android emitiu avisos de migração futura do Kotlin Gradle Plugin e
  compatibilidade Java 8; não impediram a compilação e não foram alterados nesta
  feature. Hot reload indisponível: DTD conectado, sem aplicativo em execução.

Para exigir a execução real de todos os indicadores na base preparada, executar
os dois E2E com `--dart-define=E2E_CASHBACK_REQUIRE_SUCCESS=true`. Nesse modo,
credenciais ausentes, recurso indisponível e falhas externas falham no teste,
em vez de serem tratados como cenários não executados. A aprovação técnica não
remove a qualificação de estimativa da consulta de saldo no vencimento.

### Interface Cashback — Relatórios (08/12/2026)

- O card **Cashback** abre `/sales/cashback`, usando o shell, autenticação e
  componentes compartilhados. O seletor único de Filial resolve o agente
  autorizado, usando `SalesBranchPickerControl`, como os demais relatórios.
  O escopo interno é empresa 1 / filial 1, confirmado no catálogo da base;
  não há consolidação entre agentes.
- The selector offers flow, purchases, balance/expiry, expiring customers,
  cohort, redemption time, review summary, review items and ERP situations.
  Summaries use database aggregates; monthly charts use the returned series,
  without adding distinct customer counts across months.
- Históricos recebem período inclusivo. Posição atual usa a referência do banco.
  Janela de vencimento e observação aceitam 1–365 dias (padrão sete). Clientes
  aceitam busca e filtro de telefone. Customers, review items and purchases
  are paginated in the database (20 rows by default).
- Cards exibem valores nulos como indisponíveis, sem convertê-los em zero.
  Data de referência, coleta e limitações dos indicadores aparecem na página.
  Ausência das tabelas, schema incompatível e falhas de conexão reutilizam a
  apresentação localizada de falhas, sem interpretar indisponibilidade como
  lista vazia. A consulta 06 permanece fora do seletor, com aviso de homologação.
- `SalesCashbackController` é criado no roteamento via Provider e recebe portas
  injetadas. Revalida autorização antes das consultas, cancela ao trocar escopo
  ou invalidar sessão e descarta respostas tardias por geração. Tokens não fazem
  parte dos filtros nem são exibidos. O catálogo interno confirma o par 1/1;
  se ele estiver ausente, a consulta é bloqueada com uma mensagem localizada.
  Outros cadastros não são escolhidos automaticamente.
- Layout usa o seletor compartilhado de Filial, cards de métricas, gráfico e paginação
  compartilhados; mantém as cores dos temas. A página tem rolagem única externa.
- Validação desta interface: 54 testes locais passaram (controller, catálogo,
  localização e repositórios). Não foram adicionados widget tests. Os E2E de
  banco documentados acima validam os repositórios; não comprovam interação
  visual desta nova página. Nenhuma publicação foi executada nesta etapa.
- Análise estática da feature, traduções e novo teste: sem problemas. Build Web
  release concluído. Hot reload foi tentado via MCP, mas não havia aplicativo
  conectado ao DTD. A validação visual posterior está registrada abaixo.

#### Revisão visual da interface Cashback (08/12/2026)

- Inspeção no navegador integrado com os widgets reais e dados fictícios de uma
  prévia local: desktop 1440×900, celular 390×844 e largura 320×844 com texto a
  130%. Temas claro/escuro, campos selecionados, nomes longos, métricas, gráfico
  mensal, listas, paginação e skeleton foram inspecionados. A prévia não acessa
  produção e não substitui os E2E dos repositórios nem valida autenticação.
- Corrigido overflow horizontal confirmado pelo Flutter no botão de próxima
  página. `AppPrimaryButton` limita o texto ao espaço restante com `Flexible`,
  inclusive durante carregamento com rótulo; preserva a API e semântica.
  This initial review used inline pagination. The current details grids use
  `AppTablePaginationFooter` (page number and arrows on mobile), as documented
  in the grid review below.
- As séries do Cashback agora usam `surfaceAccent` e `onTertiaryContainer` do
  tema. Substituem amarelo de baixo contraste sobre branco e marrom pouco
  visível no tema escuro, preservando a paleta central do Colmeia.
- Contagens e totais de dias aparecem sem casas decimais artificiais; médias e
  percentuais mantêm precisão. Rodapé usa plural localizado (`1 registro`).
  A ação principal foi simplificada para `Consultar` para caber em telas estreitas.
- Initial loading uses `SalesCashbackLoading` with shared `AppSkeleton`.
  Page changes retain the displayed page and grid height while loading; a
  session/scope change clears previous data. Query errors do not leave old
  results presented as the requested page.
- Verificação final: sem erros de renderização no console dos cenários
  revalidados; análise estática sem problemas; 16 testes existentes passaram
  (botões, paginação, controller e localização). Prévia Web debug recompilada.
  Nenhum widget test novo, commit, publicação ou alteração de produção.

#### Revisão de filtros, gráficos e listas (08/12/2026)

- Janela de vencimento e observação de coorte mantêm valores independentes:
  ajustar vencimentos para 30 dias não altera silenciosamente a coorte de sete
  dias. Saldo e clientes compartilham apenas a janela de vencimento.
- Reselecionar o indicador atual preserva os filtros e não dispara outra consulta.
  Logout/troca de usuário limpa busca de clientes, filtro de telefone, janelas e
  página. Dados continuam protegidos pelo cancelamento e controle de geração.
- Quando uma alteração no ERP reduz o total e elimina a página solicitada,
  clientes e conferência voltam à última página válida (primeira quando total
  zero), com no máximo uma consulta adicional e revalidação de autorização.
  A UI usa o limite calculado pelo controller, sem outro tamanho fixo de página.
- Gráficos mensais exibem marcadores para tornar séries de um único mês visíveis.
  Cenário conferido no navegador integrado, claro/escuro, em 390×844, com dados
  fictícios e sem erros no console. Prévia Web debug recompilada.
- 50 testes de controller, contratos e repositórios passaram; seis novos casos
  cobrem isolamento das janelas, reseleção, redução de total nas duas listas e
  limpeza da busca na sessão. Não houve mudança de SQL ou acesso à produção.

O filtro de Cashback reutiliza `SalesCardFilterTrigger` e
`SalesFiltersSheetScaffold`, como os demais relatórios: resumo no card e edição
no painel com Aplicar/Limpar. A edição mantém um rascunho isolado; fechar
descarta alterações e Aplicar consulta uma única vez, revalidando a autorização.
Limpar restaura período, janela e busca, preservando a filial selecionada e o indicador.
Testes do controller cobrem descarte, aplicação única e rejeição de rascunhos
de uma sessão encerrada.
Validação do ajuste visual: prévia Web com dados fictícios, celular dark
(390 × 844) e desktop light (1280 × 900), sem erros no console.
Análise estática sem diagnósticos; 16 testes do controller e 37 testes de
domínio/dados passaram. Essa verificação não substitui o E2E no banco real.

Na UI, selecione `Utilização do cashback (coorte)` para consultar o card
`Clientes que utilizaram o cashback`. O percentual usa o total distinto da
consulta, sem somar percentuais mensais, e mostra a janela de observação
efetiva. A explicação visível registra fórmula, elegibilidade, resgates brutos
e limites de interpretação. Sem amostra elegível, o valor é `—`, não zero.
A apresentação reutiliza os cards compartilhados e mantém a consulta existente.
Validação: 53 testes de Cashback aprovados, análise estática sem diagnósticos
e hot reload aplicado.

Seletor único de Filial: 55 testes do Cashback aprovados e análise estática
sem diagnósticos. Os testes cobrem resolução do par 1/1, ausência desse cadastro,
autorização, rascunho e aplicação única. Nenhuma consulta SQL foi alterada.

Validação do seletor único (08/12/2026): prévia local com dados fictícios em
390×844 e 1280×900, nos temas dark e light. Conferidos resumo, painel e lista
de filiais, sem cortes ou sobreposições observados; console sem erros.
A prévia sem sessão/token também exibiu o estado de acesso indisponível.
Separadamente, 10 E2E passaram com `E2E_CASHBACK_REQUIRE_SUCCESS=true` no
agente `3183a9f2-429b-46d6-a339-3580e5e5cb31`: catálogo confirmou empresa 1 /
filial 1; sete resumos e duas listas executaram no banco real. Os resumos
verificam parâmetros efetivos company0/branch0 e origem dos grupos; as listas
verificam a filial dos itens. Esta evidência vale para o agente configurado,
não para todas as bases, e não representa publicação em produção.

Listas do Cashback: `SalesCashbackDetailsGrid` compõe `AppReportGrid` e
`AppTablePaginationFooter`, substituindo os cards individuais de clientes
a vencer e itens para conferência. Mantém 20 registros por página no banco,
intervalo/total e navegação numerada no desktop; no celular, página atual e
setas. Colunas permanecem acessíveis por rolagem horizontal, sem ordenação
local da página. Grid tem cabeçalho e altura limitada; paginação fica fora
da área rolável. Validação: 55 testes de Cashback e 10 testes existentes de
grid/paginação passaram, analyzer sem diagnósticos. Prévia com dados fictícios
conferida em desktop dark e celular light, incluindo rolagem horizontal,
sem erros no console. Nenhuma mudança em SQL ou publicação em produção.

Revisão do grid (08/12/2026): clientes e conferência inspecionados em desktop
e celular, nos temas dark e light, com dados fictícios. Corrigidos espaço
vazio excessivo em páginas curtas (altura acompanha linhas até o limite da
tela) e singular/plural do rodapé. Em E2E real no agente configurado, clientes
retornaram 20/17 itens nas páginas 1/2, total 37, página 3 vazia e retorno à
página 1 com mesma ordem. Conferência retornou um item, página 2 vazia e
retorno estável. Verificados escopo 1/1, total constante e ausência de
sobreposição; a identidade dos itens de conferência inclui o motivo.
Dois E2E e 28 testes locais passaram; analyzer sem diagnósticos. A navegação
real foi validada nos repositórios, separadamente da prévia visual.

### Cashback unavailable message — 2026-12-08

The agent can sanitize technical driver text and omit the missing object's name
while preserving `odbc_sql_state`. Cashback now accepts explicit `42S02`
(table/view absent) and `42S22` (column absent), in addition to the existing
restricted object-name diagnostics. Contradictory structured/text kinds and known
conflicting native codes are not reclassified. Generic `42000`/`HY000`, policy,
authorization and timeout failures do not imply missing Cashback tables.

The UI uses the localized informational “Cashback indisponível” message, explaining
that the branch lacks required tables and suggesting another branch or contacting
the system administrator. The sanitized English bridge message no longer overrides
this mapped state. Both unary and batch-item mappings are covered by regression
tests. The reported database was unavailable for direct reproduction; this change
is based on the agent's versioned error contract and unit regression tests, not a
new live verification of that database. No agent/server or SQL changes are required.

### Compras com cashback — 08/12/2026

O indicador está no seletor da página Cashback, com o mesmo seletor de Filial
dos demais relatórios. `CashbackPurchasesRepository` entrega resumo e série
mensal sem paginação, além de vendas paginadas no banco (20 por padrão, máximo
500). O escopo exige usuário autorizado, agente e par empresa/filial; o agente
é resolvido pela seleção visual e nunca é interpolado no SQL.

O período usa `DataVenda`, início inclusivo e fim exclusivo calculado a partir
do último dia inclusivo. A seleção exige `PreVenda = 'N'`, operação financeira
e valor líquido positivo de parcelas vinculadas a `Vale.Origem = 'CB'`.
As parcelas são agregadas antes da junção com o valor da venda, evitando contar
a mesma compra várias vezes. O rateio de troco reutiliza a expressão do relatório
de formas de pagamento. Outros pagamentos são somados das parcelas financeiras,
não inferidos pela diferença do valor da venda; divergências são sinalizadas.

Ticket médio = valor líquido das compras / quantidade de compras. Clientes são
distintos no período, com código positivo; vendas sem identificação aparecem
separadamente. Compras e gasto por cliente consideram somente vendas identificadas.
Divisões sem denominador retornam ausência de valor. Esses indicadores descrevem
compras que usaram cashback; não comprovam recompra, retenção ou receita incremental.

A UI apresenta cards, gráficos mensais de valor, quantidade, ticket e pagamentos,
e grid compartilhado com busca e ordenação no servidor. Busca afeta somente a lista.
Paginar/ordenar/buscar preserva o resumo e o espaço do grid durante a consulta.
Cancelamento e encerramento de sessão impedem publicação tardia. Erros de objetos
ausentes seguem a classificação existente de disponibilidade; não dependem das
tabelas `Customizado.Cashback`. Não houve expansão do agendador ou pacotes offline.

Evidência real: E2E estrito no agente configurado, empresa 1 / filial 1,
01/11/2026 a 08/12/2026, conferiu quatro vendas em dois grupos mensais. Foram
validados totais financeiros e clientes distintos, duas páginas de dois itens sem
duplicações, retorno à primeira página, busca e página vazia. A amostra não
comprova todos os cenários de cancelamento/estorno/troco do ERP. A consulta auxiliar
ao catálogo `SYS` expirou e não foi usada como evidência de estrutura completa.
Nenhuma alteração foi feita no banco, no agente ou no Plug Server.

Validação local desta entrega: 70 testes focados de Cashback passaram, assim como
o E2E estrito de compras. Compilações Web, Windows debug e Android debug concluídas.
Android emitiu avisos de atualização futura de AGP/Kotlin/plugins; não houve
migração dessas dependências nesta feature.

Revisão visual (08/12/2026): prévia local com widgets/controller reais e
repositórios fictícios, em desktop (1280 px) e celular (390 px), dark/light.
Conferidos cards, gráficos, filtros de filial/período, aplicação e cancelamento,
busca sem resultados, limpeza, ordenação, rolagem horizontal e paginação 1/2.
O rodapé manteve a posição ao trocar páginas. Corrigidos os rótulos mensais muito
próximos no celular (MM/aa), adicionada ação localizada para limpar a busca e
sincronizado o campo quando o filtro aplicado muda, sem apagar texto ainda em edição.
Analyzer dos componentes sem diagnósticos, 70 testes focados passaram e hot reload
concluído. O E2E real foi repetido com sucesso (quatro vendas, duas páginas de dois
itens); essa evidência é separada da navegação visual com dados fictícios.

Clientes a vencer: o indicador de contato preenchido consulta `Cliente.Telefone`,
não `Cliente.Celular`, incluindo filtros de presença/ausência. A UI usa
“Telefone preenchido”. O alias interno `TemCelular` e os nomes de contrato
`hasMobile`/`CashbackMobileFilter` foram preservados por compatibilidade; representam
a presença de telefone (após remover espaços), sem retornar o número.
Validação: 58 testes locais e os dois E2E de detalhes passaram; clientes
retornaram 37 registros com paginação estável usando o campo Telefone.
Analyzer sem diagnósticos.
