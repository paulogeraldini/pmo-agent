// Observabilidade do PMO Agent (F5): alertas que chegam no grupo Gerência Dados e BI e painel de saúde.
// Publicado pelo pipeline em modo Incremental, em um job à parte: se algo aqui falhar, o board continua no ar.
// Precisa que main.bicep já tenha criado o Application Insights e que a M1 (la-pmo-notify) esteja instalada,
// porque reaproveita a conexão do Teams que a M1 já autorizou.

@description('Região dos recursos de monitoramento. Padrão: a região do grupo de recursos.')
param location string = resourceGroup().location

@description('Nome do Application Insights criado pelo main.bicep.')
param appInsightsName string = 'appi-pmo-dados'

@description('Id do chat em grupo do Teams que recebe os avisos (Gerência Dados e BI). O pipeline lê da la-pmo-notify.')
param teamsChatId string

@description('Conexão do Teams já autorizada pela M1 (não precisa autorizar de novo).')
param teamsConnectionName string = 'teams-pmo-notify'

@description('Logic Apps vigiadas: uma execução com falha vira alerta. Devem existir no grupo de recursos.')
param logicAppsMonitoradas array = [
  'la-pmo-notify'
]

param boardUrl string = 'https://pmodados.coopertec.com.br/'

var tags = {
  sistema: 'pmo-agent'
  item: 'F5'
  gerenciadoPor: 'github.com/paulogeraldini/pmo-agent/infra'
}

resource insights 'Microsoft.Insights/components@2020-02-02' existing = {
  name: appInsightsName
}

resource teamsConnection 'Microsoft.Web/connections@2016-06-01' existing = {
  name: teamsConnectionName
}

// ── Quem posta o alerta no Teams ──
resource logicAlerta 'Microsoft.Logic/workflows@2019-05-01' = {
  name: 'la-pmo-alert'
  location: location
  tags: tags
  properties: {
    state: 'Enabled'
    definition: loadJsonContent('observabilidade/alerta-teams.workflow.json')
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
      boardUrl: { value: boardUrl }
    }
  }
}

resource grupoDeAcao 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-pmo-dados'
  location: 'global'
  tags: tags
  properties: {
    groupShortName: 'pmodados'
    enabled: true
    logicAppReceivers: [
      {
        name: 'teams-gerencia-dados'
        resourceId: logicAlerta.id
        callbackUrl: listCallbackUrl('${logicAlerta.id}/triggers/manual', '2019-05-01').value
        useCommonAlertSchema: true
      }
    ]
  }
}

// ── Alertas (Application Insights) ──
var consultaApiLenta = 'requests | where name !has "health" | summarize n = count(), p95 = percentile(duration, 95) | where n >= 5 and p95 > 3000'
var consultaInterface = 'traces | where severityLevel >= 3 and message has "interface-erro" | summarize n = count() | where n >= 3'

// Erro de servidor da API: alerta de MÉTRICA (o Azure não aceita consulta de log a cada 1 minuto para esta tabela).
// "Requisições com falha" conta as respostas 5xx; avalia a cada minuto para o aviso chegar em até 5 minutos.
resource alertaApiErro 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: 'alerta-pmo-api-erro'
  location: 'global'
  tags: tags
  properties: {
    description: 'A API do board devolveu erro de servidor (5xx) nos últimos 5 minutos. Dados compartilhados podem estar indisponíveis; o board segue com a cópia do navegador.'
    severity: 1
    enabled: true
    scopes: [ insights.id ]
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    autoMitigate: true
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'requisicoes-com-falha'
          metricNamespace: 'microsoft.insights/components'
          metricName: 'requests/failed'
          operator: 'GreaterThan'
          threshold: 0
          timeAggregation: 'Count'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [ { actionGroupId: grupoDeAcao.id } ]
  }
}

resource alertaApiLenta 'Microsoft.Insights/scheduledQueryRules@2022-06-15' = {
  name: 'alerta-pmo-api-lenta'
  location: location
  tags: tags
  kind: 'LogAlert'
  properties: {
    displayName: 'PMO Agent: a API está lenta'
    description: 'O p95 das chamadas à API passou de 3 segundos nos últimos 15 minutos (com ao menos 5 chamadas).'
    severity: 2
    enabled: true
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    scopes: [ insights.id ]
    autoMitigate: true
    criteria: {
      allOf: [
        {
          query: consultaApiLenta
          timeAggregation: 'Count'
          operator: 'GreaterThanOrEqual'
          threshold: 1
          failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
        }
      ]
    }
    actions: { actionGroups: [ grupoDeAcao.id ] }
  }
}

resource alertaInterface 'Microsoft.Insights/scheduledQueryRules@2022-06-15' = {
  name: 'alerta-pmo-interface-erro'
  location: location
  tags: tags
  kind: 'LogAlert'
  properties: {
    displayName: 'PMO Agent: erros repetidos na interface'
    description: 'Três ou mais erros de JavaScript no board, em qualquer navegador, nos últimos 10 minutos.'
    severity: 2
    enabled: true
    evaluationFrequency: 'PT5M'
    windowSize: 'PT10M'
    scopes: [ insights.id ]
    autoMitigate: true
    criteria: {
      allOf: [
        {
          query: consultaInterface
          timeAggregation: 'Count'
          operator: 'GreaterThanOrEqual'
          threshold: 1
          failingPeriods: { numberOfEvaluationPeriods: 1, minFailingPeriodsToAlert: 1 }
        }
      ]
    }
    actions: { actionGroups: [ grupoDeAcao.id ] }
  }
}

// ── Falha de Logic App (uma regra por fluxo) ──
resource fluxos 'Microsoft.Logic/workflows@2019-05-01' existing = [for nome in logicAppsMonitoradas: {
  name: nome
}]

resource alertaFluxo 'Microsoft.Insights/metricAlerts@2018-03-01' = [for (nome, i) in logicAppsMonitoradas: {
  name: 'alerta-pmo-fluxo-${nome}'
  location: 'global'
  tags: tags
  properties: {
    description: 'Uma execução da Logic App ${nome} terminou com falha. Abra a Logic App no Azure e veja o histórico de execuções.'
    severity: 2
    enabled: true
    scopes: [ fluxos[i].id ]
    evaluationFrequency: 'PT1M'
    // Janela de 15 min: uma Logic App que roda a cada 10 min e falha sempre gera UM aviso (e não aviso + normalização a cada ciclo)
    windowSize: 'PT15M'
    autoMitigate: true
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'execucoes-com-falha'
          metricNamespace: 'Microsoft.Logic/workflows'
          metricName: 'RunsFailed'
          operator: 'GreaterThan'
          threshold: 0
          timeAggregation: 'Total'
          criterionType: 'StaticThresholdCriterion'
        }
      ]
    }
    actions: [ { actionGroupId: grupoDeAcao.id } ]
  }
}]

// ── Painel de saúde ──
resource painel 'Microsoft.Insights/workbooks@2023-06-01' = {
  name: guid(resourceGroup().id, 'saude-pmo-agent')
  location: location
  tags: tags
  kind: 'shared'
  properties: {
    displayName: 'Saúde do PMO Agent'
    category: 'workbook'
    sourceId: insights.id
    serializedData: replace(loadTextContent('observabilidade/saude.workbook.json'), '@@AI_ID@@', insights.id)
  }
}

output logicAppAlertaId string = logicAlerta.id
output grupoDeAcaoId string = grupoDeAcao.id
output painelId string = painel.id
