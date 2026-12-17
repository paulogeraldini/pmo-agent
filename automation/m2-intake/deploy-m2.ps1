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
#   2. Cria o cofre de chaves (Key Vault), a conexão do SharePoint e a Logic App la-pmo-intake no RG-BI-CooperTec
#   3. Pede a autorização manual da conexão do SharePoint no portal, se ainda não estiver autorizada
#   4. Pede o seu PAT do Azure DevOps (sem mostrar na tela), testa e grava no cofre; se já estiver lá, pode manter
#   5. Roda a Logic App uma vez e mostra o resultado de cada passo
# Os cards são criados em nome do dono do PAT. O PAT fica só no cofre: nem o script nem o histórico da Logic App o mostram.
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
$LA_NAME         = 'la-pmo-intake'
$CONN_NAME       = 'sharepoint-pmo-intake'
$SEGREDO_PAT     = 'devops-pat'
$TRIGGER_NAME    = 'Recorrencia'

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
    },
    "$connections": {
      "type": "Object",
      "defaultValue": {}
    },
    "cofreNome": {
      "type": "String"
    },
    "segredoPat": {
      "type": "String",
      "defaultValue": "devops-pat"
    },
    "teamsChatId": {
      "type": "String"
    },
    "boardUrl": {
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
        "Ler_PAT": [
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
        "from": "@body('Arquivos')",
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
                              "Content-Type": "application/json-patch+json",
                              "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                            },
                            "body": "@items('Para_cada_item')?['patch']"
                          },
                          "runtimeConfiguration": {
                            "secureData": {
                              "properties": [
                                "inputs"
                              ]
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
                              "Content-Type": "application/json-patch+json",
                              "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                            },
                            "body": "@items('Para_cada_item')?['patchSemArea']"
                          },
                          "runtimeConfiguration": {
                            "secureData": {
                              "properties": [
                                "inputs"
                              ]
                            }
                          }
                        }
                      }
                    },
                    "Definir_resultado_nova": {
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
                    "Definir_erro_nova": {
                      "type": "SetVariable",
                      "runAfter": {
                        "Definir_resultado_nova": [
                          "Succeeded"
                        ]
                      },
                      "inputs": {
                        "name": "resultadoErro",
                        "value": "@{coalesce(actions('Criar_card_sem_area')?['outputs']?['body']?['message'], actions('Criar_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
                      }
                    },
                    "Concluir_nova": {
                      "type": "If",
                      "runAfter": {
                        "Definir_erro_nova": [
                          "Succeeded"
                        ]
                      },
                      "expression": {
                        "and": [
                          {
                            "equals": [
                              "@items('Para_cada_item')?['concluir']",
                              true
                            ]
                          },
                          {
                            "greater": [
                              "@variables('resultadoId')",
                              0
                            ]
                          }
                        ]
                      },
                      "actions": {
                        "Mudar_estado_nova": {
                          "type": "Http",
                          "runAfter": {},
                          "inputs": {
                            "method": "PATCH",
                            "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/_apis/wit/workitems/@{variables('resultadoId')}?api-version=7.0",
                            "headers": {
                              "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                              "Content-Type": "application/json-patch+json"
                            },
                            "body": [
                              {
                                "op": "add",
                                "path": "/fields/System.State",
                                "value": "Concluído"
                              }
                            ]
                          },
                          "runtimeConfiguration": {
                            "secureData": {
                              "properties": [
                                "inputs"
                              ]
                            }
                          }
                        },
                        "Comentar_nova_concluida": {
                          "type": "Http",
                          "runAfter": {
                            "Mudar_estado_nova": [
                              "Succeeded"
                            ]
                          },
                          "inputs": {
                            "method": "POST",
                            "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workItems/@{variables('resultadoId')}/comments?api-version=7.0-preview.4",
                            "headers": {
                              "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                              "Content-Type": "application/json"
                            },
                            "body": {
                              "text": "@items('Para_cada_item')?['comentario']"
                            }
                          },
                          "runtimeConfiguration": {
                            "secureData": {
                              "properties": [
                                "inputs"
                              ]
                            }
                          }
                        },
                        "Card_aviso_nova": {
                          "type": "Compose",
                          "runAfter": {
                            "Comentar_nova_concluida": [
                              "Succeeded",
                              "Failed"
                            ]
                          },
                          "inputs": {
                            "type": "AdaptiveCard",
                            "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
                            "version": "1.4",
                            "msteams": {
                              "width": "Full"
                            },
                            "body": [
                              {
                                "type": "TextBlock",
                                "text": "Registrado e já concluído pela varredura do Teams · #@{variables('resultadoId')}",
                                "size": "Small",
                                "isSubtle": true,
                                "wrap": true
                              },
                              {
                                "type": "TextBlock",
                                "text": "✅ @{items('Para_cada_item')?['titulo']}",
                                "size": "Medium",
                                "weight": "Bolder",
                                "wrap": true
                              },
                              {
                                "type": "FactSet",
                                "facts": [
                                  {
                                    "title": "Quem avisou",
                                    "value": "@{coalesce(items('Para_cada_item')?['quem'], '-')}"
                                  },
                                  {
                                    "title": "Mensagem",
                                    "value": "@{coalesce(items('Para_cada_item')?['motivo'], '-')}"
                                  }
                                ]
                              },
                              {
                                "type": "TextBlock",
                                "text": "Se não era isso, use Reabrir: o board abre o card para movê-lo.",
                                "isSubtle": true,
                                "wrap": true,
                                "size": "Small"
                              }
                            ],
                            "actions": [
                              {
                                "type": "Action.OpenUrl",
                                "title": "Reabrir",
                                "url": "@{concat(parameters('boardUrl'), if(contains(parameters('boardUrl'), '?'), '&', '?'), 'card=', variables('resultadoId'))}"
                              },
                              {
                                "type": "Action.OpenUrl",
                                "title": "Abrir no DevOps",
                                "url": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_workitems/edit/@{variables('resultadoId')}"
                              }
                            ]
                          }
                        },
                        "Avisar_nova": {
                          "type": "ApiConnection",
                          "runAfter": {
                            "Card_aviso_nova": [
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
                              "messageBody": "@{string(outputs('Card_aviso_nova'))}"
                            }
                          }
                        }
                      },
                      "else": {
                        "actions": {}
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
                          "Content-Type": "application/json",
                          "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                        },
                        "body": {
                          "text": "@items('Para_cada_item')?['comentario']"
                        }
                      },
                      "runtimeConfiguration": {
                        "secureData": {
                          "properties": [
                            "inputs"
                          ]
                        }
                      }
                    },
                    "Definir_resultado_comentario": {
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
                    "Definir_erro_comentario": {
                      "type": "SetVariable",
                      "runAfter": {
                        "Definir_resultado_comentario": [
                          "Succeeded"
                        ]
                      },
                      "inputs": {
                        "name": "resultadoErro",
                        "value": "@{coalesce(actions('Comentar_no_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
                      }
                    }
                  }
                },
                "Conclusao": {
                  "case": "conclusao",
                  "actions": {
                    "Ler_card": {
                      "type": "Http",
                      "runAfter": {},
                      "inputs": {
                        "method": "GET",
                        "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/_apis/wit/workitems/@{items('Para_cada_item')?['cardId']}?fields=System.WorkItemType,System.State,System.Title&api-version=7.0",
                        "headers": {
                          "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                        }
                      },
                      "runtimeConfiguration": {
                        "secureData": {
                          "properties": [
                            "inputs"
                          ]
                        }
                      }
                    },
                    "Ja_fechado": {
                      "type": "If",
                      "runAfter": {
                        "Ler_card": [
                          "Succeeded"
                        ]
                      },
                      "expression": {
                        "and": [
                          {
                            "contains": [
                              "@createArray('Done','Concluído','Closed','Removed','Resolved','Completed')",
                              "@body('Ler_card')?['fields']?['System.State']"
                            ]
                          }
                        ]
                      },
                      "actions": {
                        "Definir_resultado_ja_fechado": {
                          "type": "SetVariable",
                          "runAfter": {},
                          "inputs": {
                            "name": "resultadoId",
                            "value": "@int(items('Para_cada_item')?['cardId'])"
                          }
                        }
                      },
                      "else": {
                        "actions": {
                          "Mudar_estado": {
                            "type": "Http",
                            "runAfter": {},
                            "inputs": {
                              "method": "PATCH",
                              "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/_apis/wit/workitems/@{items('Para_cada_item')?['cardId']}?api-version=7.0",
                              "headers": {
                                "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                                "Content-Type": "application/json-patch+json"
                              },
                              "body": [
                                {
                                  "op": "add",
                                  "path": "/fields/System.State",
                                  "value": "@{if(contains(toLower(body('Ler_card')?['fields']?['System.WorkItemType']), 'task'), 'Done', 'Concluído')}"
                                }
                              ]
                            },
                            "runtimeConfiguration": {
                              "secureData": {
                                "properties": [
                                  "inputs"
                                ]
                              }
                            }
                          },
                          "Comentar_conclusao": {
                            "type": "Http",
                            "runAfter": {
                              "Mudar_estado": [
                                "Succeeded"
                              ]
                            },
                            "inputs": {
                              "method": "POST",
                              "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workItems/@{items('Para_cada_item')?['cardId']}/comments?api-version=7.0-preview.4",
                              "headers": {
                                "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                                "Content-Type": "application/json"
                              },
                              "body": {
                                "text": "@items('Para_cada_item')?['comentario']"
                              }
                            },
                            "runtimeConfiguration": {
                              "secureData": {
                                "properties": [
                                  "inputs"
                                ]
                              }
                            }
                          },
                          "Card_aviso_conclusao": {
                            "type": "Compose",
                            "runAfter": {
                              "Comentar_conclusao": [
                                "Succeeded",
                                "Failed"
                              ]
                            },
                            "inputs": {
                              "type": "AdaptiveCard",
                              "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
                              "version": "1.4",
                              "msteams": {
                                "width": "Full"
                              },
                              "body": [
                                {
                                  "type": "TextBlock",
                                  "text": "Concluído automaticamente pela varredura do Teams · #@{items('Para_cada_item')?['cardId']}",
                                  "size": "Small",
                                  "isSubtle": true,
                                  "wrap": true
                                },
                                {
                                  "type": "TextBlock",
                                  "text": "✅ @{body('Ler_card')?['fields']?['System.Title']}",
                                  "size": "Medium",
                                  "weight": "Bolder",
                                  "wrap": true
                                },
                                {
                                  "type": "FactSet",
                                  "facts": [
                                    {
                                      "title": "Quem avisou",
                                      "value": "@{coalesce(items('Para_cada_item')?['quem'], '-')}"
                                    },
                                    {
                                      "title": "Mensagem",
                                      "value": "@{coalesce(items('Para_cada_item')?['motivo'], '-')}"
                                    }
                                  ]
                                },
                                {
                                  "type": "TextBlock",
                                  "text": "Se não era isso, use Reabrir: o board abre o card para movê-lo.",
                                  "isSubtle": true,
                                  "wrap": true,
                                  "size": "Small"
                                }
                              ],
                              "actions": [
                                {
                                  "type": "Action.OpenUrl",
                                  "title": "Reabrir",
                                  "url": "@{concat(parameters('boardUrl'), if(contains(parameters('boardUrl'), '?'), '&', '?'), 'card=', items('Para_cada_item')?['cardId'])}"
                                },
                                {
                                  "type": "Action.OpenUrl",
                                  "title": "Abrir no DevOps",
                                  "url": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_workitems/edit/@{items('Para_cada_item')?['cardId']}"
                                }
                              ]
                            }
                          },
                          "Avisar_conclusao": {
                            "type": "ApiConnection",
                            "runAfter": {
                              "Card_aviso_conclusao": [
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
                                "messageBody": "@{string(outputs('Card_aviso_conclusao'))}"
                              }
                            }
                          },
                          "Definir_resultado_conclusao": {
                            "type": "SetVariable",
                            "runAfter": {
                              "Mudar_estado": [
                                "Succeeded"
                              ]
                            },
                            "inputs": {
                              "name": "resultadoId",
                              "value": "@int(items('Para_cada_item')?['cardId'])"
                            }
                          }
                        }
                      }
                    },
                    "Definir_erro_conclusao": {
                      "type": "SetVariable",
                      "runAfter": {
                        "Ja_fechado": [
                          "Succeeded",
                          "Failed",
                          "Skipped",
                          "TimedOut"
                        ]
                      },
                      "inputs": {
                        "name": "resultadoErro",
                        "value": "@{coalesce(actions('Mudar_estado')?['outputs']?['body']?['message'], actions('Ler_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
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
    },
    "Ler_PAT": {
      "type": "Http",
      "runAfter": {
        "Variavel_falhas": [
          "Succeeded"
        ]
      },
      "inputs": {
        "method": "GET",
        "uri": "https://@{parameters('cofreNome')}.vault.azure.net/secrets/@{parameters('segredoPat')}?api-version=7.4",
        "authentication": {
          "type": "ManagedServiceIdentity",
          "audience": "https://vault.azure.net"
        }
      },
      "runtimeConfiguration": {
        "secureData": {
          "properties": [
            "outputs"
          ]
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
      "templateHash": "18101443538493756885"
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
    "apiBase": {
      "type": "string",
      "defaultValue": "https://pmodados.coopertec.com.br/",
      "metadata": {
        "description": "Endereço do board, com a barra final (a API fica em /api/intake)."
      }
    },
    "intakeKey": {
      "type": "securestring",
      "metadata": {
        "description": "Chave compartilhada com a API (configuração INTAKE_KEY do Static Web Apps)."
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
    "siteSharePoint": {
      "type": "string",
      "defaultValue": "https://coopercard1.sharepoint.com/sites/CooperTec-DadoseBI",
      "metadata": {
        "description": "Site do SharePoint da equipe de Dados e BI."
      }
    },
    "pastaIntakeId": {
      "type": "string",
      "defaultValue": "%252fShared Documents%252fPMO%252fintake",
      "metadata": {
        "description": "Pasta do site onde o Claude grava um JSON por varredura, no formato de identificador do conector (barras duplamente codificadas)."
      }
    },
    "janelaMinutos": {
      "type": "int",
      "defaultValue": 180,
      "metadata": {
        "description": "Só arquivos criados nesta janela são lidos a cada rodada; a API ignora o que já virou card."
      }
    },
    "teamsChatId": {
      "type": "string",
      "defaultValue": "19:d883c8fb3a294a4c9d2b4165a5cffaaa@thread.v2",
      "metadata": {
        "description": "Grupo do Teams onde a conclusão automática (M4) é avisada."
      }
    },
    "boardUrl": {
      "type": "string",
      "defaultValue": "https://pmodados.coopertec.com.br/",
      "metadata": {
        "description": "Endereço do board (botão Reabrir do aviso de conclusão)."
      }
    },
    "teamsConnectionName": {
      "type": "string",
      "defaultValue": "teams-pmo-notify",
      "metadata": {
        "description": "Conexão do Teams já autorizada pela M1 (reaproveitada, sem nova autorização)."
      }
    },
    "logicAppName": {
      "type": "string",
      "defaultValue": "la-pmo-intake"
    },
    "connectionName": {
      "type": "string",
      "defaultValue": "sharepoint-pmo-intake"
    },
    "instaladorPrincipalId": {
      "type": "string",
      "metadata": {
        "description": "Object id de quem instala (recebe permissão de gravar o PAT no cofre)."
      }
    },
    "segredoPat": {
      "type": "string",
      "defaultValue": "devops-pat",
      "metadata": {
        "description": "Nome do segredo com o PAT do Azure DevOps."
      }
    }
  },
  "variables": {
    "$fxv#0": {
      "$schema": "https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#",
      "contentVersion": "1.0.0.0",
      "parameters": {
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
        },
        "$connections": {
          "type": "Object",
          "defaultValue": {}
        },
        "cofreNome": {
          "type": "String"
        },
        "segredoPat": {
          "type": "String",
          "defaultValue": "devops-pat"
        },
        "teamsChatId": {
          "type": "String"
        },
        "boardUrl": {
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
            "Ler_PAT": [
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
            "from": "@body('Arquivos')",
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
                                  "Content-Type": "application/json-patch+json",
                                  "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                                },
                                "body": "@items('Para_cada_item')?['patch']"
                              },
                              "runtimeConfiguration": {
                                "secureData": {
                                  "properties": [
                                    "inputs"
                                  ]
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
                                  "Content-Type": "application/json-patch+json",
                                  "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                                },
                                "body": "@items('Para_cada_item')?['patchSemArea']"
                              },
                              "runtimeConfiguration": {
                                "secureData": {
                                  "properties": [
                                    "inputs"
                                  ]
                                }
                              }
                            }
                          }
                        },
                        "Definir_resultado_nova": {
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
                        "Definir_erro_nova": {
                          "type": "SetVariable",
                          "runAfter": {
                            "Definir_resultado_nova": [
                              "Succeeded"
                            ]
                          },
                          "inputs": {
                            "name": "resultadoErro",
                            "value": "@{coalesce(actions('Criar_card_sem_area')?['outputs']?['body']?['message'], actions('Criar_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
                          }
                        },
                        "Concluir_nova": {
                          "type": "If",
                          "runAfter": {
                            "Definir_erro_nova": [
                              "Succeeded"
                            ]
                          },
                          "expression": {
                            "and": [
                              {
                                "equals": [
                                  "@items('Para_cada_item')?['concluir']",
                                  true
                                ]
                              },
                              {
                                "greater": [
                                  "@variables('resultadoId')",
                                  0
                                ]
                              }
                            ]
                          },
                          "actions": {
                            "Mudar_estado_nova": {
                              "type": "Http",
                              "runAfter": {},
                              "inputs": {
                                "method": "PATCH",
                                "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/_apis/wit/workitems/@{variables('resultadoId')}?api-version=7.0",
                                "headers": {
                                  "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                                  "Content-Type": "application/json-patch+json"
                                },
                                "body": [
                                  {
                                    "op": "add",
                                    "path": "/fields/System.State",
                                    "value": "Concluído"
                                  }
                                ]
                              },
                              "runtimeConfiguration": {
                                "secureData": {
                                  "properties": [
                                    "inputs"
                                  ]
                                }
                              }
                            },
                            "Comentar_nova_concluida": {
                              "type": "Http",
                              "runAfter": {
                                "Mudar_estado_nova": [
                                  "Succeeded"
                                ]
                              },
                              "inputs": {
                                "method": "POST",
                                "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workItems/@{variables('resultadoId')}/comments?api-version=7.0-preview.4",
                                "headers": {
                                  "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                                  "Content-Type": "application/json"
                                },
                                "body": {
                                  "text": "@items('Para_cada_item')?['comentario']"
                                }
                              },
                              "runtimeConfiguration": {
                                "secureData": {
                                  "properties": [
                                    "inputs"
                                  ]
                                }
                              }
                            },
                            "Card_aviso_nova": {
                              "type": "Compose",
                              "runAfter": {
                                "Comentar_nova_concluida": [
                                  "Succeeded",
                                  "Failed"
                                ]
                              },
                              "inputs": {
                                "type": "AdaptiveCard",
                                "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
                                "version": "1.4",
                                "msteams": {
                                  "width": "Full"
                                },
                                "body": [
                                  {
                                    "type": "TextBlock",
                                    "text": "Registrado e já concluído pela varredura do Teams · #@{variables('resultadoId')}",
                                    "size": "Small",
                                    "isSubtle": true,
                                    "wrap": true
                                  },
                                  {
                                    "type": "TextBlock",
                                    "text": "✅ @{items('Para_cada_item')?['titulo']}",
                                    "size": "Medium",
                                    "weight": "Bolder",
                                    "wrap": true
                                  },
                                  {
                                    "type": "FactSet",
                                    "facts": [
                                      {
                                        "title": "Quem avisou",
                                        "value": "@{coalesce(items('Para_cada_item')?['quem'], '-')}"
                                      },
                                      {
                                        "title": "Mensagem",
                                        "value": "@{coalesce(items('Para_cada_item')?['motivo'], '-')}"
                                      }
                                    ]
                                  },
                                  {
                                    "type": "TextBlock",
                                    "text": "Se não era isso, use Reabrir: o board abre o card para movê-lo.",
                                    "isSubtle": true,
                                    "wrap": true,
                                    "size": "Small"
                                  }
                                ],
                                "actions": [
                                  {
                                    "type": "Action.OpenUrl",
                                    "title": "Reabrir",
                                    "url": "@{concat(parameters('boardUrl'), if(contains(parameters('boardUrl'), '?'), '&', '?'), 'card=', variables('resultadoId'))}"
                                  },
                                  {
                                    "type": "Action.OpenUrl",
                                    "title": "Abrir no DevOps",
                                    "url": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_workitems/edit/@{variables('resultadoId')}"
                                  }
                                ]
                              }
                            },
                            "Avisar_nova": {
                              "type": "ApiConnection",
                              "runAfter": {
                                "Card_aviso_nova": [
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
                                  "messageBody": "@{string(outputs('Card_aviso_nova'))}"
                                }
                              }
                            }
                          },
                          "else": {
                            "actions": {}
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
                              "Content-Type": "application/json",
                              "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                            },
                            "body": {
                              "text": "@items('Para_cada_item')?['comentario']"
                            }
                          },
                          "runtimeConfiguration": {
                            "secureData": {
                              "properties": [
                                "inputs"
                              ]
                            }
                          }
                        },
                        "Definir_resultado_comentario": {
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
                        "Definir_erro_comentario": {
                          "type": "SetVariable",
                          "runAfter": {
                            "Definir_resultado_comentario": [
                              "Succeeded"
                            ]
                          },
                          "inputs": {
                            "name": "resultadoErro",
                            "value": "@{coalesce(actions('Comentar_no_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
                          }
                        }
                      }
                    },
                    "Conclusao": {
                      "case": "conclusao",
                      "actions": {
                        "Ler_card": {
                          "type": "Http",
                          "runAfter": {},
                          "inputs": {
                            "method": "GET",
                            "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/_apis/wit/workitems/@{items('Para_cada_item')?['cardId']}?fields=System.WorkItemType,System.State,System.Title&api-version=7.0",
                            "headers": {
                              "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}"
                            }
                          },
                          "runtimeConfiguration": {
                            "secureData": {
                              "properties": [
                                "inputs"
                              ]
                            }
                          }
                        },
                        "Ja_fechado": {
                          "type": "If",
                          "runAfter": {
                            "Ler_card": [
                              "Succeeded"
                            ]
                          },
                          "expression": {
                            "and": [
                              {
                                "contains": [
                                  "@createArray('Done','Concluído','Closed','Removed','Resolved','Completed')",
                                  "@body('Ler_card')?['fields']?['System.State']"
                                ]
                              }
                            ]
                          },
                          "actions": {
                            "Definir_resultado_ja_fechado": {
                              "type": "SetVariable",
                              "runAfter": {},
                              "inputs": {
                                "name": "resultadoId",
                                "value": "@int(items('Para_cada_item')?['cardId'])"
                              }
                            }
                          },
                          "else": {
                            "actions": {
                              "Mudar_estado": {
                                "type": "Http",
                                "runAfter": {},
                                "inputs": {
                                  "method": "PATCH",
                                  "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/_apis/wit/workitems/@{items('Para_cada_item')?['cardId']}?api-version=7.0",
                                  "headers": {
                                    "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                                    "Content-Type": "application/json-patch+json"
                                  },
                                  "body": [
                                    {
                                      "op": "add",
                                      "path": "/fields/System.State",
                                      "value": "@{if(contains(toLower(body('Ler_card')?['fields']?['System.WorkItemType']), 'task'), 'Done', 'Concluído')}"
                                    }
                                  ]
                                },
                                "runtimeConfiguration": {
                                  "secureData": {
                                    "properties": [
                                      "inputs"
                                    ]
                                  }
                                }
                              },
                              "Comentar_conclusao": {
                                "type": "Http",
                                "runAfter": {
                                  "Mudar_estado": [
                                    "Succeeded"
                                  ]
                                },
                                "inputs": {
                                  "method": "POST",
                                  "uri": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workItems/@{items('Para_cada_item')?['cardId']}/comments?api-version=7.0-preview.4",
                                  "headers": {
                                    "Authorization": "@{concat('Basic ', base64(concat(':', body('Ler_PAT')?['value'])))}",
                                    "Content-Type": "application/json"
                                  },
                                  "body": {
                                    "text": "@items('Para_cada_item')?['comentario']"
                                  }
                                },
                                "runtimeConfiguration": {
                                  "secureData": {
                                    "properties": [
                                      "inputs"
                                    ]
                                  }
                                }
                              },
                              "Card_aviso_conclusao": {
                                "type": "Compose",
                                "runAfter": {
                                  "Comentar_conclusao": [
                                    "Succeeded",
                                    "Failed"
                                  ]
                                },
                                "inputs": {
                                  "type": "AdaptiveCard",
                                  "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
                                  "version": "1.4",
                                  "msteams": {
                                    "width": "Full"
                                  },
                                  "body": [
                                    {
                                      "type": "TextBlock",
                                      "text": "Concluído automaticamente pela varredura do Teams · #@{items('Para_cada_item')?['cardId']}",
                                      "size": "Small",
                                      "isSubtle": true,
                                      "wrap": true
                                    },
                                    {
                                      "type": "TextBlock",
                                      "text": "✅ @{body('Ler_card')?['fields']?['System.Title']}",
                                      "size": "Medium",
                                      "weight": "Bolder",
                                      "wrap": true
                                    },
                                    {
                                      "type": "FactSet",
                                      "facts": [
                                        {
                                          "title": "Quem avisou",
                                          "value": "@{coalesce(items('Para_cada_item')?['quem'], '-')}"
                                        },
                                        {
                                          "title": "Mensagem",
                                          "value": "@{coalesce(items('Para_cada_item')?['motivo'], '-')}"
                                        }
                                      ]
                                    },
                                    {
                                      "type": "TextBlock",
                                      "text": "Se não era isso, use Reabrir: o board abre o card para movê-lo.",
                                      "isSubtle": true,
                                      "wrap": true,
                                      "size": "Small"
                                    }
                                  ],
                                  "actions": [
                                    {
                                      "type": "Action.OpenUrl",
                                      "title": "Reabrir",
                                      "url": "@{concat(parameters('boardUrl'), if(contains(parameters('boardUrl'), '?'), '&', '?'), 'card=', items('Para_cada_item')?['cardId'])}"
                                    },
                                    {
                                      "type": "Action.OpenUrl",
                                      "title": "Abrir no DevOps",
                                      "url": "https://dev.azure.com/@{parameters('devopsOrg')}/@{encodeUriComponent(parameters('devopsProject'))}/_workitems/edit/@{items('Para_cada_item')?['cardId']}"
                                    }
                                  ]
                                }
                              },
                              "Avisar_conclusao": {
                                "type": "ApiConnection",
                                "runAfter": {
                                  "Card_aviso_conclusao": [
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
                                    "messageBody": "@{string(outputs('Card_aviso_conclusao'))}"
                                  }
                                }
                              },
                              "Definir_resultado_conclusao": {
                                "type": "SetVariable",
                                "runAfter": {
                                  "Mudar_estado": [
                                    "Succeeded"
                                  ]
                                },
                                "inputs": {
                                  "name": "resultadoId",
                                  "value": "@int(items('Para_cada_item')?['cardId'])"
                                }
                              }
                            }
                          }
                        },
                        "Definir_erro_conclusao": {
                          "type": "SetVariable",
                          "runAfter": {
                            "Ja_fechado": [
                              "Succeeded",
                              "Failed",
                              "Skipped",
                              "TimedOut"
                            ]
                          },
                          "inputs": {
                            "name": "resultadoErro",
                            "value": "@{coalesce(actions('Mudar_estado')?['outputs']?['body']?['message'], actions('Ler_card')?['outputs']?['body']?['message'], 'sem resposta do DevOps')}"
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
        },
        "Ler_PAT": {
          "type": "Http",
          "runAfter": {
            "Variavel_falhas": [
              "Succeeded"
            ]
          },
          "inputs": {
            "method": "GET",
            "uri": "https://@{parameters('cofreNome')}.vault.azure.net/secrets/@{parameters('segredoPat')}?api-version=7.4",
            "authentication": {
              "type": "ManagedServiceIdentity",
              "audience": "https://vault.azure.net"
            }
          },
          "runtimeConfiguration": {
            "secureData": {
              "properties": [
                "outputs"
              ]
            }
          }
        }
      },
      "outputs": {}
    },
    "cofreNome": "[format('kv-pmo-{0}', take(uniqueString(resourceGroup().id), 10))]",
    "papelLeitorSegredos": "4633458b-17de-408a-b874-0445c86b69e6",
    "papelGestorSegredos": "b86a8fe4-44ce-4948-aee5-eccb2c155cd7",
    "tags": {
      "sistema": "pmo-agent",
      "item": "M2",
      "gerenciadoPor": "automation/m2-intake"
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
        "displayName": "SharePoint - entrada da varredura do Teams (PMO)",
        "api": {
          "id": "[subscriptionResourceId('Microsoft.Web/locations/managedApis', parameters('location'), 'sharepointonline')]"
        }
      }
    },
    {
      "type": "Microsoft.KeyVault/vaults",
      "apiVersion": "2023-07-01",
      "name": "[variables('cofreNome')]",
      "location": "[parameters('location')]",
      "tags": "[variables('tags')]",
      "properties": {
        "tenantId": "[subscription().tenantId]",
        "sku": {
          "family": "A",
          "name": "standard"
        },
        "enableRbacAuthorization": true,
        "enableSoftDelete": true,
        "softDeleteRetentionInDays": 90
      }
    },
    {
      "type": "Microsoft.Logic/workflows",
      "apiVersion": "2019-05-01",
      "name": "[parameters('logicAppName')]",
      "location": "[parameters('location')]",
      "tags": "[variables('tags')]",
      "identity": {
        "type": "SystemAssigned"
      },
      "properties": {
        "state": "Enabled",
        "definition": "[variables('$fxv#0')]",
        "parameters": {
          "$connections": {
            "value": {
              "sharepointonline": {
                "connectionId": "[resourceId('Microsoft.Web/connections', parameters('connectionName'))]",
                "connectionName": "[parameters('connectionName')]",
                "id": "[reference(resourceId('Microsoft.Web/connections', parameters('connectionName')), '2016-06-01').api.id]"
              },
              "teams": {
                "connectionId": "[resourceId('Microsoft.Web/connections', parameters('teamsConnectionName'))]",
                "connectionName": "[parameters('teamsConnectionName')]",
                "id": "[subscriptionResourceId('Microsoft.Web/locations/managedApis', parameters('location'), 'teams')]"
              }
            }
          },
          "apiBase": {
            "value": "[parameters('apiBase')]"
          },
          "intakeKey": {
            "value": "[parameters('intakeKey')]"
          },
          "devopsOrg": {
            "value": "[parameters('devopsOrg')]"
          },
          "devopsProject": {
            "value": "[parameters('devopsProject')]"
          },
          "siteSharePoint": {
            "value": "[parameters('siteSharePoint')]"
          },
          "pastaIntakeId": {
            "value": "[parameters('pastaIntakeId')]"
          },
          "cofreNome": {
            "value": "[variables('cofreNome')]"
          },
          "segredoPat": {
            "value": "[parameters('segredoPat')]"
          },
          "teamsChatId": {
            "value": "[parameters('teamsChatId')]"
          },
          "boardUrl": {
            "value": "[parameters('boardUrl')]"
          },
          "janelaMinutos": {
            "value": "[parameters('janelaMinutos')]"
          }
        }
      },
      "dependsOn": [
        "[resourceId('Microsoft.Web/connections', parameters('connectionName'))]"
      ]
    },
    {
      "type": "Microsoft.Authorization/roleAssignments",
      "apiVersion": "2022-04-01",
      "scope": "[resourceId('Microsoft.KeyVault/vaults', variables('cofreNome'))]",
      "name": "[guid(resourceId('Microsoft.KeyVault/vaults', variables('cofreNome')), resourceId('Microsoft.Logic/workflows', parameters('logicAppName')), variables('papelLeitorSegredos'))]",
      "properties": {
        "roleDefinitionId": "[subscriptionResourceId('Microsoft.Authorization/roleDefinitions', variables('papelLeitorSegredos'))]",
        "principalId": "[reference(resourceId('Microsoft.Logic/workflows', parameters('logicAppName')), '2019-05-01', 'full').identity.principalId]",
        "principalType": "ServicePrincipal"
      },
      "dependsOn": [
        "[resourceId('Microsoft.KeyVault/vaults', variables('cofreNome'))]",
        "[resourceId('Microsoft.Logic/workflows', parameters('logicAppName'))]"
      ]
    },
    {
      "type": "Microsoft.Authorization/roleAssignments",
      "apiVersion": "2022-04-01",
      "scope": "[resourceId('Microsoft.KeyVault/vaults', variables('cofreNome'))]",
      "name": "[guid(resourceId('Microsoft.KeyVault/vaults', variables('cofreNome')), parameters('instaladorPrincipalId'), variables('papelGestorSegredos'))]",
      "properties": {
        "roleDefinitionId": "[subscriptionResourceId('Microsoft.Authorization/roleDefinitions', variables('papelGestorSegredos'))]",
        "principalId": "[parameters('instaladorPrincipalId')]",
        "principalType": "User"
      },
      "dependsOn": [
        "[resourceId('Microsoft.KeyVault/vaults', variables('cofreNome'))]"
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
    },
    "cofreNome": {
      "type": "string",
      "value": "[variables('cofreNome')]"
    },
    "principalId": {
      "type": "string",
      "value": "[reference(resourceId('Microsoft.Logic/workflows', parameters('logicAppName')), '2019-05-01', 'full').identity.principalId]"
    }
  }
}
'@

# ---------------------------------------------------------------------------
Passo "1/5 Conferindo login, resource group e a chave da API"
$SUB_NAME = AzCli account show --query name -o tsv
if (-not $SUB_NAME) { Falha "faça 'az login' primeiro (e 'az account set --subscription ...')" }
$TENANT_ID = AzCli account show --query tenantId -o tsv
Write-Host "    conta: $(AzCli account show --query user.name -o tsv) | assinatura: $SUB_NAME"
# Mostra a mensagem real do Azure quando uma verificação falha (antes ela ficava escondida)
$arqErro1 = Join-Path $WORKDIR 'erro-passo1.txt'
& az group show -n $RG -o none 2>$arqErro1
if ($LASTEXITCODE -ne 0) { Falha ("resource group $RG não encontrado na assinatura $SUB_NAME. Azure: " + ((Get-Content $arqErro1 -Raw) -replace "\s+", ' ')) }
& az staticwebapp show -n $SWA_NAME -g $RG -o none 2>$arqErro1
if ($LASTEXITCODE -ne 0) { Falha ("não consegui ler o Static Web Apps $SWA_NAME em $RG. Azure: " + ((Get-Content $arqErro1 -Raw) -replace "\s+", ' ')) }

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
$CONTA = AzCli account show --query user.name -o tsv
$INSTALADOR_ID = AzCli ad signed-in-user show --query id -o tsv
if (-not $INSTALADOR_ID) { Falha "não consegui ler o seu id no Entra ('az ad signed-in-user show'); rode 'az login' de novo" }
$INSTALADOR_ID = "$INSTALADOR_ID".Trim()
Ok "conta do az login: $CONTA | assinatura: $SUB_NAME | resource group: $RG"

# ---------------------------------------------------------------------------
Passo "2/5 Criando o cofre de chaves, a conexão do SharePoint e a Logic App $LA_NAME"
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
        instaladorPrincipalId = @{ value = $INSTALADOR_ID }
        segredoPat      = @{ value = $SEGREDO_PAT }
    }
}
$arqParametros = Join-Path $WORKDIR 'parametros.json'
Grava $arqParametros ($parametros | ConvertTo-Json -Depth 6)

$nomeDeploy = "pmo-m2-intake-" + (Get-Date -Format 'yyyyMMddHHmmss')
$saidaJson = & az deployment group create --resource-group $RG --name $nomeDeploy `
    --template-file (Join-Path $WORKDIR 'main.json') --parameters ('@' + $arqParametros) `
    --query properties.outputs -o json
if ($LASTEXITCODE -ne 0) { Falha "a criação dos recursos falhou (mensagem do Azure acima)" }
$saida = ($saidaJson -join "`n") | ConvertFrom-Json
$LA_ID        = $saida.logicAppId.value
$CONN_ID = $saida.connectionId.value
$COFRE   = $saida.cofreNome.value
Ok "Logic App, conexão e cofre $COFRE criados"

# ---------------------------------------------------------------------------
Passo "3/5 Autorizando a conexão do SharePoint (passo manual, só na primeira vez)"
function StatusConexao($id) {
    $s = AzCli resource show --ids $id --query 'properties.overallStatus' -o tsv
    if ($s) { "$s".Trim() } else { 'Desconhecido' }
}
if ((StatusConexao $CONN_ID) -ne 'Connected') {
    Write-Host "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec (que tenha acesso ao site CooperTec-DadoseBI) e depois em 'Salvar':"
    Write-Host ""
    Write-Host "    https://portal.azure.com/#@$TENANT_ID/resource$CONN_ID/edit"
    Write-Host ""
    while ((StatusConexao $CONN_ID) -ne 'Connected') {
        Read-Host "    Pressione Enter depois de salvar a autorização" | Out-Null
        if ((StatusConexao $CONN_ID) -ne 'Connected') { Write-Host "    Ainda não aparece como conectada. Confira se clicou em Salvar." }
    }
}
Ok "conexão do SharePoint autorizada"

# ---------------------------------------------------------------------------
Passo "4/5 Guardando o seu PAT do Azure DevOps no cofre $COFRE"
$jaTem = AzCli keyvault secret show --vault-name $COFRE -n $SEGREDO_PAT --query id -o tsv
$gravar = $true
if ($jaTem) {
    $r = Read-Host "    Já existe um PAT no cofre. Enter para manter, ou digite T para trocar"
    if ("$r".Trim().ToUpper() -ne 'T') { $gravar = $false; Ok "PAT mantido" }
}
if ($gravar) {
    Write-Host "    Cole o PAT (ele não aparece na tela). Permissão necessária: Work Items - Read & write."
    $patSeguro = Read-Host "    PAT" -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($patSeguro)
    try { $pat = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr).Trim() } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    if (-not $pat) { Falha "PAT vazio" }

    # Testa o PAT no DevOps antes de gravar (mesma chamada que a Logic App vai fazer, só de leitura)
    $basic = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat"))
    try {
        $proj = Invoke-RestMethod -Method Get -Uri "https://dev.azure.com/$DEVOPS_ORG/_apis/projects?api-version=7.1" -Headers @{ Authorization = $basic } -ErrorAction Stop
    } catch { Falha "o DevOps recusou o PAT (confira se não venceu e se é da organização $DEVOPS_ORG)" }
    if (-not ($proj.value | Where-Object { $_.name -eq $DEVOPS_PROJECT })) { Falha "o PAT funciona, mas não enxerga o projeto $DEVOPS_PROJECT" }
    Ok "PAT aceito pelo DevOps"

    $arqPat = Join-Path $WORKDIR 'pat.txt'
    [IO.File]::WriteAllText($arqPat, $pat, (New-Object Text.UTF8Encoding($false)))
    Remove-Variable pat, basic -ErrorAction SilentlyContinue
    # A permissão de gravar no cofre pode levar um ou dois minutos para valer
    $gravou = $false
    for ($i = 1; $i -le 12 -and -not $gravou; $i++) {
        & az keyvault secret set --vault-name $COFRE -n $SEGREDO_PAT --file $arqPat --encoding utf-8 --content-type 'PAT Azure DevOps (M2)' -o none 2>$null
        if ($LASTEXITCODE -eq 0) { $gravou = $true } else { Write-Host "    aguardando a permissão no cofre valer ($i/12)..."; Start-Sleep -Seconds 15 }
    }
    Remove-Item -Force $arqPat -ErrorAction SilentlyContinue
    if (-not $gravou) { Falha "não consegui gravar o PAT no cofre $COFRE (rode o script de novo em alguns minutos)" }
    Ok "PAT gravado no cofre (não aparece no histórico da Logic App)"
}

# ---------------------------------------------------------------------------
Passo "5/5 Rodando a Logic App uma vez"
& az rest --method post --url "https://management.azure.com$LA_ID/triggers/$TRIGGER_NAME/run?api-version=2016-06-01" -o none
Start-Sleep -Seconds 40
# sem '&$top=1' na URL (o cmd do Windows trata '&' como separador); a lista já vem da mais recente para a mais antiga
$RUN_ID = AzCli rest --method get --url "https://management.azure.com$LA_ID/runs?api-version=2016-06-01" --query 'value[0].name' -o tsv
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
