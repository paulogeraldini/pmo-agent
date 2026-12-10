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

output swaDefaultHostname string = swa.properties.defaultHostname
