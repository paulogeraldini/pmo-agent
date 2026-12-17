# ---------------------------------------------------------------------------
# M1 - Aviso no Teams a cada card criado no Azure DevOps (versão PowerShell, Windows)
#
# Antes de rodar:  az login   e   az account set --subscription "<assinatura>"
# Depois:          cole este script no PowerShell (ou .\deploy-m1.ps1)
#
# O que o script faz, nesta ordem:
#   1. Confere o login e pega a chave do aviso no cofre (Key Vault) da M2; na primeira vez, cria e guarda
#   2. Cria (ou atualiza) a conexão do Teams e a Logic App la-pmo-notify
#   3. Pede a autorização da conexão do Teams no portal, só se ela ainda não estiver autorizada
#   4. Cria o Service Hook "work item criado" no DevOps (só quando a chave é nova ou o hook não existe)
#   5. Manda um card de teste para o grupo Gerência Dados e BI
#
# Pode ser rodado de novo sem problema: a chave fica no cofre e é reaproveitada, então o aviso não para.
# Arquivo gerado por automation/m1-aviso-teams/build.sh - edite os arquivos em src/.
# ---------------------------------------------------------------------------
$ErrorActionPreference = 'Continue'

function Valor($nome, $padrao) { $v = [Environment]::GetEnvironmentVariable($nome); if ([string]::IsNullOrEmpty($v)) { $padrao } else { $v } }
$RG              = Valor 'RG' 'RG-BI-CooperTec'
$DEVOPS_ORG      = 'cooperpix'
$DEVOPS_PROJECT  = 'Dados e Business Intelligence'
$TEAMS_CHAT_ID   = '19:d883c8fb3a294a4c9d2b4165a5cffaaa@thread.v2'   # grupo "Gerência Dados e BI"
$BOARD_URL       = Valor 'BOARD_URL' 'https://pmodados.coopertec.com.br/'
$LA_NAME         = 'la-pmo-notify'
$CONN_NAME       = 'teams-pmo-notify'
$TRIGGER_NAME    = 'devops_workitem_created'
$SEGREDO_CHAVE   = 'm1-shared-key'
$DEVOPS_RESOURCE = '499b84ac-1321-427f-aa17-267ca6975798'

function Passo($t) { Write-Host ""; Write-Host "==> $t" -ForegroundColor Blue }
function Ok($t)    { Write-Host "    ok: $t" -ForegroundColor Green }
function Aviso($t) { Write-Host "    atenção: $t" -ForegroundColor Yellow }
# Falha lança exceção (tratada no fim): a janela do PowerShell nunca fecha antes de a mensagem ser lida
function Falha($t) { throw $t }
function Grava($caminho, $texto) { [IO.File]::WriteAllText($caminho, $texto, (New-Object Text.UTF8Encoding($false))) }
function AzCli { $s = & az @args 2>$null; if ($LASTEXITCODE -ne 0) { return $null }; return $s }

