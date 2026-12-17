// M2 - Varredura do Teams cria cards no Backlog
// Recursos: conexão do SharePoint Online (pasta do site da equipe onde o Claude deposita os arquivos)
// + Key Vault com o PAT do Paulo (os cards nascem em nome dele; o PAT nunca passa pelo código nem pelo histórico)
// + Logic App la-pmo-intake (plano Consumption, com identidade própria que só LÊ segredos do cofre).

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

@description('Grupo do Teams onde a conclusão automática (M4) é avisada.')
param teamsChatId string = '19:d883c8fb3a294a4c9d2b4165a5cffaaa@thread.v2'

@description('Endereço do board (botão Reabrir do aviso de conclusão).')
param boardUrl string = 'https://pmodados.coopertec.com.br/'

@description('Conexão do Teams já autorizada pela M1 (reaproveitada, sem nova autorização).')
param teamsConnectionName string = 'teams-pmo-notify'

param logicAppName string = 'la-pmo-intake'
param connectionName string = 'sharepoint-pmo-intake'
@description('Object id de quem instala (recebe permissão de gravar o PAT no cofre).')
param instaladorPrincipalId string

@description('Nome do segredo com o PAT do Azure DevOps.')
param segredoPat string = 'devops-pat'

// Nome do cofre é global: prefixo fixo + sufixo estável derivado do grupo de recursos (3 a 24 caracteres)
var cofreNome = 'kv-pmo-${take(uniqueString(resourceGroup().id), 10)}'
var papelLeitorSegredos = '4633458b-17de-408a-b874-0445c86b69e6'   // Key Vault Secrets User
var papelGestorSegredos = 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'   // Key Vault Secrets Officer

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

resource teams 'Microsoft.Web/connections@2016-06-01' existing = {
  name: teamsConnectionName
}

resource cofre 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: cofreNome
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 90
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
          teams: {
            connectionId: teams.id
            connectionName: teams.name
            id: subscriptionResourceId('Microsoft.Web/locations/managedApis', location, 'teams')
          }
        }
      }
      apiBase: { value: apiBase }
      intakeKey: { value: intakeKey }
      devopsOrg: { value: devopsOrg }
      devopsProject: { value: devopsProject }
      siteSharePoint: { value: siteSharePoint }
      pastaIntakeId: { value: pastaIntakeId }
      cofreNome: { value: cofreNome }
      segredoPat: { value: segredoPat }
      teamsChatId: { value: teamsChatId }
      boardUrl: { value: boardUrl }
      janelaMinutos: { value: janelaMinutos }
    }
  }
}

output logicAppId string = logicApp.id
output connectionId string = sharepoint.id
output cofreNome string = cofre.name
output principalId string = logicApp.identity.principalId

// A Logic App só lê segredos; quem instala pode gravar o PAT
resource leitorLogicApp 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(cofre.id, logicApp.id, papelLeitorSegredos)
  scope: cofre
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', papelLeitorSegredos)
    principalId: logicApp.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource gestorInstalador 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(cofre.id, instaladorPrincipalId, papelGestorSegredos)
  scope: cofre
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', papelGestorSegredos)
    principalId: instaladorPrincipalId
    principalType: 'User'
  }
}
