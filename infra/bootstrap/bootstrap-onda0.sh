#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Onda 0 - preparação única do Azure e do GitHub para o desenvolvimento autônomo
#
# Rode UMA vez no Azure Cloud Shell (Bash), logado com a conta dona da assinatura:
#     bash bootstrap-onda0.sh
#
# Para rodar sem nenhuma pergunta, informe o orçamento mensal antes:
#     BUDGET_AMOUNT=100 bash bootstrap-onda0.sh
#
# O que o script faz:
#   1. Cria a identidade do pipeline (app "pmo-agent-github") com credencial federada
#      do GitHub (OIDC, sem senha) e papel Contributor só no RG-BI-CooperTec
#   2. Cria o Azure Static Web Apps "swa-pmo-dados" (plano Standard)
#   3. Libera o login do board no novo endereço (App Registration do board)
#      e no domínio pmodados.coopertec.com.br
#   4. Libera o novo endereço no CORS da Function pmo-claude-proxy
#   5. Cria um orçamento mensal com alerta por e-mail, só para os recursos do PMO
#   6. Grava as variáveis do pipeline no GitHub e liga o merge automático
#      (se o GitHub CLI estiver logado; senão, mostra o que copiar)
#
# Pode ser rodado de novo: cada passo confere se já existe antes de criar.
# Arquivo gerado por infra/bootstrap/build.sh - edite bootstrap.template.sh e infra/main.bicep.
# ---------------------------------------------------------------------------
set -euo pipefail

RG="${RG:-RG-BI-CooperTec}"
REPO="paulogeraldini/pmo-agent"
PIPELINE_APP_NAME="pmo-agent-github"
BOARD_APP_ID="2f87f40e-81dd-48b9-8a2b-a3a6e30d8779"
SWA_NAME="swa-pmo-dados"
CUSTOM_DOMAIN="pmodados.coopertec.com.br"
FUNCTION_PREFIX="pmo-claude-proxy"
BUDGET_EMAIL="${BUDGET_EMAIL:-paulo.geraldini@coopercard.com.br}"

passo() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()    { printf '\033[0;32m    ok: %s\033[0m\n' "$*"; }
aviso() { printf '\033[0;33m    atenção: %s\033[0m\n' "$*"; }
falha() { printf '\033[0;31m    erro: %s\033[0m\n' "$*" >&2; exit 1; }

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
cat > "$WORKDIR/main.bicep" <<'__BICEP__'
// Infraestrutura do PMO Agent (F2/F3) no RG-BI-CooperTec.
// Publicada pelo pipeline em modo Incremental: o pipeline cria e atualiza, nunca apaga recurso.
// Apagar qualquer recurso exige ação manual do Paulo (decisão D6).

@description('Nome do Static Web App que hospeda o board.')
param swaName string = 'swa-pmo-dados'

@description('Região do Static Web App (o serviço não existe no Brasil; o conteúdo é servido por CDN global).')
@allowed([ 'eastus2', 'centralus', 'westus2', 'westeurope', 'eastasia' ])
param swaLocation string = 'eastus2'

@description('Domínio próprio, ex.: pmodados.coopertec.com.br. Deixe vazio até o CNAME existir no DNS.')
param customDomain string = ''

@description('Local do armazenamento do estado central (S2). Padrão: a região do grupo de recursos (Brasil, por causa dos dados).')
param storageLocation string = resourceGroup().location

@description('Região do monitoramento (F5). Padrão: a região do grupo de recursos.')
param monitorLocation string = resourceGroup().location

// O nome do storage é globalmente único: prefixo fixo + sufixo estável derivado do grupo de recursos.
var storageName = 'stpmodados${take(uniqueString(resourceGroup().id), 6)}'

var tags = {
  sistema: 'pmo-agent'
  gerenciadoPor: 'github.com/paulogeraldini/pmo-agent/infra'
}

