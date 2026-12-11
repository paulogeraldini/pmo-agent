// M2 - Varredura do Teams cria cards no Backlog
// Recursos: conexão do SharePoint Online (pasta do site da equipe onde o Claude deposita os arquivos)
// + conexão do Azure DevOps (autorizada pela conta do Paulo: os cards nascem em nome dele)
// + Logic App la-pmo-intake (plano Consumption).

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
param devopsConnectionName string = 'devops-pmo-intake'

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

resource devops 'Microsoft.Web/connections@2016-06-01' = {
  name: devopsConnectionName
  location: location
  tags: tags
  properties: {
    displayName: 'Azure DevOps - criação de cards da varredura do Teams (PMO)'
    api: {
      id: subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'visualstudioteamservices')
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
          sharepointonline: {
            connectionId: sharepoint.id
            connectionName: sharepoint.name
            id: sharepoint.properties.api.id
          }
          visualstudioteamservices: {
            connectionId: devops.id
            connectionName: devops.name
            id: devops.properties.api.id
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
output connectionId string = sharepoint.id
output devopsConnectionId string = devops.id
