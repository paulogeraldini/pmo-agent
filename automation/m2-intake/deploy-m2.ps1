# ---------------------------------------------------------------------------
# M2 - Varredura do Teams cria cards no Backlog (instalação da Logic App la-pmo-intake)
# Versão PowerShell (Windows PowerShell 5.1 ou PowerShell 7). Precisa só do Azure CLI (az).
#
# Antes de rodar:
#     az login
#     az account set --subscription "<id ou nome da assinatura>"
# Depois:
#     .\deploy-m2.ps1
# Se o Windows bloquear a execução do script:
#     powershell -ExecutionPolicy Bypass -File .\deploy-m2.ps1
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
$ErrorActionPreference = 'Continue'   # erros de comandos nativos são conferidos por $LASTEXITCODE

function Valor($nome, $padrao) { $v = [Environment]::GetEnvironmentVariable($nome); if ([string]::IsNullOrEmpty($v)) { $padrao } else { $v } }

$RG              = Valor 'RG' 'RG-BI-CooperTec'
$SWA_NAME        = Valor 'SWA_NAME' 'swa-pmo-dados'
$API_BASE        = Valor 'API_BASE' 'https://pmodados.coopertec.com.br/'
$DEVOPS_ORG      = 'cooperpix'
$DEVOPS_PROJECT  = 'Dados e Business Intelligence'
$SITE_SHAREPOINT = Valor 'SITE_SHAREPOINT' 'https://coopercard1.sharepoint.com/sites/CooperTec-DadoseBI'
$PASTA_INTAKE_ID = Valor 'PASTA_INTAKE_ID' '%252fShared Documents%252fPMO%252fintake'
$ACESSO_DEVOPS   = Valor 'ACESSO_DEVOPS' 'stakeholder'   # stakeholder não gera licença paga
$LA_NAME         = 'la-pmo-intake'
$CONN_NAME       = 'sharepoint-pmo-intake'
$TRIGGER_NAME    = 'Recorrencia'
$DEVOPS_RESOURCE = '499b84ac-1321-427f-aa17-267ca6975798'

function Passo($t)  { Write-Host ""; Write-Host "==> $t" -ForegroundColor Blue }
function Ok($t)     { Write-Host "    ok: $t" -ForegroundColor Green }
function Aviso($t)  { Write-Host "    atenção: $t" -ForegroundColor Yellow }
# Falha lança uma exceção (tratada no fim do script): assim a janela do PowerShell nunca fecha antes de a mensagem ser lida
function Falha($t)  { throw $t }

# Grava texto em UTF-8 sem BOM (o az não aceita BOM em arquivos JSON)
function Grava($caminho, $texto) { [IO.File]::WriteAllText($caminho, $texto, (New-Object Text.UTF8Encoding($false))) }

# Roda o az e devolve a saída; $null se falhar
function AzCli {
    $saida = & az @args 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return $saida
}