resource swa 'Microsoft.Web/staticSites@2023-12-01' = {
  name: swaName
  location: swaLocation
  tags: tags
  sku: {
    name: 'Standard'
    tier: 'Standard'
  }
  properties: {
    stagingEnvironmentPolicy: 'Enabled'
    allowConfigFileUpdates: true
    buildProperties: {
      skipGithubActionWorkflowGeneration: true
    }
  }
}

resource domain 'Microsoft.Web/staticSites/customDomains@2023-12-01' = if (!empty(customDomain)) {
  parent: swa
  name: empty(customDomain) ? 'placeholder.invalid' : customDomain
  properties: {
    validationMethod: 'cname-delegation'
  }
}

// ── Estado central do board (S2): histórico da sprint, apelidos e regras ──
// Só a API (função gerenciada do Static Web Apps) acessa. O pipeline cria e atualiza; nunca apaga.
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageName
  location: storageLocation
  tags: tags
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    // Funções gerenciadas do Static Web Apps não têm identidade gerenciada: a API usa a chave da conta,
    // guardada só como configuração do Static Web Apps (nunca no repositório nem no navegador).
    allowSharedKeyAccess: true
    publicNetworkAccess: 'Enabled'
  }
}

resource tableService 'Microsoft.Storage/storageAccounts/tableServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

resource tabelaMovimentos 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = {
  parent: tableService
  name: 'pmomoves'
}

resource tabelaConfig 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = {
  parent: tableService
  name: 'pmoconfig'
}

// M2: registro das mensagens do Teams que já viraram card (evita duplicar). Só acrescenta; nada apaga.
resource tabelaIntake 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = {
  parent: tableService
  name: 'pmointake'
}

// ── Observabilidade (F5): Log Analytics + Application Insights ──
// O Static Web Apps envia ao Application Insights as requisições e as exceções da API quando a
// configuração APPLICATIONINSIGHTS_CONNECTION_STRING existe (o pipeline a define). Alertas e painel
// ficam em infra/observabilidade.bicep, publicado à parte para não travar o deploy do board.
resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-pmo-dados'
  location: monitorLocation
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
    // Teto de custo: 1 GB por dia (o PMO Agent gera uma fração disso).
    workspaceCapping: { dailyQuotaGb: 1 }
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-pmo-dados'
  location: monitorLocation
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logs.id
    IngestionMode: 'LogAnalytics'
  }
}

output swaDefaultHostname string = swa.properties.defaultHostname
output storageAccountName string = storage.name
output appInsightsName string = insights.name
__BICEP__

# ---------------------------------------------------------------------------
passo "0/6 Conferindo login"
SUB_ID="$(az account show --query id -o tsv 2>/dev/null)" || falha "faça 'az login' primeiro"
TENANT_ID="$(az account show --query tenantId -o tsv)"
RG_ID="$(az group show -n "$RG" --query id -o tsv 2>/dev/null)" || falha "resource group $RG não encontrado"
ok "assinatura $(az account show --query name -o tsv) | $RG"

# ---------------------------------------------------------------------------
passo "1/6 Identidade do pipeline (OIDC, sem senha)"
APP_ID="$(az ad app list --display-name "$PIPELINE_APP_NAME" --query '[0].appId' -o tsv)"
if [ -z "$APP_ID" ]; then
  APP_ID="$(az ad app create --display-name "$PIPELINE_APP_NAME" --sign-in-audience AzureADMyOrg --query appId -o tsv)"
  ok "app $PIPELINE_APP_NAME criado"
fi
SP_OBJ="$(az ad sp list --filter "appId eq '$APP_ID'" --query '[0].id' -o tsv)"
if [ -z "$SP_OBJ" ]; then
  SP_OBJ="$(az ad sp create --id "$APP_ID" --query id -o tsv)"
