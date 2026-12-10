#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# M1 - Aviso no Teams a cada card criado no Azure DevOps
#
# Rode no Azure Cloud Shell (Bash), logado com a conta dona da assinatura:
#     bash deploy-m1.sh
#
# O que o script faz, nesta ordem:
#   1. Cria (ou atualiza) a conexão do Teams e a Logic App la-pmo-notify no RG-BI-CooperTec
#   2. Pede UMA autorização manual da conexão do Teams no portal (o script espera)
#   3. Cria o Service Hook "work item criado" no projeto Dados e Business Intelligence
#   4. Manda um card de teste para o canal Dados e Business Intelligence
#
# Pode ser rodado de novo sem problema: ele troca a chave e recria o próprio Service Hook.
# Arquivo gerado por automation/m1-aviso-teams/build.sh - edite os arquivos em src/.
# ---------------------------------------------------------------------------
set -euo pipefail

RG="${RG:-RG-BI-CooperTec}"
DEVOPS_ORG="cooperpix"
DEVOPS_PROJECT="Dados e Business Intelligence"
TEAMS_GROUP_ID="724e3dd5-ab7a-4b5f-bc55-9178df1aa8f6"
TEAMS_CHANNEL_ID="19:y966NOoQiRUhZsQ0-Ze_VuOmV6KjJ6yDPPBt2xTwCwU1@thread.tacv2"
BOARD_URL="${BOARD_URL:-https://paulogeraldini.github.io/pmo-agent/}"
LA_NAME="la-pmo-notify"
CONN_NAME="teams-pmo-notify"
TRIGGER_NAME="devops_workitem_created"
DEVOPS_RESOURCE="499b84ac-1321-427f-aa17-267ca6975798"

passo() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()    { printf '\033[0;32m    ok: %s\033[0m\n' "$*"; }
falha() { printf '\033[0;31m    erro: %s\033[0m\n' "$*" >&2; exit 1; }

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

cat > "$WORKDIR/workflow.json" <<'__WORKFLOW__'
@@WORKFLOW_JSON@@
__WORKFLOW__

cat > "$WORKDIR/main.bicep" <<'__BICEP__'
@@MAIN_BICEP@@
__BICEP__

# ---------------------------------------------------------------------------
passo "1/5 Conferindo login e resource group"
SUB_NAME="$(az account show --query name -o tsv 2>/dev/null)" || falha "faça 'az login' primeiro"
TENANT_ID="$(az account show --query tenantId -o tsv)"
az group show -n "$RG" -o none 2>/dev/null || falha "resource group $RG não encontrado na assinatura $SUB_NAME"
ok "assinatura: $SUB_NAME | resource group: $RG"

# ---------------------------------------------------------------------------
passo "2/5 Criando a conexão do Teams e a Logic App $LA_NAME"
SHARED_KEY="$(openssl rand -hex 24)"
az deployment group create \
  --resource-group "$RG" \
  --name "pmo-m1-notify-$(date +%Y%m%d%H%M%S)" \
  --template-file "$WORKDIR/main.bicep" \
  --parameters teamsGroupId="$TEAMS_GROUP_ID" teamsChannelId="$TEAMS_CHANNEL_ID" \
               sharedKey="$SHARED_KEY" boardUrl="$BOARD_URL" \
               devopsOrg="$DEVOPS_ORG" devopsProject="$DEVOPS_PROJECT" \
               logicAppName="$LA_NAME" connectionName="$CONN_NAME" \
  -o none
LA_ID="$(az resource show -g "$RG" -n "$LA_NAME" --resource-type Microsoft.Logic/workflows --query id -o tsv)"
CONN_ID="$(az resource show -g "$RG" -n "$CONN_NAME" --resource-type Microsoft.Web/connections --query id -o tsv)"
ok "Logic App criada"

# ---------------------------------------------------------------------------
passo "3/5 Autorizando a conexão do Teams (único passo manual)"
status_conexao() { az resource show --ids "$CONN_ID" --query "properties.overallStatus" -o tsv 2>/dev/null || echo "Desconhecido"; }
if [ "$(status_conexao)" != "Connected" ]; then
  echo "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec e depois em 'Salvar':"
  echo
  echo "    https://portal.azure.com/#@${TENANT_ID}/resource${CONN_ID}/edit"
  echo
  until [ "$(status_conexao)" = "Connected" ]; do
    read -r -p "    Pressione Enter depois de salvar a autorização... " _
    [ "$(status_conexao)" = "Connected" ] || echo "    Ainda não aparece como conectada. Confira se clicou em Salvar."
  done
fi
ok "conexão do Teams autorizada"

# ---------------------------------------------------------------------------
passo "4/5 Criando o Service Hook no Azure DevOps"
CALLBACK_URL="$(az rest --method post \
  --url "https://management.azure.com${LA_ID}/triggers/${TRIGGER_NAME}/listCallbackUrl?api-version=2016-06-01" \
  --query value -o tsv)"