$WORKDIR = Join-Path ([IO.Path]::GetTempPath()) ("pmo-m2-" + [Guid]::NewGuid().ToString('N'))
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
    "apiBase": {
      "type": "String"
    },
    "intakeKey": {
      "type": "SecureString"
    },
    "devopsOrg": {
      "type": "String"
    },
    "devopsProject": {
      "type": "String"
    },
    "janelaMinutos": {
      "type": "Int",
      "defaultValue": 180
    },
    "siteSharePoint": {
      "type": "String"
    },
    "pastaIntakeId": {
      "type": "String"
    }
  },
  "triggers": {
    "Recorrencia": {
      "type": "Recurrence",
      "recurrence": {
        "frequency": "Minute",
        "interval": 10
      }
    }
  },
  "actions": {
    "Arquivos": {
      "type": "ApiConnection",
      "runAfter": {
        "Variavel_falhas": [
          "Succeeded"
        ]
      },
      "inputs": {
        "host": {
          "connection": {
            "name": "@parameters('$connections')['sharepointonline']['connectionId']"
          }
        },
        "method": "get",
        "path": "/datasets/@{encodeURIComponent(encodeURIComponent(parameters('siteSharePoint')))}/folders/@{encodeURIComponent(parameters('pastaIntakeId'))}"
      }
    },
    "Arquivos_recentes": {
      "type": "Query",
      "runAfter": {
        "Arquivos": [
          "Succeeded"
        ]
      },
      "inputs": {
        "from": "@coalesce(body('Arquivos')?['value'], body('Arquivos'))",
        "where": "@and(equals(item()?['IsFolder'], false), endsWith(toLower(item()?['Name']), '.json'), greater(ticks(item()?['LastModified']), ticks(addMinutes(utcNow(), mul(-1, parameters('janelaMinutos'))))))"
      }
    },
    "Para_cada_arquivo": {
      "type": "Foreach",
      "runAfter": {
        "Arquivos_recentes": [
          "Succeeded"
        ]
      },
      "foreach": "@body('Arquivos_recentes')",
      "runtimeConfiguration": {
        "concurrency": {
          "repetitions": 1
        }
      },
      "actions": {
        "Conteudo": {
          "type": "ApiConnection",
          "runAfter": {},
          "inputs": {
            "host": {
              "connection": {
                "name": "@parameters('$connections')['sharepointonline']['connectionId']"
              }
            },
            "method": "get",
            "path": "/datasets/@{encodeURIComponent(encodeURIComponent(parameters('siteSharePoint')))}/files/@{encodeURIComponent(items('Para_cada_arquivo')?['Id'])}/content",
            "queries": {
              "inferContentType": true
            }
          }
        },
        "Arquivo_json": {
          "type": "Compose",
          "runAfter": {
            "Conteudo": [
              "Succeeded"
            ]
          },
          "inputs": "@json(if(contains(string(body('Conteudo')), '$content'), base64ToString(body('Conteudo')?['$content']), string(body('Conteudo'))))"
        },
        "Entregar_lote": {
          "type": "Http",
          "runAfter": {
            "Arquivo_json": [
              "Succeeded"
            ]
          },
          "inputs": {
            "method": "POST",
            "uri": "@{parameters('apiBase')}api/intake/lote",
            "headers": {
              "Content-Type": "application/json",
              "X-Pmo-Intake-Key": "@parameters('intakeKey')"
            },
            "body": {
              "demandas": "@coalesce(outputs('Arquivo_json')?['demandas'], json('[]'))"
            }
          }
        },
        "Para_cada_item": {
          "type": "Foreach",
          "runAfter": {
            "Entregar_lote": [
              "Succeeded"
            ]
          },
          "foreach": "@coalesce(body('Entregar_lote')?['itens'], json('[]'))",
          "runtimeConfiguration": {
            "concurrency": {
              "repetitions": 1
            }
          },
          "actions": {
            "Processar": {
              "type": "Switch",
              "runAfter": {
                "Zerar_erro": [
                  "Succeeded"
                ]
              },
              "expression": "@items('Para_cada_item')?['tipo']",
              "cases": {
                "Nova": {
                  "case": "nova",
                  "actions": {
                    "Tentar_com_area": {
                      "type": "Scope",
                      "runAfter": {},
                      "actions": {
                        "Criar_card": {
                          "type": "Http",
                          "runAfter": {},
                          "inputs": {
                            "method": "POST",
                            "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workitems/$Product%20Backlog%20Item?api-version=7.0",
                            "headers": {
                              "Content-Type": "application/json-patch+json"
                            },
                            "body": "@items('Para_cada_item')?['patch']",
                            "authentication": {
                              "type": "ManagedServiceIdentity",
                              "audience": "499b84ac-1321-427f-aa17-267ca6975798"
                            }
                          }
                        }
                      }
                    },
                    "Tentar_sem_area": {
                      "type": "Scope",
                      "runAfter": {
                        "Tentar_com_area": [
                          "Failed",
                          "TimedOut"
                        ]
                      },
                      "actions": {
                        "Criar_card_sem_area": {
                          "type": "Http",
                          "runAfter": {},
                          "inputs": {
                            "method": "POST",
                            "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workitems/$Product%20Backlog%20Item?api-version=7.0",
                            "headers": {
                              "Content-Type": "application/json-patch+json"
                            },
                            "body": "@items('Para_cada_item')?['patchSemArea']",
                            "authentication": {
                              "type": "ManagedServiceIdentity",
                              "audience": "499b84ac-1321-427f-aa17-267ca6975798"
                            }
                          }
                        }
                      }
                    },
                    "Definir_resultado": {
                      "type": "SetVariable",
                      "runAfter": {
                        "Tentar_com_area": [
                          "Succeeded",
                          "Failed",
                          "TimedOut"
                        ],
                        "Tentar_sem_area": [
                          "Succeeded",
                          "Failed",
                          "Skipped",
                          "TimedOut"
                        ]
                      },
                      "inputs": {
                        "name": "resultadoId",
                        "value": "@int(coalesce(actions('Criar_card')?['outputs']?['body']?['id'], actions('Criar_card_sem_area')?['outputs']?['body']?['id'], 0))"
                      }
                    },
                    "Definir_erro": {
                      "type": "SetVariable",
                      "runAfter": {
                        "Definir_resultado": [
                          "Succeeded"
                        ]
                      },
                      "inputs": {
                        "name": "resultadoErro",
                        "value": "@{coalesce(actions('Criar_card_sem_area')?['outputs']?['body']?['message'], actions('Criar_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
                      }
                    }
                  }
                },
                "Comentario": {
                  "case": "comentario",
                  "actions": {
                    "Comentar_no_card": {
                      "type": "Http",
                      "runAfter": {},
                      "inputs": {
                        "method": "POST",
                        "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workItems/@{items('Para_cada_item')?['cardId']}/comments?api-version=7.0-preview.4",
                        "headers": {
                          "Content-Type": "application/json"
                        },
                        "body": {
                          "text": "@items('Para_cada_item')?['comentario']"
                        },
                        "authentication": {
                          "type": "ManagedServiceIdentity",
                          "audience": "499b84ac-1321-427f-aa17-267ca6975798"
                        }
                      }
                    },
                    "Definir_resultado": {
                      "type": "SetVariable",
                      "runAfter": {
                        "Comentar_no_card": [
                          "Succeeded",
                          "Failed",
                          "TimedOut"
                        ]
                      },
                      "inputs": {
                        "name": "resultadoId",
                        "value": "@if(equals(actions('Comentar_no_card')?['status'], 'Succeeded'), int(items('Para_cada_item')?['cardId']), 0)"
                      }
                    },
                    "Definir_erro": {
                      "type": "SetVariable",
                      "runAfter": {
                        "Definir_resultado": [
                          "Succeeded"
                        ]
                      },
                      "inputs": {
                        "name": "resultadoErro",
                        "value": "@{coalesce(actions('Comentar_no_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
                      }
                    }
                  }
                }
              },
              "default": {
                "actions": {
                  "Tipo_desconhecido": {
                    "type": "SetVariable",
                    "runAfter": {},
                    "inputs": {
                      "name": "resultadoErro",
                      "value": "tipo desconhecido"
                    }
                  }
                }
              }
            },
            "Deu_certo": {
              "type": "If",
              "runAfter": {
                "Processar": [
                  "Succeeded",
                  "Failed"
                ]
              },
              "expression": {
                "and": [
                  {
                    "greater": [
                      "@variables('resultadoId')",
                      0
                    ]
                  }
                ]
              },
              "actions": {
                "Confirmar": {
                  "type": "Http",
                  "runAfter": {},
                  "inputs": {
                    "method": "POST",
                    "uri": "@{parameters('apiBase')}api/intake/confirmar",
                    "headers": {
                      "Content-Type": "application/json",
                      "X-Pmo-Intake-Key": "@parameters('intakeKey')"
                    },
                    "body": {
                      "hash": "@items('Para_cada_item')?['hash']",
                      "cardId": "@variables('resultadoId')"
                    }
                  }
                }
              },
              "else": {
                "actions": {
                  "Registrar_falha": {
                    "type": "Http",
                    "runAfter": {},
                    "inputs": {
                      "method": "POST",
                      "uri": "@{parameters('apiBase')}api/intake/falha",
                      "headers": {
                        "Content-Type": "application/json",
                        "X-Pmo-Intake-Key": "@parameters('intakeKey')"
                      },
                      "body": {
                        "hash": "@items('Para_cada_item')?['hash']",
                        "motivo": "@variables('resultadoErro')"
                      }
                    }
                  },
                  "Contar_falha": {
                    "type": "IncrementVariable",
                    "runAfter": {
                      "Registrar_falha": [
                        "Succeeded",
                        "Failed"
                      ]
                    },
                    "inputs": {
                      "name": "falhas",
                      "value": 1
                    }
                  }
                }
              }
            },
            "Zerar_id": {
              "type": "SetVariable",
              "runAfter": {},
              "inputs": {
                "name": "resultadoId",
                "value": 0
              }
            },
            "Zerar_erro": {
              "type": "SetVariable",
              "runAfter": {
                "Zerar_id": [
                  "Succeeded"
                ]
              },
              "inputs": {
                "name": "resultadoErro",
                "value": ""
              }
            }
          }
        }
      }
    },
    "Variavel_id": {
      "type": "InitializeVariable",
      "runAfter": {},
      "inputs": {
        "variables": [
          {
            "name": "resultadoId",
            "type": "Integer",
            "value": 0
          }
        ]
      }
    },
    "Variavel_erro": {
      "type": "InitializeVariable",
      "runAfter": {
        "Variavel_id": [
          "Succeeded"
        ]
      },
      "inputs": {
        "variables": [
          {
            "name": "resultadoErro",
            "type": "String",
            "value": ""
          }
        ]
      }
    },
    "Variavel_falhas": {
      "type": "InitializeVariable",
      "runAfter": {
        "Variavel_erro": [
          "Succeeded"
        ]
      },
      "inputs": {
        "variables": [
          {
            "name": "falhas",
            "type": "Integer",
            "value": 0
          }
        ]
      }
    },
    "Conferir_falhas": {
      "type": "If",
      "runAfter": {
        "Para_cada_arquivo": [
          "Succeeded",
          "Failed"
        ]
      },
      "expression": {
        "and": [
          {
            "greater": [
              "@variables('falhas')",
              0
            ]
          }
        ]
      },
      "actions": {
        "Terminar_com_falha": {
          "type": "Terminate",
          "runAfter": {},
          "inputs": {
            "runStatus": "Failed",
            "runError": {
              "code": "IntakeComFalha",
              "message": "@{concat(string(variables('falhas')), ' demanda(s) não viraram card. Último motivo: ', variables('resultadoErro'))}"
            }
          }
        }
      }
    }
  },
  "outputs": {}
}
'@

