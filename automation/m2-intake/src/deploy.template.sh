#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# M2 - Varredura do Teams cria cards no Backlog (instalação da Logic App la-pmo-intake)
#
# Rode no Azure Cloud Shell (Bash), logado com a conta dona da assinatura:
#     bash deploy-m2.sh
#
# O que o script faz, nesta ordem:
#   1. Cria (ou reaproveita) a chave INTAKE_KEY no Static Web Apps, que a API usa para aceitar só a Logic App
#   2. Cria a conexão do SharePoint e a Logic App la-pmo-intake no RG-BI-CooperTec
#   3. Pede UMA autorização manual da conexão do SharePoint no portal (o script espera)
#   4. Dá à Logic App acesso ao projeto Dados e Business Intelligence no Azure DevOps
#   5. Roda a Logic App uma vez e mostra o resultado de cada passo
#
# Pode ser rodado de novo sem problema. Arquivo gerado por automation/m2-intake/build.sh: edite src/.
# ---------------------------------------------------------------------------
set -euo pipefail

RG="${RG:-RG-BI-CooperTec}"
SWA_NAME="${SWA_NAME:-swa-pmo-dados}"
API_BASE="${API_BASE:-https://pmodados.coopertec.com.br/}"
DEVOPS_ORG="cooperpix"
DEVOPS_PROJECT="Dados e Business Intelligence"
SITE_SHAREPOINT="${SITE_SHAREPOINT:-https://coopercard1.sharepoint.com/sites/CooperTec-DadoseBI}"
PASTA_INTAKE_ID="${PASTA_INTAKE_ID:-%252fShared Documents%252fPMO%252fintake}"
ACESSO_DEVOPS="${ACESSO_DEVOPS:-stakeholder}"   # nível de acesso da Logic App no DevOps (stakeholder não gera licença)
LA_NAME="la-pmo-intake"
CONN_NAME="sharepoint-pmo-intake"
TRIGGER_NAME="Recorrencia"
DEVOPS_RESOURCE="499b84ac-1321-427f-aa17-267ca6975798"

passo() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()    { printf '\033[0;32m    ok: %s\033[0m\n' "$*"; }
aviso() { printf '\033[0;33m    atenção: %s\033[0m\n' "$*"; }
falha() { printf '\033[0;31m    erro: %s\033[0m\n' "$*" >&2; exit 1; }

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

cat > "$WORKDIR/workflow.json" <<'__WORKFLOW__'
@@WORKFLOW_JSON@@
__WORKFLOW__

# Modelo ARM já compilado (do src/main.bicep): não depende de baixar o Bicep na máquina
cat > "$WORKDIR/main.json" <<'__MODELO__'
@@MAIN_JSON@@
__MODELO__

# ---------------------------------------------------------------------------
passo "1/5 Conferindo login, resource group e a chave da API"
SUB_NAME="$(az account show --query name -o tsv 2>/dev/null)" || falha "faça 'az login' primeiro"
TENANT_ID="$(az account show --query tenantId -o tsv)"
az group show -n "$RG" -o none 2>/dev/null || falha "resource group $RG não encontrado na assinatura $SUB_NAME"
az staticwebapp show -n "$SWA_NAME" -g "$RG" -o none 2>/dev/null || falha "Static Web Apps $SWA_NAME não encontrado em $RG"

INTAKE_KEY="$(az staticwebapp appsettings list -n "$SWA_NAME" -g "$RG" --query 'properties.INTAKE_KEY' -o tsv 2>/dev/null || true)"
if [ -z "$INTAKE_KEY" ] || [ "$INTAKE_KEY" = "null" ] || [ "$INTAKE_KEY" = "None" ]; then
  INTAKE_KEY="$(openssl rand -hex 32)"
  az staticwebapp appsettings set -n "$SWA_NAME" -g "$RG" --setting-names "INTAKE_KEY=$INTAKE_KEY" -o none
  ok "chave INTAKE_KEY criada no $SWA_NAME"
else
  ok "chave INTAKE_KEY já existe no $SWA_NAME; reaproveitada"
fi
CONTA="$(az account show --query user.name -o tsv)"
ok "conta do az login: $CONTA | assinatura: $SUB_NAME | resource group: $RG"

# ---------------------------------------------------------------------------
passo "2/5 Criando a conexão do SharePoint e a Logic App $LA_NAME"
SAIDA="$(az deployment group create \
  --resource-group "$RG" \
  --name "pmo-m2-intake-$(date +%Y%m%d%H%M%S)" \
  --template-file "$WORKDIR/main.json" \
  --parameters intakeKey="$INTAKE_KEY" apiBase="$API_BASE" \
               devopsOrg="$DEVOPS_ORG" devopsProject="$DEVOPS_PROJECT" \
               siteSharePoint="$SITE_SHAREPOINT" pastaIntakeId="$PASTA_INTAKE_ID" logicAppName="$LA_NAME" connectionName="$CONN_NAME" \
  --query properties.outputs -o json)"
LA_ID="$(echo "$SAIDA" | jq -r .logicAppId.value)"
PRINCIPAL_ID="$(echo "$SAIDA" | jq -r .principalId.value)"
CONN_ID="$(echo "$SAIDA" | jq -r .connectionId.value)"
ok "Logic App criada (identidade $PRINCIPAL_ID)"