ACCESS_ENDPOINT="$(az resource show --ids "$LA_ID" --query properties.accessEndpoint -o tsv)"
PROJECT_ENC="$(jq -rn --arg v "$DEVOPS_PROJECT" '$v|@uri')"
PROJECT_ID="$(az rest --resource "$DEVOPS_RESOURCE" \
  --url "https://dev.azure.com/${DEVOPS_ORG}/_apis/projects/${PROJECT_ENC}?api-version=7.1" \
  --query id -o tsv)" || falha "sem acesso ao projeto ${DEVOPS_PROJECT} no DevOps"

# Remove só os Service Hooks antigos que apontam para ESTA Logic App (rodadas anteriores do script)
ANTIGOS="$(az rest --resource "$DEVOPS_RESOURCE" \
  --url "https://dev.azure.com/${DEVOPS_ORG}/_apis/hooks/subscriptions?api-version=7.1" -o json \
  | jq -r --arg ep "$ACCESS_ENDPOINT" '.value[] | select(.consumerId=="webHooks" and .eventType=="workitem.created" and ((.consumerInputs.url // "") | startswith($ep))) | .id')"
for SUB_ID in $ANTIGOS; do
  az rest --resource "$DEVOPS_RESOURCE" --method delete \
    --url "https://dev.azure.com/${DEVOPS_ORG}/_apis/hooks/subscriptions/${SUB_ID}?api-version=7.1" -o none
  ok "Service Hook anterior desta Logic App substituído"
done

jq -n --arg pid "$PROJECT_ID" --arg url "$CALLBACK_URL" --arg key "$SHARED_KEY" '{
  publisherId: "tfs",
  eventType: "workitem.created",
  resourceVersion: "1.0",
  consumerId: "webHooks",
  consumerActionId: "httpRequest",
  publisherInputs: { projectId: $pid },
  consumerInputs: {
    url: $url,
    httpHeaders: ("X-PMO-Key:" + $key),
    resourceDetailsToSend: "all",
    messagesToSend: "none",
    detailedMessagesToSend: "none"
  }
}' > "$WORKDIR/subscription.json"

az rest --resource "$DEVOPS_RESOURCE" --method post \
  --url "https://dev.azure.com/${DEVOPS_ORG}/_apis/hooks/subscriptions?api-version=7.1" \
  --headers "Content-Type=application/json" \
  --body "@$WORKDIR/subscription.json" -o none
ok "Service Hook 'work item criado' ativo no projeto ${DEVOPS_PROJECT}"

# ---------------------------------------------------------------------------
passo "5/5 Testando"
cat > "$WORKDIR/teste.json" <<'__TESTE__'
{
  "eventType": "workitem.created",
  "resource": {
    "id": 0,
    "fields": {
      "System.Title": "[TESTE] Aviso de card novo - pode ignorar",
      "System.WorkItemType": "Task",
      "System.State": "To Do",
      "System.AreaPath": "Dados e Business Intelligence\\Dados",
      "System.IterationPath": "Dados e Business Intelligence\\Teste",
      "System.AssignedTo": "Paulo Denis Theodorowicz Geraldini <paulo.geraldini@coopertec.com.br>",
      "System.CreatedBy": "Paulo Denis Theodorowicz Geraldini <paulo.geraldini@coopertec.com.br>",
      "Microsoft.VSTS.Common.Priority": 2,
      "System.Tags": "teste"
    }
  }
}
__TESTE__

SEM_CHAVE="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$CALLBACK_URL" -H 'Content-Type: application/json' -d @"$WORKDIR/teste.json")"
[ "$SEM_CHAVE" = "401" ] && ok "chamada sem chave recusada (401)" || echo "    atenção: chamada sem chave devolveu $SEM_CHAVE (esperado 401)"

COM_CHAVE="$(curl -s -o /dev/null -w '%{http_code}' -X POST "$CALLBACK_URL" -H 'Content-Type: application/json' -H "X-PMO-Key: ${SHARED_KEY}" -d @"$WORKDIR/teste.json")"
[ "$COM_CHAVE" = "202" ] || falha "a Logic App devolveu $COM_CHAVE para o teste (esperado 202)"
ok "card de teste enviado"

sleep 20
ULTIMO="$(az rest --method get \
  --url "https://management.azure.com${LA_ID}/runs?api-version=2016-06-01&\$top=1" \
  --query "value[0].properties.status" -o tsv)"
echo
if [ "$ULTIMO" = "Succeeded" ]; then
  printf '\033[1;32mM1 no ar.\033[0m Confira o card [TESTE] no canal Dados e Business Intelligence.\n'
else
  echo "Última execução da Logic App: $ULTIMO."
  echo "Veja o detalhe em: https://portal.azure.com/#@${TENANT_ID}/resource${LA_ID}/logicApp"
fi
echo "A partir de agora, todo card criado no projeto ${DEVOPS_PROJECT} gera um aviso no canal."