Grava (Join-Path $WORKDIR 'main.bicep') @'
// M2 - Varredura do Teams cria cards no Backlog
// Recursos: conexão do SharePoint Online (pasta do site da equipe onde o Claude deposita os arquivos)
// + Logic App la-pmo-intake (plano Consumption, com identidade gerenciada para criar o card no Azure DevOps).

@description('Região dos recursos. Padrão: a do resource group.')
param location string = resourceGroup().location

@description('Endereço do board, com a barra final (a API fica em /api/intake).')
param apiBase string = 'https://pmodados.coopertec.com.br/'

@secure()
@description('Chave compartilhada com a API (configuração INTAKE_KEY do Static Web Apps).')
param intakeKey string

param devopsOrg string = 'cooperpix'
param devopsProject string = 'Dados e Business Intelligence'

@description('Site do SharePoint da equipe de Dados e BI.')
param siteSharePoint string = 'https://coopercard1.sharepoint.com/sites/CooperTec-DadoseBI'

@description('Pasta do site onde o Claude grava um JSON por varredura, no formato de identificador do conector (barras duplamente codificadas).')
param pastaIntakeId string = '%252fShared Documents%252fPMO%252fintake'

@description('Só arquivos criados nesta janela são lidos a cada rodada; a API ignora o que já virou card.')
param janelaMinutos int = 180

