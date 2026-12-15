#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# M2 - Varredura do Teams cria cards no Backlog (instalação da Logic App la-pmo-intake)
#
# Rode no Azure Cloud Shell (Bash), logado com a conta dona da assinatura:
#     bash deploy-m2.sh
#
# O que o script faz, nesta ordem:
#   1. Cria (ou reaproveita) a chave INTAKE_KEY no Static Web Apps, que a API usa para aceitar só a Logic App
#   2. Cria o cofre de chaves (Key Vault), a conexão do SharePoint e a Logic App la-pmo-intake no RG-BI-CooperTec
#   3. Pede a autorização manual da conexão do SharePoint no portal, se ainda não estiver autorizada
#   4. Pede o seu PAT do Azure DevOps (sem mostrar na tela), testa e grava no cofre; se já estiver lá, pode manter
#   5. Roda a Logic App uma vez e mostra o resultado de cada passo
# Os cards são criados em nome do dono do PAT. O PAT fica só no cofre: nem o script nem o histórico da Logic App o mostram.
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
LA_NAME="la-pmo-intake"
CONN_NAME="sharepoint-pmo-intake"
SEGREDO_PAT="devops-pat"
TRIGGER_NAME="Recorrencia"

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
az group show -n "$RG" -o none 2>"$WORKDIR/erro1.txt" || falha "resource group $RG não encontrado na assinatura $SUB_NAME. Azure: $(tr '\n' ' ' < "$WORKDIR/erro1.txt")"
az staticwebapp show -n "$SWA_NAME" -g "$RG" -o none 2>"$WORKDIR/erro1.txt" || falha "não consegui ler o Static Web Apps $SWA_NAME em $RG. Azure: $(tr '\n' ' ' < "$WORKDIR/erro1.txt")"

INTAKE_KEY="$(az staticwebapp appsettings list -n "$SWA_NAME" -g "$RG" --query 'properties.INTAKE_KEY' -o tsv 2>/dev/null || true)"
if [ -z "$INTAKE_KEY" ] || [ "$INTAKE_KEY" = "null" ] || [ "$INTAKE_KEY" = "None" ]; then
  INTAKE_KEY="$(openssl rand -hex 32)"
  az staticwebapp appsettings set -n "$SWA_NAME" -g "$RG" --setting-names "INTAKE_KEY=$INTAKE_KEY" -o none
  ok "chave INTAKE_KEY criada no $SWA_NAME"
else
  ok "chave INTAKE_KEY já existe no $SWA_NAME; reaproveitada"
fi
CONTA="$(az account show --query user.name -o tsv)"
INSTALADOR_ID="$(az ad signed-in-user show --query id -o tsv)" || falha "não consegui ler o seu id no Entra; rode az login de novo"
ok "conta do az login: $CONTA | assinatura: $SUB_NAME | resource group: $RG"

# ---------------------------------------------------------------------------
passo "2/5 Criando o cofre de chaves, a conexão do SharePoint e a Logic App $LA_NAME"
SAIDA="$(az deployment group create \
  --resource-group "$RG" \
  --name "pmo-m2-intake-$(date +%Y%m%d%H%M%S)" \
  --template-file "$WORKDIR/main.json" \
  --parameters intakeKey="$INTAKE_KEY" apiBase="$API_BASE" \
               devopsOrg="$DEVOPS_ORG" devopsProject="$DEVOPS_PROJECT" \
               siteSharePoint="$SITE_SHAREPOINT" pastaIntakeId="$PASTA_INTAKE_ID" logicAppName="$LA_NAME" connectionName="$CONN_NAME" instaladorPrincipalId="$INSTALADOR_ID" segredoPat="$SEGREDO_PAT" \
  --query properties.outputs -o json)"
LA_ID="$(echo "$SAIDA" | jq -r .logicAppId.value)"
CONN_ID="$(echo "$SAIDA" | jq -r .connectionId.value)"
COFRE="$(echo "$SAIDA" | jq -r .cofreNome.value)"
ok "Logic App, conexão e cofre $COFRE criados"

# ---------------------------------------------------------------------------
passo "3/5 Autorizando a conexão do SharePoint (passo manual, só na primeira vez)"
status_conexao() { az resource show --ids "$1" --query "properties.overallStatus" -o tsv 2>/dev/null || echo "Desconhecido"; }
if [ "$(status_conexao "$CONN_ID")" != "Connected" ]; then
  echo "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec (que tenha acesso ao site CooperTec-DadoseBI) e depois em 'Salvar':"
  echo
  echo "    https://portal.azure.com/#@${TENANT_ID}/resource${CONN_ID}/edit"
  echo
  until [ "$(status_conexao "$CONN_ID")" = "Connected" ]; do
    read -r -p "    Pressione Enter depois de salvar a autorização... " _
    [ "$(status_conexao "$CONN_ID")" = "Connected" ] || echo "    Ainda não aparece como conectada. Confira se clicou em Salvar."
  done
fi
ok "conexão do SharePoint autorizada"

# ---------------------------------------------------------------------------
passo "4/5 Guardando o seu PAT do Azure DevOps no cofre $COFRE"
GRAVAR=1
if az keyvault secret show --vault-name "$COFRE" -n "$SEGREDO_PAT" --query id -o tsv >/dev/null 2>&1; then
  read -r -p "    Já existe um PAT no cofre. Enter para manter, ou digite T para trocar: " R
  if [ "${R^^}" != "T" ]; then GRAVAR=0; ok "PAT mantido"; fi
fi
if [ "$GRAVAR" = 1 ]; then
  echo "    Cole o PAT (ele não aparece na tela). Permissão necessária: Work Items - Read & write."
  read -r -s -p "    PAT: " PAT; echo
  [ -n "$PAT" ] || falha "PAT vazio"
  CODIGO="$(curl -s -o "$WORKDIR/proj.json" -w '%{http_code}' -u ":$PAT" "https://dev.azure.com/${DEVOPS_ORG}/_apis/projects?api-version=7.1")"
  [ "$CODIGO" = 200 ] || falha "o DevOps recusou o PAT (HTTP $CODIGO; confira se não venceu e se é da organização $DEVOPS_ORG)"
  jq -e --arg p "$DEVOPS_PROJECT" '.value[] | select(.name == $p)' "$WORKDIR/proj.json" >/dev/null || falha "o PAT funciona, mas não enxerga o projeto $DEVOPS_PROJECT"
  ok "PAT aceito pelo DevOps"
  ( umask 077; printf '%s' "$PAT" > "$WORKDIR/pat.txt" ); unset PAT
  GRAVOU=0
  for i in $(seq 1 12); do
    if az keyvault secret set --vault-name "$COFRE" -n "$SEGREDO_PAT" --file "$WORKDIR/pat.txt" --encoding utf-8 --content-type "PAT Azure DevOps (M2)" -o none 2>/dev/null; then GRAVOU=1; break; fi
    echo "    aguardando a permissão no cofre valer ($i/12)..."; sleep 15
  done
  rm -f "$WORKDIR/pat.txt"
  [ "$GRAVOU" = 1 ] || falha "não consegui gravar o PAT no cofre $COFRE (rode o script de novo em alguns minutos)"
  ok "PAT gravado no cofre (não aparece no histórico da Logic App)"
fi

# ---------------------------------------------------------------------------
passo "5/5 Rodando a Logic App uma vez"
az rest --method post \
  --url "https://management.azure.com${LA_ID}/triggers/${TRIGGER_NAME}/run?api-version=2016-06-01" -o none
sleep 40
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
