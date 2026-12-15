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
#   2. Cria o cofre de chaves (Key Vault), a conexão do SharePoint e a Logic App la-pmo-intake no RG-BI-CooperTec
#   3. Pede a autorização manual da conexão do SharePoint no portal, se ainda não estiver autorizada
#   4. Pede o seu PAT do Azure DevOps (sem mostrar na tela), testa e grava no cofre; se já estiver lá, pode manter
#   5. Roda a Logic App uma vez e mostra o resultado de cada passo
# Os cards são criados em nome do dono do PAT. O PAT fica só no cofre: nem o script nem o histórico da Logic App o mostram.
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
$SEGREDO_PAT     = 'devops-pat'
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
Write-Host "    conta: $(AzCli account show --query user.name -o tsv) | assinatura: $SUB_NAME"
# Mostra a mensagem real do Azure quando uma verificação falha (antes ela ficava escondida)
$arqErro1 = Join-Path $WORKDIR 'erro-passo1.txt'
& az group show -n $RG -o none 2>$arqErro1
if ($LASTEXITCODE -ne 0) { Falha ("resource group $RG não encontrado na assinatura $SUB_NAME. Azure: " + ((Get-Content $arqErro1 -Raw) -replace "\s+", ' ')) }
& az staticwebapp show -n $SWA_NAME -g $RG -o none 2>$arqErro1
if ($LASTEXITCODE -ne 0) { Falha ("não consegui ler o Static Web Apps $SWA_NAME em $RG. Azure: " + ((Get-Content $arqErro1 -Raw) -replace "\s+", ' ')) }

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
$INSTALADOR_ID = AzCli ad signed-in-user show --query id -o tsv
if (-not $INSTALADOR_ID) { Falha "não consegui ler o seu id no Entra ('az ad signed-in-user show'); rode 'az login' de novo" }
$INSTALADOR_ID = "$INSTALADOR_ID".Trim()
Ok "conta do az login: $CONTA | assinatura: $SUB_NAME | resource group: $RG"

# ---------------------------------------------------------------------------
Passo "2/5 Criando o cofre de chaves, a conexão do SharePoint e a Logic App $LA_NAME"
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
        instaladorPrincipalId = @{ value = $INSTALADOR_ID }
        segredoPat      = @{ value = $SEGREDO_PAT }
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
$CONN_ID = $saida.connectionId.value
$COFRE   = $saida.cofreNome.value
Ok "Logic App, conexão e cofre $COFRE criados"

# ---------------------------------------------------------------------------
Passo "3/5 Autorizando a conexão do SharePoint (passo manual, só na primeira vez)"
function StatusConexao($id) {
    $s = AzCli resource show --ids $id --query 'properties.overallStatus' -o tsv
    if ($s) { "$s".Trim() } else { 'Desconhecido' }
}
if ((StatusConexao $CONN_ID) -ne 'Connected') {
    Write-Host "    Abra o link abaixo, clique em 'Autorizar', entre com a sua conta Coopertec (que tenha acesso ao site CooperTec-DadoseBI) e depois em 'Salvar':"
    Write-Host ""
    Write-Host "    https://portal.azure.com/#@$TENANT_ID/resource$CONN_ID/edit"
    Write-Host ""
    while ((StatusConexao $CONN_ID) -ne 'Connected') {
        Read-Host "    Pressione Enter depois de salvar a autorização" | Out-Null
        if ((StatusConexao $CONN_ID) -ne 'Connected') { Write-Host "    Ainda não aparece como conectada. Confira se clicou em Salvar." }
    }
}
Ok "conexão do SharePoint autorizada"

# ---------------------------------------------------------------------------
Passo "4/5 Guardando o seu PAT do Azure DevOps no cofre $COFRE"
$jaTem = AzCli keyvault secret show --vault-name $COFRE -n $SEGREDO_PAT --query id -o tsv
$gravar = $true
if ($jaTem) {
    $r = Read-Host "    Já existe um PAT no cofre. Enter para manter, ou digite T para trocar"
    if ("$r".Trim().ToUpper() -ne 'T') { $gravar = $false; Ok "PAT mantido" }
}
if ($gravar) {
    Write-Host "    Cole o PAT (ele não aparece na tela). Permissão necessária: Work Items - Read & write."
    $patSeguro = Read-Host "    PAT" -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($patSeguro)
    try { $pat = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr).Trim() } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    if (-not $pat) { Falha "PAT vazio" }

    # Testa o PAT no DevOps antes de gravar (mesma chamada que a Logic App vai fazer, só de leitura)
    $basic = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$pat"))
    try {
        $proj = Invoke-RestMethod -Method Get -Uri "https://dev.azure.com/$DEVOPS_ORG/_apis/projects?api-version=7.1" -Headers @{ Authorization = $basic } -ErrorAction Stop
    } catch { Falha "o DevOps recusou o PAT (confira se não venceu e se é da organização $DEVOPS_ORG)" }
    if (-not ($proj.value | Where-Object { $_.name -eq $DEVOPS_PROJECT })) { Falha "o PAT funciona, mas não enxerga o projeto $DEVOPS_PROJECT" }
    Ok "PAT aceito pelo DevOps"

    $arqPat = Join-Path $WORKDIR 'pat.txt'
    [IO.File]::WriteAllText($arqPat, $pat, (New-Object Text.UTF8Encoding($false)))
    Remove-Variable pat, basic -ErrorAction SilentlyContinue
    # A permissão de gravar no cofre pode levar um ou dois minutos para valer
    $gravou = $false
    for ($i = 1; $i -le 12 -and -not $gravou; $i++) {
        & az keyvault secret set --vault-name $COFRE -n $SEGREDO_PAT --file $arqPat --encoding utf-8 --content-type 'PAT Azure DevOps (M2)' -o none 2>$null
        if ($LASTEXITCODE -eq 0) { $gravou = $true } else { Write-Host "    aguardando a permissão no cofre valer ($i/12)..."; Start-Sleep -Seconds 15 }
    }
    Remove-Item -Force $arqPat -ErrorAction SilentlyContinue
    if (-not $gravou) { Falha "não consegui gravar o PAT no cofre $COFRE (rode o script de novo em alguns minutos)" }
    Ok "PAT gravado no cofre (não aparece no histórico da Logic App)"
}

# ---------------------------------------------------------------------------
Passo "5/5 Rodando a Logic App uma vez"
& az rest --method post --url "https://management.azure.com$LA_ID/triggers/$TRIGGER_NAME/run?api-version=2016-06-01" -o none
Start-Sleep -Seconds 40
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