fi
EXISTENTES="$(az ad app federated-credential list --id "$APP_ID" --query '[].subject' -o tsv)"
for PAR in "branch-master|repo:${REPO}:ref:refs/heads/master" \
           "pull-requests|repo:${REPO}:pull_request" \
           "ambiente-producao|repo:${REPO}:environment:production"; do
  NOME="${PAR%%|*}"; SUBJ="${PAR#*|}"
  if ! grep -qxF "$SUBJ" <<<"$EXISTENTES"; then
    az ad app federated-credential create --id "$APP_ID" --parameters "$(jq -n --arg n "$NOME" --arg s "$SUBJ" \
      '{name:$n, issuer:"https://token.actions.githubusercontent.com", subject:$s, audiences:["api://AzureADTokenExchange"]}')" -o none
  fi
done
ok "credenciais federadas: master, pull requests e ambiente production"
if [ -z "$(az role assignment list --assignee "$SP_OBJ" --scope "$RG_ID" --role Contributor --query '[0].id' -o tsv)" ]; then
  for _ in 1 2 3 4 5 6; do
    az role assignment create --assignee-object-id "$SP_OBJ" --assignee-principal-type ServicePrincipal \
      --role Contributor --scope "$RG_ID" -o none 2>/dev/null && break
    sleep 10   # a identidade recém-criada leva alguns segundos para aparecer
  done
fi
ok "papel Contributor só no $RG"

# ---------------------------------------------------------------------------
passo "2/6 Azure Static Web Apps"
az deployment group create -g "$RG" --name "pmo-bootstrap-$(date +%Y%m%d%H%M%S)" --mode Incremental \
  --template-file "$WORKDIR/main.bicep" --parameters swaName="$SWA_NAME" -o none
SWA_HOST="$(az staticwebapp show -n "$SWA_NAME" -g "$RG" --query defaultHostname -o tsv)"
ok "https://$SWA_HOST"

# ---------------------------------------------------------------------------
passo "3/6 Login do board nos novos endereços"
BOARD_OBJ="$(az ad app show --id "$BOARD_APP_ID" --query id -o tsv)"
ATUAIS="$(az ad app show --id "$BOARD_APP_ID" --query 'spa.redirectUris' -o json)"
NOVOS="$(jq -c --arg a "https://${SWA_HOST}/" --arg b "https://${CUSTOM_DOMAIN}/" '(. // []) + [$a, $b] | unique' <<<"$ATUAIS")"
az rest --method PATCH --uri "https://graph.microsoft.com/v1.0/applications/${BOARD_OBJ}" \
  --headers "Content-Type=application/json" --body "{\"spa\":{\"redirectUris\":${NOVOS}}}" -o none
ok "endereços de retorno do login: $(jq -r 'join(", ")' <<<"$NOVOS")"

# ---------------------------------------------------------------------------
passo "4/6 CORS da Function do Claude"
FUNC_NAME="$(az functionapp list -g "$RG" --query "[?starts_with(name, '${FUNCTION_PREFIX}')].name | [0]" -o tsv)"
if [ -n "$FUNC_NAME" ]; then
  if az functionapp cors add -g "$RG" -n "$FUNC_NAME" --allowed-origins "https://${SWA_HOST}" "https://${CUSTOM_DOMAIN}" -o none 2>/dev/null; then
    ok "$FUNC_NAME aceita https://${SWA_HOST} e https://${CUSTOM_DOMAIN}"
  else
    aviso "não consegui ajustar o CORS por comando. No portal: $FUNC_NAME > CORS > adicione https://${SWA_HOST} e https://${CUSTOM_DOMAIN}"
  fi
else
  aviso "Function ${FUNCTION_PREFIX} não encontrada em $RG; ajuste o CORS dela à mão com https://${SWA_HOST}"
fi

# ---------------------------------------------------------------------------
passo "5/6 Orçamento mensal dos recursos do PMO (etiqueta sistema=pmo-agent)"
VALOR="${BUDGET_AMOUNT:-}"
if [ -z "$VALOR" ]; then
  read -r -t 120 -p "    Valor máximo por mês, na moeda da assinatura [100]: " VALOR || true