param logicAppName string = 'la-pmo-intake'
param connectionName string = 'sharepoint-pmo-intake'

var tags = {
  sistema: 'pmo-agent'
  item: 'M2'
  gerenciadoPor: 'automation/m2-intake'
}

resource sharepoint 'Microsoft.Web/connections@2016-06-01' = {
  name: connectionName
  location: location
  tags: tags
  properties: {
    displayName: 'SharePoint - entrada da varredura do Teams (PMO)'
    api: {
      id: subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'sharepointonline')
    }
  }
}

resource logicApp 'Microsoft.Logic/workflows@2019-05-01' = {
  name: logicAppName
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    state: 'Enabled'
    definition: loadJsonContent('workflow.json')
    parameters: {
      '$connections': {
        value: {
          sharepointonline: {
            connectionId: sharepoint.id
            connectionName: sharepoint.name
            id: sharepoint.properties.api.id
          }
        }
      }
      apiBase: { value: apiBase }
      intakeKey: { value: intakeKey }
      devopsOrg: { value: devopsOrg }
      devopsProject: { value: devopsProject }
      siteSharePoint: { value: siteSharePoint }
      pastaIntakeId: { value: pastaIntakeId }
      janelaMinutos: { value: janelaMinutos }
    }
  }
}

output logicAppId string = logicApp.id
output principalId string = logicApp.identity.principalId
output connectionId string = sharepoint.id
'@

