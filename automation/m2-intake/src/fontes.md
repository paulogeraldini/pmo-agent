<!-- Fonte única das conversas varridas pela M2. Copiada de status-report-semanal/references/fontes.md (parte do Teams). Ajuste aqui e rode build.sh. -->
# Fontes da varredura do Teams (M2)

## Pessoas no escopo

Mensagens destas quatro pessoas são o núcleo da varredura.

| Pessoa | Papel | Endereços |
|---|---|---|
| Paulo Denis Theodorowicz Geraldini | Gerente de Dados | paulo.geraldini@coopercard.com.br |
| Gabriel Messias Preste da Silva | Engenheiro de Dados | gabriel.preste@coopercard.com.br |
| Matheus de Simone Nogaroli | Analista de Dados PL II | matheus.nogaroli@coopercard.com.br (login) e matheus.nogaroli@eurogardenmaringa.com.br (e-mail principal) — buscar pelos dois |
| Sadraque Freire Sampaio | Analista de Dados PL II | sadraque.sampaio@coopercard.com.br |

Pessoas das áreas aparecem nos chats; use as mensagens delas como contexto (pedidos, validações), mas o filtro principal é pelas quatro acima.

## Chats de área e de gestão (sempre varrer)

| Chat | chatId |
|---|---|
| Dados e BI - Comercial | 19:06e7602e69fc49799ff1721c10342c9d@thread.v2 |
| Dados e BI - Administrativo | 19:c5918735d2784b68bd81804906e4339a@thread.v2 |
| Dados e BI - Financeiro e Contabilidade | 19:06235331147a48c49eeb4b744d27cc70@thread.v2 |
| Dados e BI - Call Center | 19:419a4f39efca4596a8a76474a385c5da@thread.v2 |
| Dados e BI - Operacional | 19:7a7657e10a9a46b5ac085e9460bbaf10@thread.v2 |
| Dados e BI - Cobrança | 19:ab0c6fb22a3b42a1b2bcd84d62560e86@thread.v2 |
| Dados e BI - Processos, Produtos e Projetos | 19:f0f615a466ff45a18242c2f3ee63180a@thread.v2 |
| Dados e BI - Crédito | 19:f6fe0b69de36432d858c3b0267ae1f03@thread.v2 |
| Dados e BI - GRCCI | 19:ad244082bdbc4841af177dbdc65d7622@thread.v2 |
| Gerência Dados e BI | 19:d883c8fb3a294a4c9d2b4165a5cffaaa@thread.v2 |
| Dados e BI - Cargas | 19:b28e0a6c732444cb974b4049762d4233@thread.v2 |

No chat "Gerência Dados e BI", os cards automáticos enviados por "Workflows" (avisos de card novo e alertas do PMO Agent) nunca viram demanda; use os avisos de card novo só para achar o número do card numa conclusão. Se aparecer um chat novo chamado "Dados e BI - ...", inclua e avise no resumo.

## Chats de reunião por tema (varrer quando tiverem mensagens na semana)

Regra: entra todo chat de reunião (`19:meeting_...`) com mensagens no período, do qual Paulo, Gabriel, Matheus ou Sadraque participem, e cujo tema seja de trabalho da área. Na dúvida sobre a relevância, liste em "Assuntos novos" para o Paulo decidir.

Conhecidos em out/2026:

| Tema | chatId |
|---|---|
| Alinhamentos Atualização/Migração BI D08 RAV (QlikView)/Power BI | 19:meeting_MDhmY2U0ZGUtZmYwYy00MjcyLWEzZmQtNjMzZWNkNGZhZjNi@thread.v2 |
| Transações Negadas | 19:meeting_NjVhYTUzNjItMDA1Yy00NmVmLTg1MDEtMTFiYjJjZDMwZTlk@thread.v2 |
| Dados Interchange | 19:meeting_OTZmYjUwYjktODlkNC00ZjZmLThiZGYtNWY1MzJkOTNmNWNm@thread.v2 |
| Validação códigos de retorno VISA | 19:meeting_NzliY2EwZDYtZjQ0YS00ZTMxLTk3ZGQtN2RhY2FmZGNkZjNh@thread.v2 |
| Comissionamento prática | 19:meeting_YzRkNjJkYWUtYjljZS00NzdhLWFlNWEtNmRiYzRjZTJkZmYw@thread.v2 |

Grupo de tema (não é reunião, mas segue a mesma regra):

| Tema | chatId |
|---|---|
| demanda - saldo garantia visa + transacoes | 19:f298bd8a3b93444281b3fa26dd994d1a@thread.v2 |

## Chats 1:1 (varrer)

Entram todos os 1:1 com mensagens no período, tanto com o time (Gabriel, Matheus, Sadraque) quanto com qualquer pessoa da organização. O teste de 20/10 mostrou que pedidos das áreas (ex.: Financeiro, Sydle) e andamentos de itens do slide (ex.: Glossário, explicação de pico de capacity) muitas vezes só aparecem em 1:1.

Como o volume é alto, aproveite só o que vira ação para Dados:

- pedido novo de uma área para Dados;
- prazo combinado, bloqueio ou validação pedida a Dados;
- incidente (capacity, refresh, carga, indisponibilidade) que ainda não tem card.

Ignore conversa social, combinação de horário, links soltos sem contexto e mensagens de uma palavra ("ok", "atualizado...") que não digam a que item se referem; nesse caso, só use se o contexto do mesmo chat deixar claro o item.

## Canais (varrer só posts do time)

Posts do Paulo e do time em canais entram, porque é por canal que saem comunicados para as áreas (ex.: avisos de indisponibilidade do Qlik Sense na atualização para o Patch 7, em 19/10, no canal 19:J1thGvtNuclmzC6LuJ6nr1arBaWy4NdkkrtdDNfTA441@thread.tacv2).

## Fora do escopo do Teams

- Canal da Campanha Números da Sorte (19:w0yoxJGAidf9UDs5w4JIrGj10DYTrNKdpMLEo-gZp_81@thread.tacv2): posts diários automáticos de contagem de clientes.
- Comunicados gerais da empresa que não sejam de Dados (ex.: alertas de segurança do RH/TI).
- Chats de outros times sem relação com Dados (ex.: conciliador de boletos – time dev), a menos que tragam entrega ou pedido para Dados.
