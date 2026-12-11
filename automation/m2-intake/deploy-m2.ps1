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
#   2. Cria as conexões do SharePoint e do Azure DevOps e a Logic App la-pmo-intake no RG-BI-CooperTec
#   3. Pede a autorização manual de cada conexão no portal, só das que ainda não estão autorizadas (o script espera)
#   4. Roda a Logic App uma vez e mostra o resultado de cada passo
# Os cards são criados em nome da conta que autorizar a conexão do Azure DevOps.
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
$DEVOPS_CONN     = 'devops-pmo-intake'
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
                          "type": "ApiConnection",
                          "runAfter": {},
                          "inputs": {
                            "host": {
                              "connection": {
                                "name": "@parameters('$connections')['visualstudioteamservices']['connectionId']"
                              }
                            },
                            "method": "post",
                            "path": "/httprequest",
                            "queries": {
                              "account": "@parameters('devopsOrg')"
                            },
                            "body": {
                              "Method": "POST",
                              "Uri": "@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workitems/$Product%20Backlog%20Item?api-version=7.0",
                              "Headers": {
                                "Content-Type": "application/json-patch+json"
                              },
                              "Body": "@{string(items('Para_cada_item')?['patch'])}"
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
                          "type": "ApiConnection",
                          "runAfter": {},
                          "inputs": {
                            "host": {
                              "connection": {
                                "name": "@parameters('$connections')['visualstudioteamservices']['connectionId']"
                              }
                            },
                            "method": "post",
                            "path": "/httprequest",
                            "queries": {
                              "account": "@parameters('devopsOrg')"
                            },
                            "body": {
                              "Method": "POST",
                              "Uri": "@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workitems/$Product%20Backlog%20Item?api-version=7.0",
                              "Headers": {
                                "Content-Type": "application/json-patch+json"
                              },
                              "Body": "@{string(items('Para_cada_item')?['patchSemArea'])}"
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
                    }
                  }
                },
                "Comentario": {
                  "case": "comentario",
                  "actions": {
                    "Comentar_no_card": {
                      "type": "ApiConnection",
                      "runAfter": {},
                      "inputs": {
                        "host": {
                          "connection": {
                            "name": "@parameters('$connections')['visualstudioteamservices']['connectionId']"
                          }
                        },
                        "method": "post",
                        "path": "/httprequest",
                        "queries": {
                          "account": "@parameters('devopsOrg')"
                        },
                        "body": {
                          "Method": "POST",
                          "Uri": "@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workItems/@{items('Para_cada_item')?['cardId']}/comments?api-version=7.0-preview.4",
                          "Headers": {
                            "Content-Type": "application/json"
                          },
                          "Body": "@{string(setProperty(json('{}'), 'text', items('Para_cada_item')?['comentario']))}"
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

# Modelo ARM já compilado (do src/main.bicep): não depende de baixar o Bicep na máquina
Grava (Join-Path $WORKDIR 'main.json') @'
{
  "$schema": "https://schema.management.azure.com/schemas/2019-04-01/deploymentTemplate.json#",
  "contentVersion": "1.0.0.0",
  "metadata": {
    "_generator": {
      "name": "bicep",
      "version": "0.49.2.45890",
      "templateHash": "10655126485916161436"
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
    "logicAppName": {
      "type": "string",
      "defaultValue": "la-pmo-intake"
    },
    "connectionName": {
      "type": "string",
      "defaultValue": "sharepoint-pmo-intake"
    },
    "devopsConnectionName": {
      "type": "string",
      "defaultValue": "devops-pmo-intake"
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
                              "type": "ApiConnection",
                              "runAfter": {},
                              "inputs": {
                                "host": {
                                  "connection": {
                                    "name": "@parameters('$connections')['visualstudioteamservices']['connectionId']"
                                  }
                                },
                                "method": "post",
                                "path": "/httprequest",
                                "queries": {
                                  "account": "@parameters('devopsOrg')"
                                },
                                "body": {
                                  "Method": "POST",
                                  "Uri": "@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workitems/$Product%20Backlog%20Item?api-version=7.0",
                                  "Headers": {
                                    "Content-Type": "application/json-patch+json"
                                  },
                                  "Body": "@{string(items('Para_cada_item')?['patch'])}"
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
                              "type": "ApiConnection",
                              "runAfter": {},
                              "inputs": {
                                "host": {
                                  "connection": {
                                    "name": "@parameters('$connections')['visualstudioteamservices']['connectionId']"
                                  }
                                },
                                "method": "post",
                                "path": "/httprequest",
                                "queries": {
                                  "account": "@parameters('devopsOrg')"
                                },
                                "body": {
                                  "Method": "POST",
                                  "Uri": "@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workitems/$Product%20Backlog%20Item?api-version=7.0",
                                  "Headers": {
                                    "Content-Type": "application/json-patch+json"
                                  },
                                  "Body": "@{string(items('Para_cada_item')?['patchSemArea'])}"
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
                        }
                      }
                    },
                    "Comentario": {
                      "case": "comentario",
                      "actions": {
                        "Comentar_no_card": {
                          "type": "ApiConnection",
                          "runAfter": {},
                          "inputs": {
                            "host": {
                              "connection": {
                                "name": "@parameters('$connections')['visualstudioteamservices']['connectionId']"
                              }
                            },
                            "method": "post",
                            "path": "/httprequest",
                            "queries": {
                              "account": "@parameters('devopsOrg')"
                            },
                            "body": {
                              "Method": "POST",
                              "Uri": "@{encodeUriComponent(parameters('devopsProject'))}/_apis/wit/workItems/@{items('Para_cada_item')?['cardId']}/comments?api-version=7.0-preview.4",
                              "Headers": {
                                "Content-Type": "application/json"
                              },
                              "Body": "@{string(setProperty(json('{}'), 'text', items('Para_cada_item')?['comentario']))}"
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
    },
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
      "type": "Microsoft.Web/connections",
      "apiVersion": "2016-06-01",
      "name": "[parameters('devopsConnectionName')]",
      "location": "[parameters('location')]",
      "tags": "[variables('tags')]",
      "properties": {
        "displayName": "Azure DevOps - criação de cards da varredura do Teams (PMO)",
        "api": {
          "id": "[subscriptionResourceId('Microsoft.Web/locations/managedApis', parameters('location'), 'visualstudioteamservices')]"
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
              "sharepointonline": {
                "connectionId": "[resourceId('Microsoft.Web/connections', parameters('connectionName'))]",
                "connectionName": "[parameters('connectionName')]",
                "id": "[reference(resourceId('Microsoft.Web/connections', parameters('connectionName')), '2016-06-01').api.id]"
              },
              "visualstudioteamservices": {
                "connectionId": "[resourceId('Microsoft.Web/connections', parameters('devopsConnectionName'))]",
                "connectionName": "[parameters('devopsConnectionName')]",
                "id": "[reference(resourceId('Microsoft.Web/connections', parameters('devopsConnectionName')), '2016-06-01').api.id]"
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
          "janelaMinutos": {
            "value": "[parameters('janelaMinutos')]"
          }
        }
      },
      "dependsOn": [
        "[resourceId('Microsoft.Web/connections', parameters('devopsConnectionName'))]",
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
    },
    "devopsConnectionId": {
      "type": "string",
      "value": "[resourceId('Microsoft.Web/connections', parameters('devopsConnectionName'))]"
    }
  }
}
'@

# ---------------------------------------------------------------------------
Passo "1/4 Conferindo login, resource group e a chave da API"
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
$CONTA = AzCli account show --query user.name -o tsv
Ok "conta do az login: $CONTA | assinatura: $SUB_NAME | resource group: $RG"

# ---------------------------------------------------------------------------
Passo "2/4 Criando as conexões (SharePoint e Azure DevOps) e a Logic App $LA_NAME"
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
        devopsConnectionName = @{ value = $DEVOPS_CONN }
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
$CONN_ID        = $saida.connectionId.value
$DEVOPS_CONN_ID = $saida.devopsConnectionId.value
Ok "Logic App e conexões criadas"

# ---------------------------------------------------------------------------
Passo "3/4 Autorizando as conexões (passo manual, só na primeira vez)"
function StatusConexao($id) {
    $s = AzCli resource show --ids $id --query 'properties.overallStatus' -o tsv
    if ($s) { "$s".Trim() } else { 'Desconhecido' }
}
function Autorizar($id, $nome, $conta) {
    if ((StatusConexao $id) -eq 'Connected') { Ok "conexão $nome já autorizada"; return }
    Write-Host "    Abra o link abaixo, clique em 'Autorizar', entre com $conta e depois em 'Salvar':"
    Write-Host ""
    Write-Host "    https://portal.azure.com/#@$TENANT_ID/resource$id/edit"
    Write-Host ""
    while ((StatusConexao $id) -ne 'Connected') {
        Read-Host "    Pressione Enter depois de salvar a autorização" | Out-Null
        if ((StatusConexao $id) -ne 'Connected') { Write-Host "    Ainda não aparece como conectada. Confira se clicou em Salvar." }
    }
    Ok "conexão $nome autorizada"
}
Autorizar $CONN_ID 'do SharePoint' 'a sua conta Coopertec (que tenha acesso ao site CooperTec-DadoseBI)'
Autorizar $DEVOPS_CONN_ID 'do Azure DevOps' 'a sua conta Coopertec (os cards serão criados em nome dela)'

# ---------------------------------------------------------------------------
Passo "4/4 Rodando a Logic App uma vez"
& az rest --method post --url "https://management.azure.com$LA_ID/triggers/$TRIGGER_NAME/run?api-version=2016-06-01" -o none
Start-Sleep -Seconds 25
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