# ---------------------------------------------------------------------------
Passo "1/5 Conferindo login, resource group e a chave da API"
$SUB_NAME = AzCli account show --query name -o tsv
if (-not $SUB_NAME) { Falha "faça 'az login' primeiro (e 'az account set --subscription ...')" }
$TENANT_ID = AzCli account show --query tenantId -o tsv
AzCli group show -n $RG -o none | Out-Null
if ($LASTEXITCODE -ne 0) { Falha "resource group $RG não encontrado na assinatura $SUB_NAME (confira o 'az account set')" }
AzCli staticwebapp show -n $SWA_NAME -g $RG -o none | Out-Null
if ($LASTEXITCODE -ne 0) { Falha "Static Web Apps $SWA_NAME não encontrado em $RG" }

$INTAKE_KEY = AzCli staticwebapp appsettings list -n $SWA_NAME -g $RG --query 'properties.INTAKE_KEY' -o tsv
if ([string]::IsNullOrWhiteSpace($INTAKE_KEY) -or $INTAKE_KEY -eq 'null' -or $INTAKE_KEY -eq 'None') {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($bytes); $rng.Dispose()
    $INTAKE_KEY = -join ($bytes | ForEach-Object { $_.ToString('x2') })
    & az staticwebapp appsettings set -n $SWA_NAME -g $RG --setting-names "INTAKE_KEY=$INTAKE_KEY" -o none
    if ($LASTEXITCODE -ne 0) { Falha "não consegui gravar a chave INTAKE_KEY no $SWA_NAME" }
    Ok "chave INTAKE_KEY criada no $SWA_NAME"
} else {
    $INTAKE_KEY = "$INTAKE_KEY".Trim()
    Ok "chave INTAKE_KEY já existe no $SWA_NAME; reaproveitada"
}
Ok "assinatura: $SUB_NAME | resource group: $RG"

