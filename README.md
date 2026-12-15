# PMO Agent — Dados e BI

Board de demandas da área de Dados e BI da Coopertec, integrado ao Azure DevOps (organização `cooperpix`, projeto *Dados e Business Intelligence*), com login Entra ID e criação de card por IA.

O roadmap de evolução está no documento *PMO Agent — Roadmap de evolução 2027*.

## Estrutura

| Caminho | O que é |
| --- | --- |
| `src/index.html` | Marcação da página, com os marcadores onde entram CSS e JS |
| `src/styles/` | Estilos |
| `src/js/` | Scripts, um arquivo por assunto, juntos na ordem do nome (`00-` … `99-`) |
| `src/js/95-demo.js` | Modo demonstração: dados fictícios com `?demo=1` |
| `scripts/build.mjs` | Gera `dist/index.html` (arquivo único publicado) e o `index.html` da raiz |
| `src/js/14-estado-central.js` | Sincronização com o servidor do time: histórico, apelidos, regras (S2) |
| `src/js/15-telemetria.js` | Relato de erros de JavaScript do navegador para a API e botão "Testar alerta de erro" (F5) |
| `api/` | API do estado central (S2): função gerenciada do Static Web Apps em Node, grava no Table Storage |
| `tests/` | Testes de ponta a ponta (Playwright) em modo demonstração |
| `infra/` | Infraestrutura em Bicep e o script de preparação do Azure; `infra/observabilidade.bicep` publica alertas e painel de saúde (F5) |
| `automation/` | Automações do Teams e do DevOps (ex.: M1, aviso de card novo) |
| `.github/workflows/ci-cd.yml` | Testes, prévia por pull request, deploy automático e volta automática |

O `index.html` da raiz é **gerado**: ele continua existindo para o GitHub Pages enquanto a migração para o Azure Static Web Apps não termina. Nunca edite esse arquivo à mão; edite `src/` e rode `npm run build`.

## Trabalhar no código

```bash
npm ci                            # instala também as dependências de api/
npm run build                     # gera dist/index.html e index.html
node scripts/serve.mjs            # abre em http://localhost:4173/?demo=1
npm test                          # build + testes da API + testes de ponta a ponta
npm run test:api                  # só a API (o Table Storage real só roda com AZURITE_TABLES=1 e o emulador ligado)
```

## Estado central (S2)

O histórico de movimentações da sprint, os apelidos e as regras do board (limites de WIP e dias parado) ficam no **Table Storage** e são lidos e gravados pela API em `api/`, que o Static Web Apps publica junto com o site (rota `/api`).

- **Login:** o board envia o token Entra no cabeçalho `X-Pmo-Token`. A API confere assinatura, emissor (v1.0 e v2.0), audiência, tenant e o escopo `access_as_user` antes de qualquer leitura ou gravação.
- **Dados:** tabela `pmomoves` (um movimento por linha; o mesmo item, colunas e dia nunca duplica; a origem `manual` vence a `devops`) e `pmoconfig` (apelidos e regras).
- **Só acrescenta:** não existe rota para apagar movimento. Apagar histórico do time exige o OK do Paulo (exceção da D6).
- **Se o servidor cair:** o board segue funcionando com a cópia do navegador e reenvia os movimentos quando a API voltar.
- **Segredo:** funções gerenciadas do Static Web Apps não têm identidade gerenciada nem referência ao Key Vault. Por isso a chave do storage fica só como configuração `TABLES_CONNECTION` do Static Web Apps, definida pelo pipeline (job `infra`), nunca no repositório nem no navegador. Migrar para identidade gerenciada exige trocar para uma Function App própria vinculada ao Static Web Apps.
- **Saúde:** `GET /api/health` confirma que a API alcança o armazenamento; o pipeline confere isso depois de cada publicação.

No modo demonstração (`?demo=1`) o login, o Azure DevOps e a IA são simulados em memória: dá para usar todas as telas sem conta e sem tocar em dados reais.

## Observabilidade (F5)

Erros e lentidão avisam o grupo **Gerência Dados e BI** no Teams, sem ninguém precisar olhar painel.

```
API (Static Web Apps)  ─┐                         ┌─ erro 5xx (1 min)
Navegador (erros JS) ───┼─► Application Insights ─┼─ API lenta (p95 > 3 s, 15 min)
Logic Apps (M1, M2) ────┘   (log-pmo-dados)       ├─ 3+ erros de interface (10 min)
                                                  └─ execução de Logic App com falha
                                                          │
                                       Grupo de ação ag-pmo-dados ─► la-pmo-alert ─► card no grupo
```

- **Quem coleta:** o Static Web Apps envia requisições e exceções da API ao Application Insights quando existe a configuração `APPLICATIONINSIGHTS_CONNECTION_STRING`, que o pipeline (job `infra`) define. O navegador relata erros pelo `POST /api/telemetria`: a API limita o tamanho, apaga token, e-mail e CPF do texto e registra como erro (`interface-erro`). Nenhum script de terceiros entra na página.
- **Quem avisa:** `infra/observabilidade.bicep` cria os alertas, o grupo de ação e a Logic App `la-pmo-alert`, que posta o card no grupo pela mesma conexão do Teams que a M1 já autorizou (sem novo consentimento). Quando o problema some, um segundo card "✅ Resolvido" avisa que não há nada a fazer; os horários do card saem em horário de Brasília.
- **Teste de ponta a ponta:** em "Responsáveis e regras do board", o botão **Testar alerta de erro** força um erro 500 de verdade (no máximo 1 por minuto) e o aviso deve chegar no grupo em até 5 minutos.
- **Painel de saúde:** pasta de trabalho *Saúde do PMO Agent* no Application Insights (chamadas, falhas, p95 por rota, erros da interface, últimos erros).
- **Não bloqueia o deploy:** o job `alertas e painel de saúde` roda à parte; se falhar, o board é publicado do mesmo jeito e o pipeline abre uma issue.
- **Custo:** o espaço de logs tem teto de 1 GB por dia e retenção de 30 dias.
- **Limite conhecido:** se a própria `la-pmo-alert` falhar, o aviso dessa falha não tem por onde sair (os alertas continuam visíveis no Azure Monitor).

## Do código à produção (decisões D5 e D6)

1. Toda mudança entra por pull request.
2. O pipeline confere se o `index.html` da raiz está atualizado e roda os testes.
3. O Azure Static Web Apps publica uma prévia do pull request, e os testes rodam de novo contra ela.
4. Com os testes verdes, o merge acontece sozinho (merge automático) e o pipeline publica em produção.
5. Um teste de fumaça roda em produção. Se falhar, o pipeline republica a versão anterior e abre uma issue.

A infraestrutura é aplicada em modo incremental: o pipeline cria e atualiza recursos, mas nunca apaga. Apagar recurso ou dado é sempre manual.

## Preparação única do Azure

Rode `infra/bootstrap/bootstrap-onda0.sh` no Azure Cloud Shell. Ele cria a identidade do pipeline (OIDC, sem senha), o Static Web Apps, libera o login e o CORS nos novos endereços, cria um orçamento com alerta e configura o GitHub.

## Varredura do Teams (M2)
Cards nascem no Backlog (etiquetas `triagem` e `origem-teams`) a partir das conversas do Teams. O Claude grava um arquivo por rodada na pasta `PMO/intake` e a Logic App `la-pmo-intake` entrega à API (`/api/intake/*`) e cria o card. Detalhes e instalação em [`automation/m2-intake/README.md`](automation/m2-intake/README.md).
