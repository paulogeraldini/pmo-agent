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
#   4. Manda um card de teste para o grupo Gerência Dados e BI
#
# Pode ser rodado de novo sem problema: ele troca a chave e recria o próprio Service Hook.
# Arquivo gerado por automation/m1-aviso-teams/build.sh - edite os arquivos em src/.
# ---------------------------------------------------------------------------
set -euo pipefail

RG="${RG:-RG-BI-CooperTec}"
DEVOPS_ORG="cooperpix"
DEVOPS_PROJECT="Dados e Business Intelligence"
# Chat em grupo "Gerência Dados e BI" (time de Dados)
TEAMS_CHAT_ID="19:d883c8fb3a294a4c9d2b4165a5cffaaa@thread.v2"
BOARD_URL="${BOARD_URL:-https://pmodados.coopertec.com.br/}"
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
{
  "$schema": "https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#",
  "contentVersion": "1.0.0.0",
  "parameters": {
    "$connections": {
      "type": "Object",
      "defaultValue": {}
    },
    "teamsChatId": {
      "type": "String"
    },
    "sharedKey": {
      "type": "SecureString"
    },
    "devopsOrg": {
      "type": "String"
    },
    "devopsProject": {
      "type": "String"
    },
    "boardUrl": {
      "type": "String"
    }
  },
  "triggers": {
    "devops_workitem_created": {
      "type": "Request",
      "kind": "Http",
      "inputs": {
        "method": "POST",
        "schema": {}
      }
    }
  },
  "actions": {
    "Validar_origem": {
      "type": "If",
      "runAfter": {},
      "expression": {
        "and": [
          {
            "equals": [
              "@coalesce(triggerOutputs()?['headers']?['X-PMO-Key'], '')",
              "@parameters('sharedKey')"
            ]
          }
        ]
      },
      "actions": {
        "Aceitar": {
          "type": "Response",
          "kind": "Http",
          "runAfter": {},
          "inputs": {
            "statusCode": 202,
            "body": "recebido"
          }
        },
        "Campos": {
          "type": "Compose",
          "runAfter": {
            "Aceitar": [
              "Succeeded"
            ]
          },
          "inputs": {
            "id": "@{triggerBody()?['resource']?['id']}",
            "titulo": "@{coalesce(triggerBody()?['resource']?['fields']?['System.Title'], '(sem título)')}",
            "tipo": "@{coalesce(triggerBody()?['resource']?['fields']?['System.WorkItemType'], 'Item')}",
            "estado": "@{coalesce(triggerBody()?['resource']?['fields']?['System.State'], '-')}",
            "area": "@{last(split(coalesce(triggerBody()?['resource']?['fields']?['System.AreaPath'], '-'), '\\'))}",
            "sprint": "@{last(split(coalesce(triggerBody()?['resource']?['fields']?['System.IterationPath'], '-'), '\\'))}",
            "prioridade": "@{coalesce(string(triggerBody()?['resource']?['fields']?['Microsoft.VSTS.Common.Priority']), '-')}",
            "tags": "@{coalesce(triggerBody()?['resource']?['fields']?['System.Tags'], '')}",
            "responsavelBruto": "@{coalesce(triggerBody()?['resource']?['fields']?['System.AssignedTo'], '')}",
            "criadoPorBruto": "@{coalesce(triggerBody()?['resource']?['fields']?['System.CreatedBy'], '')}"
          }
        },
        "Pessoas": {
          "type": "Compose",
          "runAfter": {
            "Campos": [
              "Succeeded"
            ]
          },
          "inputs": {
            "nome": "@{trim(first(split(outputs('Campos')?['responsavelBruto'], '<')))}",
            "email": "@{if(contains(outputs('Campos')?['responsavelBruto'], '<'), trim(first(split(last(split(outputs('Campos')?['responsavelBruto'], '<')), '>'))), '')}",
            "criadoPor": "@{if(empty(outputs('Campos')?['criadoPorBruto']), '-', trim(first(split(outputs('Campos')?['criadoPorBruto'], '<'))))}",
            "origem": "@{if(contains(toLower(outputs('Campos')?['tags']), 'origem-teams'), 'Teams (automático)', 'Manual')}",
            "prioridadeTexto": "@{if(equals(outputs('Campos')?['prioridade'], '1'), '1 - crítica', if(equals(outputs('Campos')?['prioridade'], '2'), '2 - alta', if(equals(outputs('Campos')?['prioridade'], '3'), '3 - média', if(equals(outputs('Campos')?['prioridade'], '4'), '4 - baixa', '-'))))}",
            "link": "@{concat('https://dev.azure.com/', parameters('devopsOrg'), '/', uriComponent(parameters('devopsProject')), '/_workitems/edit/', outputs('Campos')?['id'])}"
          }
        },
        "Card": {
          "type": "Compose",
          "runAfter": {
            "Pessoas": [
              "Succeeded"
            ]
          },
          "inputs": {
            "type": "AdaptiveCard",
            "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
            "version": "1.4",
            "msteams": {
              "width": "Full",
              "entities": "@if(empty(outputs('Pessoas')?['email']), json('[]'), createArray(addProperty(addProperty(json('{\"type\":\"mention\"}'), 'text', concat('<at>', outputs('Pessoas')?['nome'], '</at>')), 'mentioned', addProperty(addProperty(json('{}'), 'id', outputs('Pessoas')?['email']), 'name', outputs('Pessoas')?['nome']))))"
            },
            "body": [
              {
                "type": "TextBlock",
                "text": "Novo card no board de Dados: @{outputs('Campos')?['tipo']} #@{outputs('Campos')?['id']}",
                "size": "Small",
                "isSubtle": true,
                "wrap": true
              },
              {
                "type": "TextBlock",
                "text": "@{outputs('Campos')?['titulo']}",
                "size": "Medium",
                "weight": "Bolder",
                "wrap": true
              },
              {
                "type": "TextBlock",
                "text": "Responsável: @{if(empty(outputs('Pessoas')?['email']), if(empty(outputs('Pessoas')?['nome']), 'sem responsável', outputs('Pessoas')?['nome']), concat('<at>', outputs('Pessoas')?['nome'], '</at>'))}",
                "wrap": true
              },
              {
                "type": "FactSet",
                "facts": [
                  {
                    "title": "Área",
                    "value": "@{outputs('Campos')?['area']}"
                  },
                  {
                    "title": "Sprint",
                    "value": "@{outputs('Campos')?['sprint']}"
                  },
                  {
                    "title": "Estado",
                    "value": "@{outputs('Campos')?['estado']}"
                  },
                  {
                    "title": "Prioridade",
                    "value": "@{outputs('Pessoas')?['prioridadeTexto']}"
                  },
                  {
                    "title": "Criado por",
                    "value": "@{outputs('Pessoas')?['criadoPor']}"
                  },
                  {
                    "title": "Origem",
                    "value": "@{outputs('Pessoas')?['origem']}"
                  }
                ]
              }
            ],
            "actions": [
              {
                "type": "Action.OpenUrl",
                "title": "Concluir",
                "style": "positive",
                "url": "@{concat(parameters('boardUrl'), if(contains(parameters('boardUrl'), '?'), '&', '?'), 'concluir=', outputs('Campos')?['id'])}"
              },
              {
                "type": "Action.OpenUrl",
                "title": "Abrir no DevOps",
                "url": "@{outputs('Pessoas')?['link']}"
              },
              {
                "type": "Action.OpenUrl",
                "title": "Abrir o board",
                "url": "@{parameters('boardUrl')}"
              }
            ]
          }
        },
        "Postar_card": {
          "type": "ApiConnection",
          "runAfter": {
            "Card": [
              "Succeeded"
            ]
          },
          "inputs": {
            "host": {
              "connection": {
                "name": "@parameters('$connections')['teams']['connectionId']"
              }
            },
            "method": "post",
            "path": "/v1.0/teams/conversation/adaptivecard/poster/Flow bot/location/@{encodeURIComponent('Group chat')}",
            "body": {
              "recipient": "@parameters('teamsChatId')",
              "messageBody": "@{string(outputs('Card'))}"
            }
          }
        },
        "Postar_card_sem_mencao": {
          "type": "ApiConnection",
          "runAfter": {
            "Postar_card": [
              "Failed"
            ]
          },
          "inputs": {
            "host": {
              "connection": {
                "name": "@parameters('$connections')['teams']['connectionId']"
              }
            },
            "method": "post",
            "path": "/v1.0/teams/conversation/adaptivecard/poster/Flow bot/location/@{encodeURIComponent('Group chat')}",
            "body": {
              "recipient": "@parameters('teamsChatId')",
              "messageBody": "@{replace(replace(string(setProperty(outputs('Card'), 'msteams', json('{\"width\":\"Full\",\"entities\":[]}'))), '<at>', ''), '</at>', '')}"
            }
          }
        },
        "Postar_como_usuario": {
          "type": "ApiConnection",
          "runAfter": {
            "Postar_card_sem_mencao": [
              "Failed"
            ]
          },
          "inputs": {
            "host": {
              "connection": {
                "name": "@parameters('$connections')['teams']['connectionId']"
              }
            },
            "method": "post",
            "path": "/v1.0/teams/conversation/adaptivecard/poster/User/location/@{encodeURIComponent('Group chat')}",
            "body": {
              "recipient": "@parameters('teamsChatId')",
              "messageBody": "@{replace(replace(string(setProperty(outputs('Card'), 'msteams', json('{\"width\":\"Full\",\"entities\":[]}'))), '<at>', ''), '</at>', '')}"
            }
          }
        }
      },
      "else": {
        "actions": {
          "Recusar": {
            "type": "Response",
            "kind": "Http",
            "runAfter": {},
            "inputs": {
              "statusCode": 401,
              "body": "origem não autorizada"
            }
          }
        }
      }
    }
  },
  "outputs": {}
}
__WORKFLOW__

