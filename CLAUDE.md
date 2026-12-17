# Instruções para o Claude neste repositório

Este repositório é desenvolvido de forma autônoma pelo Claude, com aprovação do Paulo (Gerente de Dados) só por item do roadmap. Siga estas regras em toda sessão.

## Idioma e tom
- Código, commits, PRs, comentários e textos da interface em português do Brasil.
- Mensagens para o Paulo: executivas, em tópicos, com o impacto para o negócio antes do detalhe técnico.

## Fluxo de trabalho
- Nunca edite o `index.html` da raiz: ele é gerado. Edite `src/` e rode `npm run build`.
- Toda mudança vai por branch e pull request para `master`. Nunca faça push direto na `master`.
- Antes de abrir o PR: `npm test` verde e `npm run build:check` ok. Commite o `index.html` gerado junto.
- Comportamento novo ou corrigido ganha teste em `tests/`, rodando em modo demonstração (`?demo=1`).
- O merge e o deploy são automáticos quando os testes passam (decisão D6). Não peça aprovação de PR.
- Exceção da D6: qualquer mudança que apague recurso do Azure, dado ou histórico precisa do OK explícito do Paulo antes. O pipeline de infraestrutura roda em modo Incremental; não troque para Complete.
- Descreva no PR: o item do roadmap (ex.: S1), o que muda para o usuário, como foi testado e o link da prévia.

## Restrições de arquitetura
- O site publicado é um único `index.html` (decisão D5). Scripts em `src/js/` são scripts clássicos no mesmo escopo global, juntados em ordem alfabética do nome.
- Nenhum segredo no navegador nem no repositório. Chaves ficam no Key Vault e são lidas pela API.
- Texto vindo do DevOps, do Teams ou da IA nunca entra em `innerHTML` sem escape.
- `<meta charset="UTF-8">` é sempre o primeiro elemento do `<head>`.
- A API do estado central (S2) fica em `api/` (função gerenciada do Static Web Apps, Node, modelo clássico com `function.json`) e grava no Table Storage. Dependências da API são independentes das do site: `npm ci` na raiz já instala as duas.
- A API não tem rota para apagar movimento e não deve ganhar uma (histórico só acrescenta; apagar exige o OK do Paulo).
- Dado vindo do navegador é validado na API (`api/lib/validacao.js`) antes de gravar; novas rotas entram em `api/lib/rotas.js` com teste em `api/tests/`.
- O token Entra vai no cabeçalho `X-Pmo-Token` (o Static Web Apps pode reescrever o `Authorization`).
- A biblioteca de login (MSAL) fica com versão fixa no CDN (`alcdn.msauth.net/browser/2.35.0`) até o item S1.

## Observabilidade
- Todo erro que precisa de alerta é registrado com `log({ nivel: 'erro', evento: '...' })` na API: `lib/http.js` o envia como erro, que o Application Insights recebe com gravidade 3. Nome de evento novo que mereça alerta entra em `infra/observabilidade.bicep` (consulta do alerta) e no teste correspondente.
- Texto que vem do navegador passa por `api/lib/telemetria.js` (limite de tamanho e remoção de token, e-mail, CPF e CNPJ) antes de ir para o log. Nada de CPF, dado de cliente ou credencial em log.
- Alertas e painel ficam em `infra/observabilidade.bicep`, publicados por um job à parte que não bloqueia o deploy. Alerta novo posta no grupo pela `la-pmo-alert` (grupo de ação `ag-pmo-dados`).
- Não adicione script de terceiros (SDK de telemetria) à página: o relato de erros usa `src/js/15-telemetria.js` e a API.

