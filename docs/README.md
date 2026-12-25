# Colmeia task index

Pick one row. Open the linked section, then the source and test for the behavior
you are changing. Paths in guides start at the repository root unless linked.
[Rules](../.cursor/rules/rules_index.mdc) own policy. The current checkout and
its tests determine what is implemented.

| Change or symptom | Start here |
| --- | --- |
| Bootstrap, DI, shell, links, route guards | [Application](Features/application.md#navigation) |
| Login, session, profile, store access, agent approval | [Identity and scope](Features/application.md#identity-and-scope) |
| Text, themes, forms, shared UI | [Presentation](Features/application.md#presentation) |
| Visão geral, Relatórios, cards, filters, grids, export | [Reports](Features/reports.md) |
| Acompanhar vendas, map, chart rendering | [Map and charts](Features/reports.md#map-and-charts) |
| Cashback, Compras, Clientes a vencer, expiry estimate | [Cashback](Features/cashback.md) |
| Formas de pagamento, troco, aggregate limits | [Payment methods](Features/payment_methods.md) |
| SQL, RPC options, multi-agent queries, failures | [Query path](Features/socket/README.md#query-path) |
| Agent presence, REST fallback, Socket, relay, cancellation | [Transport](Features/socket/README.md#transport) |
| Facts, invalidation, scheduled refresh | [Cache](cache_repo/README.md#change-map) |
| Offline packages, Web Push, worker and updates | [PWA](install/pwa.md) |
| Setup, native updates, CI, packaging, release and deployment records | [Delivery](install/readme.md) |
| Original requirements or alternatives | [Design history](analysis/README.md) |

## Continuing a change

For open validation work, jump to [ERP expiry movements](Features/cashback.md#remaining-erp-check),
[change allocation](Features/payment_methods.md), [remote cancellation](Features/socket/README.md#open-checks),
[progressive queries](plug_server_docs_index_for_colmeia.md#integration-gaps-and-follow-ups)
or [offline and Push acceptance](install/web_guide.md#recorded-validation-and-acceptance-gaps).

For a handoff, record the affected behavior, source or symbol, checks actually run,
and the next unresolved check in the relevant topic when documenting the change.
Keep one current status there. Link dated evidence separately. A plan, a skipped
test and a successful build answer different questions.

For large files, locate headings and read the relevant range. This PowerShell
example reads the comparison of SQL batching options.

```powershell
$file = 'docs/bridge_agent_sql_api_options.md'
rg -n '^#{2,4} ' $file
$start = (Select-String -Path $file -Pattern '^## Choosing batch').LineNumber
Get-Content $file -Encoding utf8 | Select-Object -Skip ($start - 1) -First 8
```

Skip historical plans, deployment logs and sibling repositories unless
the task needs a past decision, operational evidence or an external contract.
