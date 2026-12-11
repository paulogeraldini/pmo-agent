// M2 - Varredura do Teams cria cards no Backlog
// Recursos: conexão do OneDrive for Business (pasta onde o Claude deposita os arquivos)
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

@description('Pasta do OneDrive do Paulo onde o Claude grava um JSON por varredura (caminho a partir da raiz da biblioteca).')
param pastaIntake string = '/Documentos/02. materiais/dados/Board DevOps/PMO/intake'

@description('Só arquivos criados nesta janela são lidos a cada rodada; a API ignora o que já virou card.')
param janelaMinutos int = 180

param logicAppName string = 'la-pmo-intake'
param connectionName string = 'onedrive-pmo-intake'

var tags = {
  sistema: 'pmo-agent'
  item: 'M2'
  gerenciadoPor: 'automation/m2-intake'
}

resource onedrive 'Microsoft.Web/connections@2016-06-01' = {
  name: connectionName
  location: location
  tags: tags
  properties: {
    displayName: 'OneDrive - entrada da varredura do Teams (PMO)'
    api: {
      id: subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'onedriveforbusiness')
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
          onedrive: {
            connectionId: onedrive.id
            connectionName: onedrive.name
            id: onedrive.properties.api.id
          }
        }
      }
      apiBase: { value: apiBase }
      intakeKey: { value: intakeKey }
      devopsOrg: { value: devopsOrg }
      devopsProject: { value: devopsProject }
      pastaIntake: { value: pastaIntake }
      janelaMinutos: { value: janelaMinutos }
    }
  }
}

output logicAppId string = logicApp.id
output principalId string = logicApp.identity.principalId
output connectionId string = onedrive.id