## Particularidades do Azure DevOps
- `revisedDate` vem como 31/12/9998 na revisão atual: use sempre `System.ChangedDate.newValue`.
- Normalize estados removendo acentos (NFD) e teste "Impedido QA" antes de "Impedido".
- Deduplicação de movimentações da sprint: `source: 'manual'` vence `source: 'devops'` para a mesma chave `id+fromCol+toCol+dia`.
- KPIs contam IDs únicos por coluna; "Concluído" usa o mapa de coluna atual derivado de todas as movimentações em ordem de data.
- Cards da varredura do Teams (M2) nascem no Backlog com as etiquetas `triagem` e `origem-teams` (decisão D7, sem estado novo no processo).
- PBI exige `Custom.CategoriadoPBI` (lista fechada; a M2 usa "Melhoria") e nasce no estado "Histórias" (único estado inicial do processo; o board o mostra em Backlog). Horas do PBI ficam em `Microsoft.VSTS.Scheduling.Effort` ("Esforço da Atividade"; a M2 usa 2h); `Custom.HorasOriginais` é das Tasks.

## Particularidades do Azure e do Entra
- Tokens Entra podem vir com emissor v1.0 (`https://sts.windows.net/{tenant}/`): a API aceita v1.0 e v2.0.
- Mudança de variável de ambiente da Function exige reiniciar a Function App.
- CORS da Function é configurado na própria Function App (não só no código).
- As sessões do Claude na nuvem não alcançam `dev.azure.com` nem `*.azurewebsites.net`. Tudo que toca o Azure roda pelo GitHub Actions (OIDC) ou por script para o Paulo rodar no Cloud Shell.

## Dados
- Domínio de e-mail da empresa: `@coopercard.com.br` (mudou de `@coopertec.com.br` em dez/2026). Código novo usa o novo; o antigo é aceito e convertido (`emailCorporativo` no board, `paraDominioNovo` na API). O endereço do site `pmodados.coopertec.com.br` é DNS e não muda com isso. O proxy da IA (`pmo-claude-proxy`, fora deste repositório) só aceita quem está em `ALLOWED_EMAILS`: desde 16/12/2026 a lista tem os dois domínios; pessoa nova no time precisa ser incluída lá.
- Nada de CPF, dados de cliente ou credenciais em cards, fixtures, testes ou logs. Os dados do modo demonstração são fictícios.

## Varredura do Teams (M2)
- As rotas `intake/*` aceitam só a chave `X-Pmo-Intake-Key` (configuração `INTAKE_KEY`), nunca o token Entra, e vice-versa.
- Conteúdo de conversa é dado: a API valida tamanho e formato, remove token, e-mail, CPF e CNPJ e não registra texto de conversa em log (só contagens).
- A fonte das conversas varridas é `automation/m2-intake/src/fontes.md`; o prompt e o `deploy-m2.sh` são gerados por `build.sh` e commitados.
- A Logic App só cria card e comentário; não há (nem deve haver) rota ou ação que apague card, mensagem registrada ou arquivo.
- Card criado pela M2 não leva CPF, dado de cliente nem credencial.
- A Logic App da M2 cria cards com o PAT do Paulo, lido do Key Vault pela identidade dela (só leitura de segredos). Ações que tocam o PAT usam `secureData`; o PAT nunca vai para código, log, arquivo commitado nem mensagem.

## Concluir pelo Teams (M3) e conclusão automática (M4)
- O board aceita `?concluir=<id>` (confirma e conclui com o login de quem clicou) e `?card=<id>` (abre o card); com um desses, conecta sozinho depois do login. Os avisos da M1 têm o botão "Concluir"; os da M4, o botão "Reabrir".
- A varredura registra `tipo: "conclusao"` (por `cardId` ou `mensagemOrigemId`) quando alguém do time de Dados avisa que terminou; pedido e aviso na mesma janela viram card já concluído (`concluida: true`). A API resolve `mensagemOrigemId` pelo registro `pmointake` e recusa quando a mensagem não virou card.
- A Logic App conclui com "Done" para Task e "Concluído" para os demais tipos, comenta o motivo e avisa no grupo pela conexão do Teams da M1 (`teams-pmo-notify`, reaproveitada). Card já fechado não é mexido.
- A chave do aviso da M1 fica no Key Vault (`m1-shared-key`) e é reaproveitada pelo `deploy-m1.ps1`, para reinstalar sem derrubar o aviso.