$WORKDIR = Join-Path ([IO.Path]::GetTempPath()) ("pmo-m1-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $WORKDIR | Out-Null

try {

if (-not (Get-Command az -ErrorAction SilentlyContinue)) { Falha "Azure CLI (az) não encontrado. Instale em https://aka.ms/installazurecliwindows, feche e abra o PowerShell e rode 'az login'." }

Grava (Join-Path $WORKDIR 'workflow.json') @'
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
'@

# Modelo ARM já compilado (do src/main.bicep): não depende de baixar o Bicep na máquina
Grava (Join-Path $WORKDIR 'main.json') @'
{
  "$schema": "https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#",
  "contentVersion": "1.0.0.0",
  "metadata": {
    "_generator": {
      "name": "bicep",
      "version": "0.49.2.45890",
      "templateHash": "11985278703847987230"
    }
  },
  "parameters": {
    "location": {
      "type": "string",
      "defaultValue": "[resourceGroup().location]",
      "metadata": {
        "description": "Região dos recursos. Padrão: a do resource group."
      }
    },
    "teamsChatId": {
      "type": "string",
      "metadata": {
        "description": "Id do chat em grupo do Teams que recebe os avisos (Gerência Dados e BI)."
      }
    },
    "sharedKey": {
      "type": "securestring",
      "metadata": {
        "description": "Chave compartilhada que o Service Hook envia no cabeçalho X-PMO-Key."
      }
    },
    "devopsOrg": {
      "type": "string",
      "defaultValue": "cooperpix"
    },
    "devopsProject": {
      "type": "string",
      "defaultValue": "Dados e Business Intelligence"
    },
    "boardUrl": {
      "type": "string",
      "defaultValue": "https://pmodados.coopertec.com.br/"
    },
    "logicAppName": {
      "type": "string",
      "defaultValue": "la-pmo-notify"
    },
    "connectionName": {
      "type": "string",
      "defaultValue": "teams-pmo-notify"
    }
  },
  "variables": {
    "$fxv#0": {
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
    },
    "tags": {
      "sistema": "pmo-agent",
      "item": "M1",
      "gerenciadoPor": "automation/m1-aviso-teams"
    }
  },
  "resources": [
    {
      "type": "Microsoft.Web/connections",
      "apiVersion": "2016-06-01",
      "name": "[parameters('connectionName')]",
      "location": "[parameters('location')]",
      "tags": "[variables('tags')]",
      "properties": {
        "displayName": "Teams - aviso de cards do PMO",
        "api": {
          "id": "[subscriptionResourceId('Microsoft.Web/locations/managedApis', parameters('location'), 'teams')]"
        }
      }
    },
    {
      "type": "Microsoft.Logic/workflows",
      "apiVersion": "2019-05-01",
      "name": "[parameters('logicAppName')]",
      "location": "[parameters('location')]",
      "tags": "[variables('tags')]",
      "properties": {
        "state": "Enabled",
        "definition": "[variables('$fxv#0')]",
        "parameters": {
          "$connections": {
            "value": {
              "teams": {
                "connectionId": "[resourceId('Microsoft.Web/connections', parameters('connectionName'))]",
                "connectionName": "[parameters('connectionName')]",
                "id": "[reference(resourceId('Microsoft.Web/connections', parameters('connectionName')), '2016-06-01').api.id]"
              }
            }
          },
          "teamsChatId": {
            "value": "[parameters('teamsChatId')]"
          },
          "sharedKey": {
            "value": "[parameters('sharedKey')]"
          },
          "devopsOrg": {
            "value": "[parameters('devopsOrg')]"
          },
          "devopsProject": {
            "value": "[parameters('devopsProject')]"
          },
          "boardUrl": {
            "value": "[parameters('boardUrl')]"
          }
        }
      },
      "dependsOn": [
        "[resourceId('Microsoft.Web/connections', parameters('connectionName'))]"
      ]
    }
  ],
  "outputs": {
    "logicAppId": {
      "type": "string",
      "value": "[resourceId('Microsoft.Logic/workflows', parameters('logicAppName'))]"
    },
    "connectionId": {
      "type": "string",
      "value": "[resourceId('Microsoft.Web/connections', parameters('connectionName'))]"
    }
  }
}
'@

# ---------------------------------------------------------------------------
Passo "1/5 Conferindo login e a chave do aviso"
$SUB_NAME = AzCli account show --query name -o tsv
if (-not $SUB_NAME) { Falha "faça 'az login' primeiro (e 'az account set --subscription ...')" }
$TENANT_ID = AzCli account show --query tenantId -o tsv
Write-Host "    conta: $(AzCli account show --query user.name -o tsv) | assinatura: $SUB_NAME"
$arqErro = Join-Path $WORKDIR 'erro.txt'
& az group show -n $RG -o none 2>$arqErro
if ($LASTEXITCODE -ne 0) { Falha ("resource group $RG não encontrado. Azure: " + ((Get-Content $arqErro -Raw) -replace "\s+", ' ')) }
$COFRE = AzCli keyvault list -g $RG --query "[?starts_with(name, 'kv-pmo-')].name | [0]" -o tsv
if (-not $COFRE) { Falha "não achei o cofre kv-pmo-* em $RG (ele é criado pela instalação da M2: rode o deploy-m2.ps1 antes)" }
$COFRE = "$COFRE".Trim()
$CHAVE = AzCli keyvault secret show --vault-name $COFRE -n $SEGREDO_CHAVE --query value -o tsv
$chaveNova = $false
if ([string]::IsNullOrWhiteSpace($CHAVE)) {
    $bytes = New-Object byte[] 24
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($bytes); $rng.Dispose()
    $CHAVE = -join ($bytes | ForEach-Object { $_.ToString('x2') })
    $arqChave = Join-Path $WORKDIR 'chave.txt'
    Grava $arqChave $CHAVE
    & az keyvault secret set --vault-name $COFRE -n $SEGREDO_CHAVE --file $arqChave --encoding utf-8 --content-type 'Chave do aviso M1 (Service Hook)' -o none 2>$arqErro
    Remove-Item -Force $arqChave -ErrorAction SilentlyContinue
    if ($LASTEXITCODE -ne 0) { Falha ("não consegui guardar a chave no cofre $COFRE. Azure: " + ((Get-Content $arqErro -Raw) -replace "\s+", ' ')) }
    $chaveNova = $true
    Ok "chave nova criada e guardada no cofre $COFRE"
} else {
    $CHAVE = "$CHAVE".Trim()
    Ok "chave reaproveitada do cofre $COFRE"
}

# ---------------------------------------------------------------------------
Passo "2/5 Criando (ou atualizando) a conexão do Teams e a Logic App $LA_NAME"
$parametros = [ordered]@{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = [ordered]@{
        teamsChatId    = @{ value = $TEAMS_CHAT_ID }
        sharedKey      = @{ value = $CHAVE }
        boardUrl       = @{ value = $BOARD_URL }
        devopsOrg      = @{ value = $DEVOPS_ORG }
        devopsProject  = @{ value = $DEVOPS_PROJECT }
        logicAppName   = @{ value = $LA_NAME }
        connectionName = @{ value = $CONN_NAME }
    }
}
$arqParametros = Join-Path $WORKDIR 'parametros.json'
Grava $arqParametros ($parametros | ConvertTo-Json -Depth 6)
& az deployment group create --resource-group $RG --name ("pmo-m1-notify-" + (Get-Date -Format 'yyyyMMddHHmmss')) `
    --template-file (Join-Path $WORKDIR 'main.json') --parameters ('@' + $arqParametros) -o none
if ($LASTEXITCODE -ne 0) { Falha "a criação dos recursos falhou (mensagem do Azure acima)" }
Remove-Item -Force $arqParametros -ErrorAction SilentlyContinue
$LA_ID   = ("" + (AzCli resource show -g $RG -n $LA_NAME --resource-type Microsoft.Logic/workflows --query id -o tsv)).Trim()
$CONN_ID = ("" + (AzCli resource show -g $RG -n $CONN_NAME --resource-type Microsoft.Web/connections --query id -o tsv)).Trim()
Ok "Logic App atualizada (botão Concluir no card)"

# ---------------------------------------------------------------------------
Passo "3/5 Conferindo a autorização da conexão do Teams"
function StatusConexao { $s = AzCli resource show --ids $CONN_ID --query 'properties.overallStatus' -o tsv; if ($s) { "$s".Trim() } else { 'Desconhecido' } }
if ((StatusConexao) -ne 'Connected') {
    Write-Host "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec e depois em 'Salvar':"
    Write-Host ""
    Write-Host "    https://portal.azure.com/#@$TENANT_ID/resource$CONN_ID/edit"
    Write-Host ""
    while ((StatusConexao) -ne 'Connected') {
        Read-Host "    Pressione Enter depois de salvar a autorização" | Out-Null
        if ((StatusConexao) -ne 'Connected') { Write-Host "    Ainda não aparece como conectada. Confira se clicou em Salvar." }
    }
}
Ok "conexão do Teams autorizada"

# ---------------------------------------------------------------------------
Passo "4/5 Conferindo o Service Hook no Azure DevOps"
# Chamadas ao DevOps pelo PowerShell (Invoke-RestMethod): no Windows o 'az rest' estraga '%' e '&' nas URLs
$token = ("" + (AzCli account get-access-token --resource $DEVOPS_RESOURCE --query accessToken -o tsv)).Trim()
if (-not $token) { Falha "não consegui um token do DevOps com a conta do az (rode 'az login' de novo)" }
$CAB_DEVOPS = @{ Authorization = "Bearer $token" }   # nome próprio: o PowerShell não diferencia maiúsculas em variáveis
function DevOps($metodo, $url, $corpo) {
    $p = @{ Method = $metodo; Uri = $url; Headers = $CAB_DEVOPS; ErrorAction = 'Stop' }
    if ($corpo) { $p.Body = [Text.Encoding]::UTF8.GetBytes(($corpo | ConvertTo-Json -Depth 8)); $p.ContentType = 'application/json; charset=utf-8' }
    Invoke-RestMethod @p
}
$CALLBACK_URL = ("" + (AzCli rest --method post --url "https://management.azure.com$LA_ID/triggers/$TRIGGER_NAME/listCallbackUrl?api-version=2016-06-01" --query value -o tsv)).Trim()
$ACCESS_ENDPOINT = ("" + (AzCli resource show --ids $LA_ID --query properties.accessEndpoint -o tsv)).Trim()
if (-not $CALLBACK_URL) { Falha "não consegui o endereço de chamada da Logic App" }
try {
    $projetos = DevOps 'Get' "https://dev.azure.com/$DEVOPS_ORG/_apis/projects?api-version=7.1"
    $PROJECT_ID = ($projetos.value | Where-Object { $_.name -eq $DEVOPS_PROJECT } | Select-Object -First 1).id
    $hooks = (DevOps 'Get' "https://dev.azure.com/$DEVOPS_ORG/_apis/hooks/subscriptions?api-version=7.1").value |
        Where-Object { $_.consumerId -eq 'webHooks' -and $_.eventType -eq 'workitem.created' -and ("" + $_.consumerInputs.url).StartsWith($ACCESS_ENDPOINT) }
} catch { Falha ("o DevOps recusou a consulta: " + $_.Exception.Message + ". Entre uma vez em https://dev.azure.com/$DEVOPS_ORG pelo navegador com a sua conta e rode de novo.") }
if (-not $PROJECT_ID) { Falha "a conta do az não enxerga o projeto $DEVOPS_PROJECT" }
$hooksLista = @($hooks)
# O gancho só é considerado em dia quando o cofre marca que ele já usa a chave guardada (etiqueta hook=sincronizado).
# Sem a marca (chave nova ou rodada anterior interrompida), o gancho é recriado.
$marca = ("" + (AzCli keyvault secret show --vault-name $COFRE -n $SEGREDO_CHAVE --query "tags.hook" -o tsv)).Trim()
if (-not $chaveNova -and $marca -eq 'sincronizado' -and $hooksLista.Count -ge 1) {
    Ok "Service Hook já ativo com a chave do cofre (nada a mudar)"
} else {
    foreach ($assinaturaAntiga in $hooksLista) { DevOps 'Delete' "https://dev.azure.com/$DEVOPS_ORG/_apis/hooks/subscriptions/$($assinaturaAntiga.id)?api-version=7.1" | Out-Null; Ok "Service Hook anterior desta Logic App substituído" }
    $assinatura = [ordered]@{
        publisherId = 'tfs'; eventType = 'workitem.created'; resourceVersion = '1.0'
        consumerId = 'webHooks'; consumerActionId = 'httpRequest'
        publisherInputs = @{ projectId = $PROJECT_ID }
        consumerInputs = [ordered]@{ url = $CALLBACK_URL; httpHeaders = ("X-PMO-Key:" + $CHAVE); resourceDetailsToSend = 'all'; messagesToSend = 'none'; detailedMessagesToSend = 'none' }
    }
    DevOps 'Post' "https://dev.azure.com/$DEVOPS_ORG/_apis/hooks/subscriptions?api-version=7.1" $assinatura | Out-Null
    & az keyvault secret set-attributes --vault-name $COFRE -n $SEGREDO_CHAVE --tags hook=sincronizado -o none 2>$null
    Ok "Service Hook 'work item criado' ativo no projeto $DEVOPS_PROJECT"
}

# ---------------------------------------------------------------------------
Passo "5/5 Testando"
$teste = @'
{ "eventType": "workitem.created", "resource": { "id": 0, "fields": {
  "System.Title": "[TESTE] Aviso de card novo - pode ignorar", "System.WorkItemType": "Task", "System.State": "To Do",
  "System.AreaPath": "Dados e Business Intelligence\\Dados", "System.IterationPath": "Dados e Business Intelligence\\Teste",
  "System.CreatedBy": "Paulo Denis Theodorowicz Geraldini <paulo.geraldini@coopercard.com.br>",
  "Microsoft.VSTS.Common.Priority": 4, "System.Tags": "teste" } } }
'@
function Status($cab) {
    try { (Invoke-WebRequest -UseBasicParsing -Method Post -Uri $CALLBACK_URL -Headers $cab -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($teste)) -ErrorAction Stop).StatusCode }
    catch { if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 } }
}
$semChave = Status @{}
if ($semChave -eq 401) { Ok "chamada sem chave recusada (401)" } else { Aviso "chamada sem chave devolveu $semChave (esperado 401)" }
$comChave = Status @{ 'X-PMO-Key' = $CHAVE }
if ($comChave -ne 202) { Falha "a Logic App devolveu $comChave para o teste (esperado 202)" }
Ok "card de teste enviado (com o botão Concluir)"
Write-Host ""
Write-Host "M1 atualizada. Confira o card [TESTE] no grupo Gerência Dados e BI e avise o Claude." -ForegroundColor Green

} catch {
    Write-Host ""
    Write-Host ("    erro: " + $_.Exception.Message) -ForegroundColor Red
    Write-Host "    Corrija o ponto acima e rode o script de novo (ele pode ser repetido sem problema)."
} finally {
    Remove-Item -Recurse -Force $WORKDIR -ErrorAction SilentlyContinue
    Write-Host ""
    Read-Host "Pressione Enter para fechar" | Out-Null
}