cat > "$WORKDIR/main.bicep" <<'__BICEP__'
// M1 - Aviso no Teams a cada card criado no Azure DevOps
// Recursos: conexão gerenciada do Teams + Logic App la-pmo-notify (plano Consumption)

@description('Região dos recursos. Padrão: a do resource group.')
param location string = resourceGroup().location

@description('Id do chat em grupo do Teams que recebe os avisos (Gerência Dados e BI).')
param teamsChatId string

@secure()
@description('Chave compartilhada que o Service Hook envia no cabeçalho X-PMO-Key.')
param sharedKey string

param devopsOrg string = 'cooperpix'
param devopsProject string = 'Dados e Business Intelligence'
param boardUrl string = 'https://pmodados.coopertec.com.br/'

param logicAppName string = 'la-pmo-notify'
param connectionName string = 'teams-pmo-notify'

var tags = {
  sistema: 'pmo-agent'
  item: 'M1'
  gerenciadoPor: 'automation/m1-aviso-teams'
}

resource teamsConnection 'Microsoft.Web/connections@2016-06-01' = {
  name: connectionName
  location: location
  tags: tags
  properties: {
    displayName: 'Teams - aviso de cards do PMO'
    api: {
      id: subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'teams')
    }
  }
}

resource logicApp 'Microsoft.Logic/workflows@2019-05-01' = {
  name: logicAppName
  location: location
  tags: tags
  properties: {
    state: 'Enabled'
    definition: loadJsonContent('workflow.json')
    parameters: {
      '$connections': {
        value: {
          teams: {
            connectionId: teamsConnection.id
            connectionName: teamsConnection.name
            id: teamsConnection.properties.api.id
          }
        }
      }
      teamsChatId: { value: teamsChatId }
      sharedKey: { value: sharedKey }
      devopsOrg: { value: devopsOrg }
      devopsProject: { value: devopsProject }
      boardUrl: { value: boardUrl }
    }
  }
}

output logicAppId string = logicApp.id
output connectionId string = teamsConnection.id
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
  --parameters teamsChatId="$TEAMS_CHAT_ID" \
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
      "System.AssignedTo": "Paulo Denis Theodorowicz Geraldini <paulo.geraldini@coopercard.com.br>",
      "System.CreatedBy": "Paulo Denis Theodorowicz Geraldini <paulo.geraldini@coopercard.com.br>",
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
  printf '\033[1;32mM1 no ar.\033[0m Confira o card [TESTE] no grupo Gerência Dados e BI.\n'
else
  echo "Última execução da Logic App: $ULTIMO."
  echo "Veja o detalhe em: https://portal.azure.com/#@${TENANT_ID}/resource${LA_ID}/logicApp"
fi
echo "A partir de agora, todo card criado no projeto ${DEVOPS_PROJECT} gera um aviso no grupo Gerência Dados e BI."