# ---------------------------------------------------------------------------
passo "3/5 Autorizando a conexão do SharePoint (único passo manual)"
status_conexao() { az resource show --ids "$CONN_ID" --query "properties.overallStatus" -o tsv 2>/dev/null || echo "Desconhecido"; }
if [ "$(status_conexao)" != "Connected" ]; then
  echo "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec (que tenha acesso ao site CooperTec-DadoseBI) e depois em 'Salvar':"
  echo
  echo "    https://portal.azure.com/#@${TENANT_ID}/resource${CONN_ID}/edit"
  echo
  until [ "$(status_conexao)" = "Connected" ]; do
    read -r -p "    Pressione Enter depois de salvar a autorização... " _
    [ "$(status_conexao)" = "Connected" ] || echo "    Ainda não aparece como conectada. Confira se clicou em Salvar."
  done
fi
ok "conexão do SharePoint autorizada"

# ---------------------------------------------------------------------------
passo "4/5 Dando à Logic App acesso ao projeto no Azure DevOps"
PROJECT_ENC="$(jq -rn --arg v "$DEVOPS_PROJECT" '$v|@uri')"
ADICIONOU=0
if PROJECT_ID="$(az rest --resource "$DEVOPS_RESOURCE" \
     --url "https://dev.azure.com/${DEVOPS_ORG}/_apis/projects/${PROJECT_ENC}?api-version=7.1" \
     --query id -o tsv 2>"$WORKDIR/erro-devops.txt")" && [ -n "$PROJECT_ID" ]; then
  jq -n --arg oid "$PRINCIPAL_ID" --arg pid "$PROJECT_ID" --arg nivel "$ACESSO_DEVOPS" '{
    accessLevel: { accountLicenseType: $nivel },
    user: { origin: "aad", originId: $oid, subjectKind: "servicePrincipal" },
    projectEntitlements: [ { group: { groupType: "projectContributor" }, projectRef: { id: $pid } } ]
  }' > "$WORKDIR/entitlement.json"
  RESP="$(az rest --resource "$DEVOPS_RESOURCE" --method post \
    --url "https://vsaex.dev.azure.com/${DEVOPS_ORG}/_apis/userentitlements?api-version=7.1" \
    --headers "Content-Type=application/json" --body "@$WORKDIR/entitlement.json" -o json 2>"$WORKDIR/erro-devops.txt" || true)"
  if echo "$RESP" | jq -e '.isSuccess == true or (.operationResult.isSuccess == true)' >/dev/null 2>&1; then ADICIONOU=1; fi
fi
if [ "$ADICIONOU" = 1 ]; then
  ok "Logic App adicionada ao projeto como Contributor (acesso $ACESSO_DEVOPS)"
else
  aviso "não consegui adicionar a Logic App ao DevOps pelo script (conta do az: $CONTA)."
  if [ -s "$WORKDIR/erro-devops.txt" ]; then
    echo "    Mensagem do Azure DevOps:"
    echo "    $(head -c 600 "$WORKDIR/erro-devops.txt" | tr '\n' ' ')"
  fi
  echo "    Se a mensagem fala de login, MFA ou 'interaction required', rode e tente de novo:"
  echo "      az login --scope ${DEVOPS_RESOURCE}/.default"
  echo "    Ou faça uma vez, no navegador (o script segue para o teste):"
  echo "      1. https://dev.azure.com/${DEVOPS_ORG}/_settings/users  ->  Add users"
  echo "      2. Em 'Users or service principals', procure por: ${LA_NAME}"
  echo "      3. Nível de acesso: Stakeholder  |  Projeto: ${DEVOPS_PROJECT}  |  Grupo: Contributors"
fi

# ---------------------------------------------------------------------------
passo "5/5 Rodando a Logic App uma vez"
az rest --method post \
  --url "https://management.azure.com${LA_ID}/triggers/${TRIGGER_NAME}/run?api-version=2016-06-01" -o none
sleep 25
RUN_ID="$(az rest --method get --url "https://management.azure.com${LA_ID}/runs?api-version=2016-06-01&\$top=1" --query 'value[0].name' -o tsv)"
STATUS="$(az rest --method get --url "https://management.azure.com${LA_ID}/runs/${RUN_ID}?api-version=2016-06-01" --query 'properties.status' -o tsv)"
echo "    Resultado de cada passo:"
az rest --method get --url "https://management.azure.com${LA_ID}/runs/${RUN_ID}/actions?api-version=2016-06-01" -o json \
  | jq -r '.value[] | "      \(.name): \(.properties.status)" + (if .properties.error then " - \(.properties.error.message // .properties.error.code)" else "" end)'
echo
if [ "$STATUS" = "Succeeded" ]; then
  printf '\033[1;32mM2 no ar.\033[0m A Logic App olha a pasta a cada 10 minutos e cria os cards no Backlog.\n'
  echo "Avise o Claude que terminou: ele manda um arquivo de teste e liga a varredura de 12h e 17h."
else
  echo "Status da execução: $STATUS. Copie o resultado dos passos acima e mande para o Claude."
  echo "Detalhe no portal: https://portal.azure.com/#@${TENANT_ID}/resource${LA_ID}/logicApp"
fi
