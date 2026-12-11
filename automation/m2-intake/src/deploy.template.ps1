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
#   2. Cria a conexão do SharePoint e a Logic App la-pmo-intake no RG-BI-CooperTec
#   3. Pede UMA autorização manual da conexão do SharePoint no portal (o script espera)
#   4. Dá à Logic App acesso ao projeto Dados e Business Intelligence no Azure DevOps
#   5. Roda a Logic App uma vez e mostra o resultado de cada passo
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
$ACESSO_DEVOPS   = Valor 'ACESSO_DEVOPS' 'stakeholder'   # stakeholder não gera licença paga
$LA_NAME         = 'la-pmo-intake'
$CONN_NAME       = 'sharepoint-pmo-intake'
$TRIGGER_NAME    = 'Recorrencia'
$DEVOPS_RESOURCE = '499b84ac-1321-427f-aa17-267ca6975798'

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
@@WORKFLOW_JSON@@
'@

# Modelo ARM já compilado (do src/main.bicep): não depende de baixar o Bicep na máquina
Grava (Join-Path $WORKDIR 'main.json') @'
@@MAIN_JSON@@
'@

# ---------------------------------------------------------------------------
Passo "1/5 Conferindo login, resource group e a chave da API"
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
Passo "2/5 Criando a conexão do SharePoint e a Logic App $LA_NAME"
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
$PRINCIPAL_ID = $saida.principalId.value
$CONN_ID      = $saida.connectionId.value
Ok "Logic App criada (identidade $PRINCIPAL_ID)"

# ---------------------------------------------------------------------------
Passo "3/5 Autorizando a conexão do SharePoint (único passo manual)"
function StatusConexao {
    $s = AzCli resource show --ids $CONN_ID --query 'properties.overallStatus' -o tsv
    if ($s) { "$s".Trim() } else { 'Desconhecido' }
}
if ((StatusConexao) -ne 'Connected') {
    Write-Host "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec (que tenha acesso ao site CooperTec-DadoseBI) e depois em 'Salvar':"
    Write-Host ""
    Write-Host "    https://portal.azure.com/#@$TENANT_ID/resource$CONN_ID/edit"
    Write-Host ""
    while ((StatusConexao) -ne 'Connected') {
        Read-Host "    Pressione Enter depois de salvar a autorização" | Out-Null
        if ((StatusConexao) -ne 'Connected') { Write-Host "    Ainda não aparece como conectada. Confira se clicou em Salvar." }
    }
}
Ok "conexão do SharePoint autorizada"

# ---------------------------------------------------------------------------
Passo "4/5 Dando à Logic App acesso ao projeto no Azure DevOps"
# No Windows o az é um .cmd: '%' e '&' na URL são interpretados pelo cmd e estragam a chamada.
# Por isso a URL não leva o nome do projeto: a lista vem inteira e o filtro é feito aqui.
$arqErro = Join-Path $WORKDIR 'erro-devops.txt'
$adicionou = $false
$PROJECT_ID = $null
$projJson = & az rest --resource $DEVOPS_RESOURCE --url "https://dev.azure.com/$DEVOPS_ORG/_apis/projects?api-version=7.1" -o json 2>$arqErro
if ($LASTEXITCODE -eq 0 -and $projJson) {
    $PROJECT_ID = ((($projJson -join "`n") | ConvertFrom-Json).value | Where-Object { $_.name -eq $DEVOPS_PROJECT } | Select-Object -First 1).id
    if (-not $PROJECT_ID) { Grava $arqErro "projeto '$DEVOPS_PROJECT' não aparece na lista de projetos da organização $DEVOPS_ORG para esta conta" }
}
if ($PROJECT_ID) {
    $entitlement = [ordered]@{
        accessLevel         = @{ accountLicenseType = $ACESSO_DEVOPS }
        user                = [ordered]@{ origin = 'aad'; originId = $PRINCIPAL_ID; subjectKind = 'servicePrincipal' }
        projectEntitlements = @( [ordered]@{ group = @{ groupType = 'projectContributor' }; projectRef = @{ id = $PROJECT_ID } } )
    }
    $arqEnt = Join-Path $WORKDIR 'entitlement.json'
    Grava $arqEnt ($entitlement | ConvertTo-Json -Depth 6)
    $resp = & az rest --resource $DEVOPS_RESOURCE --method post `
        --url "https://vsaex.dev.azure.com/$DEVOPS_ORG/_apis/userentitlements?api-version=7.1" `
        --headers "Content-Type=application/json" --body ('@' + $arqEnt) -o json 2>$arqErro
    if ($LASTEXITCODE -eq 0 -and $resp) {
        try {
            $r = ($resp -join "`n") | ConvertFrom-Json
            if ($r.isSuccess -eq $true -or ($r.operationResult -and $r.operationResult.isSuccess -eq $true)) { $adicionou = $true }
        } catch { }
    }
}
if ($adicionou) {
    Ok "Logic App adicionada ao projeto como Contributor (acesso $ACESSO_DEVOPS)"
} else {
    Aviso "não consegui adicionar a Logic App ao DevOps pelo script (a conta do az: $CONTA)."
    if ((Test-Path $arqErro) -and (Get-Item $arqErro).Length -gt 0) {
        $det = (Get-Content $arqErro -Raw); if ($det.Length -gt 600) { $det = $det.Substring(0, 600) }
        Write-Host "    Mensagem do Azure DevOps:" 
        Write-Host ("    " + ($det -replace "\s+", ' '))
    }
    Write-Host "    Se a mensagem fala de login, MFA ou 'interaction required', rode e tente de novo:"
    Write-Host "      az login --scope $DEVOPS_RESOURCE/.default"
    Write-Host "    Ou faça uma vez, no navegador (o script segue para o teste):"
    Write-Host "      1. https://dev.azure.com/$DEVOPS_ORG/_settings/users  ->  Add users"
    Write-Host "      2. Em 'Users or service principals', procure por: $LA_NAME"
    Write-Host "      3. Nível de acesso: Stakeholder  |  Projeto: $DEVOPS_PROJECT  |  Grupo: Contributors"
}

# ---------------------------------------------------------------------------
Passo "5/5 Rodando a Logic App uma vez"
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
