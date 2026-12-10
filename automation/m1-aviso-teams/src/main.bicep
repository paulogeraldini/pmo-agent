// M1 - Aviso no Teams a cada card criado no Azure DevOps
// Recursos: conexão gerenciada do Teams + Logic App la-pmo-notify (plano Consumption)

@description('Região dos recursos. Padrão: a do resource group.')
param location string = resourceGroup().location

@description('Id da equipe do Teams (groupId).')
param teamsGroupId string

@description('Id do canal do Teams.')
param teamsChannelId string

@secure()
@description('Chave compartilhada que o Service Hook envia no cabeçalho X-PMO-Key.')
param sharedKey string

param devopsOrg string = 'cooperpix'
param devopsProject string = 'Dados e Business Intelligence'
param boardUrl string = 'https://paulogeraldini.github.io/pmo-agent/'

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
      teamsGroupId: { value: teamsGroupId }
      teamsChannelId: { value: teamsChannelId }
      sharedKey: { value: sharedKey }
      devopsOrg: { value: devopsOrg }
      devopsProject: { value: devopsProject }
      boardUrl: { value: boardUrl }
    }
  }
}

output logicAppId string = logicApp.id
output connectionId string = teamsConnection.id
