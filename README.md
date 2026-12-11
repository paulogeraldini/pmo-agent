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
| `api/` | API do estado central (S2): função gerenciada do Static Web Apps em Node, grava no Table Storage |
| `tests/` | Testes de ponta a ponta (Playwright) em modo demonstração |
| `infra/` | Infraestrutura em Bicep e o script de preparação do Azure |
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

## Do código à produção (decisões D5 e D6)

1. Toda mudança entra por pull request.
2. O pipeline confere se o `index.html` da raiz está atualizado e roda os testes.
3. O Azure Static Web Apps publica uma prévia do pull request, e os testes rodam de novo contra ela.
4. Com os testes verdes, o merge acontece sozinho (merge automático) e o pipeline publica em produção.
5. Um teste de fumaça roda em produção. Se falhar, o pipeline republica a versão anterior e abre uma issue.

A infraestrutura é aplicada em modo incremental: o pipeline cria e atualiza recursos, mas nunca apaga. Apagar recurso ou dado é sempre manual.

## Preparação única do Azure

Rode `infra/bootstrap/bootstrap-onda0.sh` no Azure Cloud Shell. Ele cria a identidade do pipeline (OIDC, sem senha), o Static Web Apps, libera o login e o CORS nos novos endereços, cria um orçamento com alerta e configura o GitHub.