# ---------------------------------------------------------------------------
Passo "2/5 Criando a conexão do SharePoint e a Logic App $LA_NAME"
$parametros = [ordered]@{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = [ordered]@{
        intakeKey       = @{ value = $INTAKE_KEY }
        apiBase         = @{ value = $API_BASE }
        devopsOrg       = @{ value = $DEVOPS_ORG }
        devopsProject   = @{ value = $DEVOPS_PROJECT }
        siteSharePoint  = @{ value = $SITE_SHAREPOINT }
        pastaIntakeId   = @{ value = $PASTA_INTAKE_ID }
        logicAppName    = @{ value = $LA_NAME }
        connectionName  = @{ value = $CONN_NAME }
    }
}
$arqParametros = Join-Path $WORKDIR 'parametros.json'
Grava $arqParametros ($parametros | ConvertTo-Json -Depth 6)

$nomeDeploy = "pmo-m2-intake-" + (Get-Date -Format 'yyyyMMddHHmmss')
$saidaJson = & az deployment group create --resource-group $RG --name $nomeDeploy `
    --template-file (Join-Path $WORKDIR 'main.bicep') --parameters ('@' + $arqParametros) `
    --query properties.outputs -o json
if ($LASTEXITCODE -ne 0) { Falha "a criação dos recursos falhou (mensagem do Azure acima)" }
$saida = ($saidaJson -join "`n") | ConvertFrom-Json
$LA_ID        = $saida.logicAppId.value
$PRINCIPAL_ID = $saida.principalId.value
$CONN_ID      = $saida.connectionId.value
Ok "Logic App criada (identidade $PRINCIPAL_ID)"

# ---------------------------------------------------------------------------
Passo "3/5 Autorizando a conexão do SharePoint (único passo manual)"
function StatusConexao {
    $s = AzCli resource show --ids $CONN_ID --query 'properties.overallStatus' -o tsv
    if ($s) { "$s".Trim() } else { 'Desconhecido' }
}
if ((StatusConexao) -ne 'Connected') {
    Write-Host "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec (que tenha acesso ao site CooperTec-DadoseBI) e depois em 'Salvar':"
    Write-Host ""
    Write-Host "    https://portal.azure.com/#@$TENANT_ID/resource$CONN_ID/edit"
    Write-Host ""
    while ((StatusConexao) -ne 'Connected') {
        Read-Host "    Pressione Enter depois de salvar a autorização" | Out-Null
        if ((StatusConexao) -ne 'Connected') { Write-Host "    Ainda não aparece como conectada. Confira se clicou em Salvar." }
    }
}
Ok "conexão do SharePoint autorizada"

# ---------------------------------------------------------------------------
Passo "4/5 Dando à Logic App acesso ao projeto no Azure DevOps"
$PROJECT_ENC = [Uri]::EscapeDataString($DEVOPS_PROJECT)
$projJson = & az rest --resource $DEVOPS_RESOURCE --url "https://dev.azure.com/$DEVOPS_ORG/_apis/projects/${PROJECT_ENC}?api-version=7.1" -o json 2>$null
if ($LASTEXITCODE -ne 0) { Falha "sem acesso ao projeto $DEVOPS_PROJECT no DevOps (confira se a conta do 'az login' participa da organização $DEVOPS_ORG)" }
$PROJECT_ID = (($projJson -join "`n") | ConvertFrom-Json).id

$entitlement = [ordered]@{
    accessLevel         = @{ accountLicenseType = $ACESSO_DEVOPS }
    user                = [ordered]@{ origin = 'aad'; originId = $PRINCIPAL_ID; subjectKind = 'servicePrincipal' }
    projectEntitlements = @( [ordered]@{ group = @{ groupType = 'projectContributor' }; projectRef = @{ id = $PROJECT_ID } } )
}
$arqEnt = Join-Path $WORKDIR 'entitlement.json'
Grava $arqEnt ($entitlement | ConvertTo-Json -Depth 6)
$arqErro = Join-Path $WORKDIR 'erro-devops.txt'
$resp = & az rest --resource $DEVOPS_RESOURCE --method post `
    --url "https://vsaex.dev.azure.com/$DEVOPS_ORG/_apis/userentitlements?api-version=7.1" `
    --headers "Content-Type=application/json" --body ('@' + $arqEnt) -o json 2>$arqErro
