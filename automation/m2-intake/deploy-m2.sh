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
__WORKFLOW__

# Modelo ARM já compilado (do src/main.bicep): não depende de baixar o Bicep na máquina
cat > "$WORKDIR/main.json" <<'__MODELO__'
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
