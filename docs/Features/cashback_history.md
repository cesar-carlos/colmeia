# Cashback validation and UI review history

The initial implementation used `cashback_indicadores_sql_anywhere16_v2.sql` as
a reference. These records cover successive checks on 2026-12-08. Test counts, datasets and UI
details refer to the step described. Use the [current implementation](cashback.md)
and [query contracts](cashback_contracts.md) for changes.

- [Repository and ERP samples](#evidências-de-validação)
- [Screen and filters](#interface-cashback--relatórios-08122026)
- [Sanitized errors](#cashback-unavailable-message--2026-12-08)
- [Purchases and phone field](#compras-com-cashback--08122026)
- [Release](../install/release_history.md#version-18043--2026-12-08) and
  [Web deployment](../install/web_history.md#production-release-18043--2026-12-08)

## Evidências de validação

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

## Interface Cashback — Relatórios (08/12/2026)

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

### Revisão visual da interface Cashback (08/12/2026)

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

### Revisão de filtros, gráficos e listas (08/12/2026)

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

## Cashback unavailable message — 2026-12-08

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

## Compras com cashback — 08/12/2026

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
