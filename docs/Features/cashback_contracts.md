# Cashback query contracts

For navigation, filters, grids and tests use the [implementation map](cashback.md).
The [catalog](../../lib/features/agent_queries/domain/cashback/cashback_catalog.dart)
describes ten indicators. Purchases have separate summary and
paginated sales operations. Catalog membership does not guarantee that a
database supplies the required schema. Expiry estimation awaits ERP validation.

## Repository ports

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

## Escopo e parâmetros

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

## Semântica e consumo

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

## Indisponibilidade e cache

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
dos resumos de `CashbackSql` é calculado pelos grupos possíveis: filiais e total, meses e total
do período, ou categorias de conferência/situação. Há uma linha extra para
detectar truncamento, com teto de 400 linhas. Atingir o limite ou receber
resultado truncado gera falha de completude e exige restringir período/filiais;
não publica totais parciais. Não houve inclusão automática em agendamentos ou pacotes
offline e não há persistência de fatos novos de cashback.

Explicit ODBC states `42S02` and `42S22` can identify a missing table/view or
column even when the driver message is sanitized. Check the
[failure mapper](../../lib/features/agent_queries/data/cashback/cashback_failure_mapper.dart)
for conflicting evidence. Generic `42000` and `HY000` alone are insufficient.

## Purchases

The [purchases query](../../lib/features/agent_queries/data/cashback/cashback_purchases_sql.dart)
has its own summary limit of 402 rows. The [repository](../../lib/features/agent_queries/data/cashback/cashback_purchases_repository_impl.dart)
checks the declared result count and reconciles monthly sale counts with the total.
The shared [change allocation](payment_methods.md) affects these totals.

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

## Expiring customers

Phone presence comes from `Cliente.Telefone` after trimming spaces. The legacy
alias `TemCelular`, `hasMobile` and `CashbackMobileFilter` still represent this
flag. The query does not return the number. See the [dated samples](cashback_history.md)
for pagination evidence and the limits of the ERP checks.
