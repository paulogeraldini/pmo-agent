# M1 — Aviso no Teams a cada card criado

Todo work item criado no projeto **Dados e Business Intelligence** do Azure DevOps gera um card no chat em grupo **Gerência Dados e BI**, o grupo do time de Dados, postado pelo bot de fluxos (Flow bot).

## Como funciona

```
Azure DevOps (Service Hook "work item criado", payload versão 1.0)
   └─► Logic App la-pmo-notify (RG-BI-CooperTec, gatilho HTTP)
         ├─ confere o cabeçalho X-PMO-Key (sem a chave → 401)
         ├─ monta o card: tipo, número, título, responsável (@menção), área, sprint, estado, prioridade, criado por, origem
         └─ posta no grupo Gerência Dados e BI pelo Flow bot
              se falhar: posta de novo sem a @menção
              se falhar de novo: posta em nome do dono da conexão (Paulo)
```

- **Origem** mostra "Teams (automático)" quando o card tem a etiqueta `origem-teams` (M2) e "Manual" nos demais casos.
- A chave do cabeçalho é gerada a cada execução do script e fica só na Logic App (parâmetro seguro) e no Service Hook.

## Instalar ou atualizar

1. Abra o [Azure Cloud Shell](https://shell.azure.com) em **Bash**, com a conta dona da assinatura.
2. Envie o arquivo `deploy-m1.sh` (botão *Carregar arquivos*) e rode `bash deploy-m1.sh`.
3. Quando o script pedir, abra o link mostrado, clique em **Autorizar** e depois em **Salvar**. É o único passo manual: a Microsoft exige consentimento de uma pessoa para uma conexão do Teams.
4. O script cria o Service Hook, manda um card `[TESTE]` para o grupo e mostra o resultado.

Rodar de novo é seguro: o script troca a chave e substitui só o Service Hook que aponta para esta Logic App.

## Arquivos

| Arquivo | Papel |
| --- | --- |
| `src/workflow.json` | Definição da Logic App (fonte da verdade do fluxo e do card) |
| `src/main.bicep` | Conexão do Teams + Logic App |
| `src/deploy.template.sh` | Roteiro do script de instalação |
| `build.sh` | Gera `deploy-m1.sh` juntando os três arquivos acima |
| `deploy-m1.sh` | Script único para o Cloud Shell (gerado; não editar à mão) |

Na Onda 0 (item F2), estes recursos passam para o pipeline de infraestrutura do repositório e deixam de depender do Cloud Shell.

## Instalação pelo Windows (PowerShell)
`az login`, `az account set --subscription <assinatura>` e cole o `deploy-m1.ps1` no PowerShell. Ele guarda a chave do aviso no cofre da M2 (`m1-shared-key`) e a reaproveita, então pode ser repetido sem derrubar o aviso; só recria o Service Hook quando a chave é nova. Requer a M2 instalada (o cofre é dela).

## Botão Concluir (M3)
O card de "Novo card" traz **Concluir**, que abre o board em `?concluir=<id>`: o board pede confirmação e conclui com o login de quem clicou.
