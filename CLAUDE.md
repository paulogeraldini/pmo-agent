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

## Particularidades do Azure DevOps
- `revisedDate` vem como 31/12/9998 na revisão atual: use sempre `System.ChangedDate.newValue`.
- Normalize estados removendo acentos (NFD) e teste "Impedido QA" antes de "Impedido".
- Deduplicação de movimentações da sprint: `source: 'manual'` vence `source: 'devops'` para a mesma chave `id+fromCol+toCol+dia`.
- KPIs contam IDs únicos por coluna; "Concluído" usa o mapa de coluna atual derivado de todas as movimentações em ordem de data.
- Cards da varredura do Teams (M2) nascem no Backlog com as etiquetas `triagem` e `origem-teams` (decisão D7, sem estado novo no processo).

## Particularidades do Azure e do Entra
- Tokens Entra podem vir com emissor v1.0 (`https://sts.windows.net/{tenant}/`): a API aceita v1.0 e v2.0.
- Mudança de variável de ambiente da Function exige reiniciar a Function App.
- CORS da Function é configurado na própria Function App (não só no código).
- As sessões do Claude na nuvem não alcançam `dev.azure.com` nem `*.azurewebsites.net`. Tudo que toca o Azure roda pelo GitHub Actions (OIDC) ou por script para o Paulo rodar no Cloud Shell.

## Dados
- Nada de CPF, dados de cliente ou credenciais em cards, fixtures, testes ou logs. Os dados do modo demonstração são fictícios.
