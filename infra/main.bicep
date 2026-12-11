// Infraestrutura do PMO Agent (F2/F3) no RG-BI-CooperTec.
// Publicada pelo pipeline em modo Incremental: o pipeline cria e atualiza, nunca apaga recurso.
// Apagar qualquer recurso exige ação manual do Paulo (decisão D6).

@description('Nome do Static Web App que hospeda o board.')
param swaName string = 'swa-pmo-dados'

@description('Região do Static Web App (o serviço não existe no Brasil; o conteúdo é servido por CDN global).')
@allowed([ 'eastus2', 'centralus', 'westus2', 'westeurope', 'eastasia' ])
param swaLocation string = 'eastus2'

@description('Domínio próprio, ex.: pmodados.coopertec.com.br. Deixe vazio até o CNAME existir no DNS.')
param customDomain string = ''

@description('Local do armazenamento do estado central (S2). Padrão: a região do grupo de recursos (Brasil, por causa dos dados).')
param storageLocation string = resourceGroup().location

@description('Região do monitoramento (F5). Padrão: a região do grupo de recursos.')
param monitorLocation string = resourceGroup().location

// O nome do storage é globalmente único: prefixo fixo + sufixo estável derivado do grupo de recursos.
var storageName = 'stpmodados${take(uniqueString(resourceGroup().id), 6)}'

var tags = {
  sistema: 'pmo-agent'
  gerenciadoPor: 'github.com/paulogeraldini/pmo-agent/infra'
}

resource swa 'Microsoft.Web/staticSites@2023-12-01' = {
  name: swaName
  location: swaLocation
  tags: tags
  sku: {
    name: 'Standard'
    tier: 'Standard'
  }
  properties: {
    stagingEnvironmentPolicy: 'Enabled'
    allowConfigFileUpdates: true
    buildProperties: {
      skipGithubActionWorkflowGeneration: true
    }
  }
}

resource domain 'Microsoft.Web/staticSites/customDomains@2023-12-01' = if (!empty(customDomain)) {
  parent: swa
  name: empty(customDomain) ? 'placeholder.invalid' : customDomain
  properties: {
    validationMethod: 'cname-delegation'
  }
}

// ── Estado central do board (S2): histórico da sprint, apelidos e regras ──
// Só a API (função gerenciada do Static Web Apps) acessa. O pipeline cria e atualiza; nunca apaga.
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageName
  location: storageLocation
  tags: tags
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    // Funções gerenciadas do Static Web Apps não têm identidade gerenciada: a API usa a chave da conta,
    // guardada só como configuração do Static Web Apps (nunca no repositório nem no navegador).
    allowSharedKeyAccess: true
    publicNetworkAccess: 'Enabled'
  }
}

resource tableService 'Microsoft.Storage/storageAccounts/tableServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

resource tabelaMovimentos 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = {
  parent: tableService
  name: 'pmomoves'
}

resource tabelaConfig 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = {
  parent: tableService
  name: 'pmoconfig'
}

// M2: registro das mensagens do Teams que já viraram card (evita duplicar). Só acrescenta; nada apaga.
resource tabelaIntake 'Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01' = {
  parent: tableService
  name: 'pmointake'
}

// ── Observabilidade (F5): Log Analytics + Application Insights ──
// O Static Web Apps envia ao Application Insights as requisições e as exceções da API quando a
// configuração APPLICATIONINSIGHTS_CONNECTION_STRING existe (o pipeline a define). Alertas e painel
// ficam em infra/observabilidade.bicep, publicado à parte para não travar o deploy do board.
resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'log-pmo-dados'
  location: monitorLocation
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
    // Teto de custo: 1 GB por dia (o PMO Agent gera uma fração disso).
    workspaceCapping: { dailyQuotaGb: 1 }
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = {
  name: 'appi-pmo-dados'
  location: monitorLocation
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: logs.id
    IngestionMode: 'LogAnalytics'
  }
}

output swaDefaultHostname string = swa.properties.defaultHostname
output storageAccountName string = storage.name
output appInsightsName string = insights.name