fi
VALOR="${VALOR:-100}"
case "$VALOR" in ''|*[!0-9]*) falha "valor do orçamento deve ser um número inteiro (recebido: $VALOR)";; esac
INICIO="$(date -u +%Y-%m-01)T00:00:00Z"
FIM="$(( $(date -u +%Y) + 2 ))-12-31T00:00:00Z"
jq -n --argjson v "$VALOR" --arg i "$INICIO" --arg f "$FIM" --arg e "$BUDGET_EMAIL" '{
  properties: {
    category: "Cost", amount: $v, timeGrain: "Monthly",
    timePeriod: { startDate: $i, endDate: $f },
    filter: { tags: { name: "sistema", operator: "In", values: ["pmo-agent"] } },
    notifications: {
      Real80:      { enabled: true, operator: "GreaterThan", threshold: 80,  thresholdType: "Actual",     contactEmails: [$e] },
      Previsto100: { enabled: true, operator: "GreaterThan", threshold: 100, thresholdType: "Forecasted", contactEmails: [$e] }
    }
  }
}' > "$WORKDIR/budget.json"
if az rest --method PUT \
  --url "https://management.azure.com${RG_ID}/providers/Microsoft.Consumption/budgets/pmo-agent-mensal?api-version=2023-05-01" \
  --headers "Content-Type=application/json" --body "@$WORKDIR/budget.json" -o none 2>/dev/null; then
  ok "alerta em 80% do gasto real e 100% do previsto, para $BUDGET_EMAIL"
else
  aviso "não consegui criar o orçamento por comando; crie em Gerenciamento de Custos > Orçamentos, filtrando a etiqueta sistema=pmo-agent"
fi

# ---------------------------------------------------------------------------
passo "6/6 Variáveis do pipeline e merge automático no GitHub"
declare -A VARS=(
  [AZURE_CLIENT_ID]="$APP_ID"
  [AZURE_TENANT_ID]="$TENANT_ID"
  [AZURE_SUBSCRIPTION_ID]="$SUB_ID"
  [AZURE_RG]="$RG"
  [SWA_NAME]="$SWA_NAME"
)
if command -v gh >/dev/null && gh auth status >/dev/null 2>&1; then
  for K in "${!VARS[@]}"; do gh variable set "$K" --body "${VARS[$K]}" -R "$REPO" >/dev/null; done
  ok "variáveis gravadas no repositório"
  gh api -X PATCH "repos/${REPO}" -F allow_auto_merge=true -F delete_branch_on_merge=true >/dev/null \
    && ok "merge automático habilitado"
  jq -n '{required_status_checks:{strict:true, contexts:["test"]}, enforce_admins:false, required_pull_request_reviews:null, restrictions:null}' \
    | gh api -X PUT "repos/${REPO}/branches/master/protection" --input - >/dev/null \
    && ok "branch master protegida: só entra com o teste 'test' verde"
else
  aviso "GitHub CLI não está logado aqui. Faça uma de duas coisas:"
  echo "      a) rode 'gh auth login' e depois este script de novo; ou"
  echo "      b) cadastre à mão em https://github.com/${REPO}/settings/variables/actions :"
  for K in "${!VARS[@]}"; do printf '           %-22s %s\n' "$K" "${VARS[$K]}"; done
  echo "         e em https://github.com/${REPO}/settings ligue 'Allow auto-merge';"
  echo "         em Branches, proteja a master exigindo o status check 'test'."
fi

# ---------------------------------------------------------------------------
echo
printf '\033[1;32mOnda 0 preparada.\033[0m\n'
echo "Board no Azure: https://${SWA_HOST}/   (modo demonstração: https://${SWA_HOST}/?demo=1)"
echo
echo "Falta só o DNS do domínio próprio (D4). Peça ao responsável pelo DNS da Coopertec:"
echo "    ${CUSTOM_DOMAIN}   CNAME   ${SWA_HOST}"
echo "Quando o registro existir, crie a variável PMO_CUSTOM_DOMAIN=${CUSTOM_DOMAIN} no GitHub"
echo "e o pipeline associa o domínio no próximo deploy."