$adicionou = $false
if ($LASTEXITCODE -eq 0 -and $resp) {
    try {
        $r = ($resp -join "`n") | ConvertFrom-Json
        if ($r.isSuccess -eq $true -or ($r.operationResult -and $r.operationResult.isSuccess -eq $true)) { $adicionou = $true }
    } catch { }
}
if ($adicionou) {
    Ok "Logic App adicionada ao projeto como Contributor (acesso $ACESSO_DEVOPS)"
} else {
    Aviso "não consegui adicionar a Logic App ao DevOps sozinho (pode já estar adicionada)."
    Write-Host "    Se os cards não forem criados, faça uma vez, no navegador:"
    Write-Host "      1. https://dev.azure.com/$DEVOPS_ORG/_settings/users  ->  Add users"
    Write-Host "      2. Em 'Users or service principals', procure por: $LA_NAME"
    Write-Host "      3. Nível de acesso: Stakeholder  |  Projeto: $DEVOPS_PROJECT  |  Grupo: Contributors"
    if ((Test-Path $arqErro) -and (Get-Item $arqErro).Length -gt 0) {
        $det = (Get-Content $arqErro -Raw); if ($det.Length -gt 300) { $det = $det.Substring(0, 300) }
        Write-Host ("    (detalhe técnico: " + ($det -replace "\s+", ' ') + ")")
    }
}

# ---------------------------------------------------------------------------
Passo "5/5 Rodando a Logic App uma vez"
& az rest --method post --url "https://management.azure.com$LA_ID/triggers/$TRIGGER_NAME/run?api-version=2016-06-01" -o none
Start-Sleep -Seconds 25
$RUN_ID = AzCli rest --method get --url ('https://management.azure.com' + $LA_ID + '/runs?api-version=2016-06-01&$top=1') --query 'value[0].name' -o tsv
$RUN_ID = "$RUN_ID".Trim()
$STATUS = AzCli rest --method get --url "https://management.azure.com$LA_ID/runs/${RUN_ID}?api-version=2016-06-01" --query 'properties.status' -o tsv
$STATUS = "$STATUS".Trim()
Write-Host "    Resultado de cada passo:"
$acoesJson = AzCli rest --method get --url "https://management.azure.com$LA_ID/runs/$RUN_ID/actions?api-version=2016-06-01" -o json
if ($acoesJson) {
    foreach ($a in (($acoesJson -join "`n") | ConvertFrom-Json).value) {
        $linha = "      $($a.name): $($a.properties.status)"
        if ($a.properties.error) { $linha += " - " + $(if ($a.properties.error.message) { $a.properties.error.message } else { $a.properties.error.code }) }
        Write-Host $linha
    }
}
Write-Host ""
if ($STATUS -eq 'Succeeded') {
    Write-Host "M2 no ar. A Logic App olha a pasta a cada 10 minutos e cria os cards no Backlog." -ForegroundColor Green
    Write-Host "Avise o Claude que terminou: ele manda um arquivo de teste e liga a varredura de 12h e 17h."
} else {
    Write-Host "Status da execução: $STATUS. Copie o resultado dos passos acima e mande para o Claude."
    Write-Host "Detalhe no portal: https://portal.azure.com/#@$TENANT_ID/resource$LA_ID/logicApp"
}

} catch {
    Write-Host ""
    Write-Host ("    erro: " + $_.Exception.Message) -ForegroundColor Red
    Write-Host "    Corrija o ponto acima e rode o script de novo (ele pode ser repetido sem problema)."
} finally {
    Remove-Item -Recurse -Force $WORKDIR -ErrorAction SilentlyContinue
    Write-Host ""
    Read-Host "Pressione Enter para fechar" | Out-Null
}
