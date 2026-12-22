#Requires -Version 7.5
[CmdletBinding()]
param(
    [Parameter(Mandatory)][guid] $SubscriptionId,
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_-]{1,90}\z')][string] $ResourceGroupName,
    [Parameter(Mandatory)][ValidatePattern('^china[a-z0-9]+\z')][string] $Location,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9-]{1,30}[a-z0-9]\z')][string] $FunctionAppName,
    [Parameter(Mandatory)][guid] $GlobalTenantId,
    [Parameter(Mandatory)][ValidateSet('1','2')][string] $GlobalTokenVersion,
    [Parameter(Mandatory)][string] $GlobalAudience,
    [Parameter(Mandatory)][guid] $EncryptionKeyId,
    [Parameter(Mandatory)][securestring] $DecryptionKeyPem,
    [Parameter(Mandatory)][securestring] $AliyunAccessKeyId,
    [Parameter(Mandatory)][securestring] $AliyunAccessKeySecret,
    [Parameter(Mandatory)][ValidateNotNullOrWhiteSpace()][string] $SmsSignName,
    [Parameter(Mandatory)][ValidateNotNullOrWhiteSpace()][string] $SmsTemplateCode,
    [ValidateSet('sms','verification')][string] $SmsProduct = 'sms',
    [switch] $ApproveDeployment
)

# ARM response properties vary by resource and API version.
Set-StrictMode -Version 1.0
$ErrorActionPreference = 'Stop'
$VerbosePreference = $DebugPreference = 'SilentlyContinue'
if (!$ApproveDeployment) { throw 'Explicit -ApproveDeployment is required.' }
if ([guid]::Empty -in @($SubscriptionId, $GlobalTenantId, $EncryptionKeyId)) { throw 'IDs must be nonempty GUIDs.' }
$audienceId = [guid]::Empty
if ($GlobalTokenVersion -eq '2') {
    if (![guid]::TryParseExact($GlobalAudience, 'D', [ref]$audienceId) -or $audienceId -eq [guid]::Empty) {
        throw 'A v2 audience must be the global application client GUID.'
    }
} elseif ($GlobalAudience -cnotmatch '^(api|https)://[^\s?#]+\z' -or ![uri]::IsWellFormedUriString($GlobalAudience, 'Absolute')) {
    throw 'A v1 audience must be the exact global api:// or https:// identifier URI.'
}
if (!$AliyunAccessKeyId.Length -or !$AliyunAccessKeySecret.Length) { throw 'Both Aliyun credentials are required.' }
$rsa = [Security.Cryptography.RSA]::Create()
try {
    $rsa.ImportFromPem((ConvertFrom-SecureString $DecryptionKeyPem -AsPlainText))
    if ($rsa.KeySize -lt 2048 -or !$rsa.ExportParameters($true).D) { throw 'Invalid key.' }
} catch { throw 'Supply a valid unencrypted RSA private PEM of at least 2048 bits.' }
finally { $rsa.Dispose() }

# Only non-secret CLI arguments. Capture the token in-process and never print CLI/HTTP responses.
function Invoke-ChinaCli {
    $json = & az @args --only-show-errors --output json 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'Azure CLI failed. Check the active China user login and subscription.' }
    return ($json | ConvertFrom-Json -AsHashtable)
}
function Get-ChinaToken($Resource) {
    $result = Invoke-ChinaCli account get-access-token --subscription $SubscriptionId --resource $Resource
    if ($result.subscription -ne $SubscriptionId -or $result.tenant -ne $account.tenantId -or !$result.accessToken) {
        throw 'Unexpected Azure China access token context.'
    }
    return ConvertTo-SecureString $result.accessToken -AsPlainText -Force
}
function Invoke-ChinaRequest($Method, $Uri, $Body, $Token = $armToken, $Headers = @{}, $AcceptMissing = $false) {
    $options = @{
        Method = $Method; Uri = $Uri; Authentication = 'Bearer'; Token = $Token; Headers = $Headers
        MaximumRedirection = 0; SkipHttpErrorCheck = $true; TimeoutSec = 120
    }
    if ($null -ne $Body) {
        $options.ContentType = 'application/json; charset=utf-8'
        $options.Body = $Body | ConvertTo-Json -Depth 15 -Compress
    }
    try { $response = Invoke-WebRequest @options }
    catch { throw "China $Method request to $(([uri]$Uri).Host) failed." }
    if ($AcceptMissing -and $response.StatusCode -eq 404) { return $null }
    if ($response.StatusCode -notin 200,201,202,204) {
        throw "China $Method request to $(([uri]$Uri).AbsolutePath) returned HTTP $($response.StatusCode)."
    }
    if ($response.Content.Length) {
        try { return ($response.Content | ConvertFrom-Json -AsHashtable -DateKind String) }
        catch { throw 'Invalid Azure JSON response.' }
    }
}
function Wait-ChinaOperation($Description, [scriptblock] $Operation) {
    for ($i = 0; $i -lt 30; $i++) {
        try { return & $Operation }
        catch {
            if ($i -eq 29) { throw "$Description failed. $($_.Exception.Message)" }
            Start-Sleep -Seconds 10
        }
    }
}
function New-ChinaResource($Id, $Version, $Body) {
    $uri = "$arm${Id}?api-version=$Version"
    $null = Invoke-ChinaRequest PUT $uri $Body
    Wait-ChinaOperation "Provisioning $Id" {
        $resource = Invoke-ChinaRequest GET $uri
        if ($resource.tags.deployment -ne $nonce) { throw 'Resource deployment tag mismatch.' }
        if ($Id -eq $site) {
            if ($resource.properties.state -ne 'Running') { throw 'Function App not ready.' }
        } elseif ($resource.properties.provisioningState -ne 'Succeeded') { throw 'Resource not ready.' }
        return $resource
    }
}
function Grant-ChinaRole($Scope, $Principal, $Type, $Role) {
    $path = "$Scope/providers/Microsoft.Authorization/roleAssignments/$([guid]::NewGuid())"
    $null = Invoke-ChinaRequest PUT "$arm${path}?api-version=2022-04-01" @{ properties = @{
        roleDefinitionId = "$sub/providers/Microsoft.Authorization/roleDefinitions/$Role"
        principalId = $Principal; principalType = $Type
    }}
}

$account = Invoke-ChinaCli account show
if ($account.environmentName -ne 'AzureChinaCloud' -or $account.id -ne $SubscriptionId -or
    $account.user.type -ne 'user' -or !$account.tenantId -or $account.tenantId -eq $GlobalTenantId) {
    throw 'Select the intended AzureChinaCloud user subscription, separate from the global tenant.'
}
$operator = [guid](Invoke-ChinaCli ad signed-in-user show).id
if ($operator -eq [guid]::Empty) { throw 'Missing China user object ID.' }
$arm = 'https://management.chinacloudapi.cn'
$armToken = Get-ChinaToken 'https://management.core.chinacloudapi.cn/'
$sub = "/subscriptions/$SubscriptionId"
$group = "$sub/resourceGroups/$ResourceGroupName"
$groupUrl = "$arm${group}?api-version=2022-09-01"
function Get-ChinaDeploymentId {
    $existing = Invoke-ChinaRequest GET $groupUrl -AcceptMissing $true
    if ($null -eq $existing) { return $null }
    if ($existing.tags.managedBy -cne 'EPP-AliyunChina' -or $existing.tags.deployment -cnotmatch '^[a-f0-9]{32}\z' -or
        $existing.location -ne $Location) { throw 'Not a managed aliyun-21v resource group in the requested location.' }
    return $existing.tags.deployment
}
function Get-ChinaManagedResource($Id, $Version) {
    $resource = Invoke-ChinaRequest GET "$arm${Id}?api-version=$Version" -AcceptMissing $true
    if (!$resource -or $resource.tags.managedBy -cne 'EPP-AliyunChina' -or $resource.tags.deployment -cne $nonce -or
        ($resource.location -replace ' ', '') -ne $Location) { throw "Missing or mismatched aliyun-21v resource: $Id." }
    return $resource
}
$deploymentId = Get-ChinaDeploymentId
$updating = $null -ne $deploymentId
$regions = Invoke-ChinaCli functionapp list-flexconsumption-locations --subscription $SubscriptionId
if (!($regions | Where-Object { ($_.name -replace ' ', '') -eq $Location })) { throw 'Flex Consumption FC1 unavailable in this region.' }
$runtimes = Invoke-ChinaCli functionapp list-flexconsumption-runtimes --subscription $SubscriptionId --location $Location --runtime dotnet-isolated
if (!($runtimes | Where-Object { $_.version -eq '11.0' })) { throw 'FC1 .NET 11 isolated unavailable in this region.' }

$buildId = [guid]::NewGuid().ToString('N')
$nonce = $deploymentId ?? $buildId
if (!$updating) {
    $availability = Invoke-ChinaRequest POST "$arm$sub/providers/Microsoft.Web/checknameavailability?api-version=2024-04-01" @{
        name = $FunctionAppName; type = 'Microsoft.Web/sites'
    }
    if ($availability.nameAvailable -ne $true) { throw 'Function App name unavailable in Azure China.' }
}

$root = Split-Path -Parent $PSScriptRoot
$zip = Join-Path $root "artifacts\dotnet\china-$buildId.zip"

function Publish-ChinaFunction {
    $storageName = 'epp' + $nonce.Substring(0, 20)
    $vaultName = 'epp-' + $nonce.Substring(0, 20)
    $storage = "$group/providers/Microsoft.Storage/storageAccounts/$storageName"
    $vault = "$group/providers/Microsoft.KeyVault/vaults/$vaultName"
    $plan = "$group/providers/Microsoft.Web/serverfarms/$FunctionAppName-fc1"
    $site = "$group/providers/Microsoft.Web/sites/$FunctionAppName"
    $siteUrl = "$arm${site}?api-version=2024-04-01"
    $base = @{ location = $Location; tags = @{ managedBy = 'EPP-AliyunChina'; deployment = $nonce } }
    $blob = "https://$storageName.blob.core.chinacloudapi.cn"
    $kvToken = Get-ChinaToken 'https://vault.azure.cn'
    # The local build may take several minutes. Recheck before the first write.
    if ((Get-ChinaDeploymentId) -cne $deploymentId) { throw 'Resource group changed during build.' }
    if ($updating) {
        Write-Host "Updating $FunctionAppName in $ResourceGroupName (Flex Consumption FC1)."
        $null = Get-ChinaManagedResource $storage '2023-05-01'
        $existingVault = Get-ChinaManagedResource $vault '2023-07-01'
        $existingPlan = Get-ChinaManagedResource $plan '2024-04-01'
        $app = Get-ChinaManagedResource $site '2024-04-01'
        if ($existingVault.properties.tenantId -ne $account.tenantId -or !$existingVault.properties.enableRbacAuthorization -or
            $existingPlan.sku.name -ne 'FC1' -or $app.properties.serverFarmId -ne $plan -or $app.properties.state -ne 'Running') {
            throw 'Unexpected Key Vault, FC1 plan or Function App state.'
        }
        $previous = (Invoke-ChinaRequest POST "$arm$site/config/appsettings/list?api-version=2024-04-01").properties
        if ($previous.EPP_PROVIDER_NAME -cne 'aliyun-21v' -or $previous.AzureWebJobsStorage__blobServiceUri -ne $blob) {
            throw 'Existing app is not the expected aliyun-21v deployment.'
        }
    } else {
        Write-Host "Creating China resources in $ResourceGroupName (Flex Consumption FC1)."
        $null = New-ChinaResource $group '2022-09-01' $base
        $null = New-ChinaResource $storage '2023-05-01' ($base + @{
            kind = 'StorageV2'; sku = @{ name = 'Standard_LRS' }
            properties = @{ allowBlobPublicAccess = $false; allowSharedKeyAccess = $false; minimumTlsVersion = 'TLS1_2'; supportsHttpsTrafficOnly = $true }
        })
        $null = New-ChinaResource $vault '2023-07-01' ($base + @{ properties = @{
            tenantId = $account.tenantId; sku = @{ family = 'A'; name = 'standard' }
            enableRbacAuthorization = $true; enablePurgeProtection = $true; accessPolicies = @()
        }})
        Grant-ChinaRole $vault $operator User 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7' # Key Vault Secrets Officer
        $null = Invoke-ChinaRequest PUT "$arm$storage/blobServices/default/containers/packages?api-version=2023-05-01" @{ properties = @{ publicAccess = 'None' } }
        $null = New-ChinaResource $plan '2024-04-01' ($base + @{
            kind = 'functionapp'; sku = @{ name = 'FC1'; tier = 'FlexConsumption' }
            properties = @{ reserved = $true }
        })
        if ($null -ne (Invoke-ChinaRequest GET $siteUrl -AcceptMissing $true)) { throw 'Refusing to overwrite an existing Function App.' }
        $app = New-ChinaResource $site '2024-04-01' ($base + @{
            kind = 'functionapp,linux'; identity = @{ type = 'SystemAssigned' }
            properties = @{
                serverFarmId = $plan; httpsOnly = $true; publicNetworkAccess = 'Disabled'; keyVaultReferenceIdentity = 'SystemAssigned'
                siteConfig = @{ http20Enabled = $true; minTlsVersion = '1.2' }
                functionAppConfig = @{
                    deployment = @{ storage = @{
                        type = 'blobContainer'; value = "$blob/packages"
                        authentication = @{ type = 'SystemAssignedIdentity' }
                    } }
                    runtime = @{ name = 'dotnet-isolated'; version = '11.0' }
                    scaleAndConcurrency = @{ instanceMemoryMB = 2048; maximumInstanceCount = 40; alwaysReady = @() }
                }
            }
        })
    }
    if ($app.tags.deployment -ne $nonce -or !$app.identity.principalId -or !$app.properties.httpsOnly -or
        (!$updating -and $app.properties.publicNetworkAccess -ne 'Disabled') -or $app.properties.defaultHostName -notmatch '^[a-z0-9-]+(?:\.[a-z0-9-]+)?\.chinacloudsites\.cn\z') {
        throw 'Unexpected Function App identity, ingress or hostname.'
    }
    $config = (Invoke-ChinaRequest GET $siteUrl).properties.functionAppConfig
    if ($config.runtime.name -ne 'dotnet-isolated' -or $config.runtime.version -ne '11.0' -or
        $config.deployment.storage.value.TrimEnd('/') -ne "$blob/packages" -or
        $config.deployment.storage.authentication.type -ne 'SystemAssignedIdentity') { throw 'Unexpected FC1 runtime or deployment storage.' }
    if (!$updating) {
        Grant-ChinaRole $vault $app.identity.principalId ServicePrincipal '4633458b-17de-408a-b874-0445c86b69e6' # Key Vault Secrets User
        Grant-ChinaRole $storage $app.identity.principalId ServicePrincipal 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b' # Storage Blob Data Owner
    }
    $settings = @{
        AzureWebJobsStorage__credential = 'managedidentity'; AzureWebJobsStorage__blobServiceUri = $blob
        AzureWebJobsStorage__queueServiceUri = "https://$storageName.queue.core.chinacloudapi.cn"
        AzureWebJobsStorage__tableServiceUri = "https://$storageName.table.core.chinacloudapi.cn"
        EPP_PROVIDER_NAME = 'aliyun-21v'; EPP_PROVIDER_AUTH_MODE = 'apiKey'
        EPP_GLOBAL_TENANT_ID = $GlobalTenantId.ToString(); EPP_GLOBAL_TOKEN_VERSION = $GlobalTokenVersion
        EPP_GLOBAL_AUDIENCE = $GlobalAudience; EPP_ENCRYPTION_KEY_ID = $EncryptionKeyId.ToString()
        EPP_PROVIDER_SMS_ENDPOINT = if ($SmsProduct -eq 'verification') { 'https://dypnsapi.aliyuncs.com/' } else { 'https://dysmsapi.aliyuncs.com/' }
        ALIYUN_SMS_SIGN_NAME = $SmsSignName; ALIYUN_SMS_TEMPLATE_CODE = $SmsTemplateCode
    }
    $secrets = @{
        EPP_DECRYPTION_KEY_PEM = $DecryptionKeyPem
        ALIBABA_CLOUD_ACCESS_KEY_ID = $AliyunAccessKeyId
        ALIBABA_CLOUD_ACCESS_KEY_SECRET = $AliyunAccessKeySecret
    }
    foreach ($key in $secrets.Keys) {
        $uri = "https://$vaultName.vault.azure.cn/secrets/$($key.Replace('_','-').ToLowerInvariant())"
        $current = if ($updating) { Invoke-ChinaRequest GET "${uri}?api-version=7.4" -Token $kvToken -AcceptMissing $true }
        $value = ConvertFrom-SecureString $secrets[$key] -AsPlainText
        try {
            if ($current.attributes.enabled -and [string]::Equals($current.value, $value, [StringComparison]::Ordinal)) {
                $secretId = $current.id
            } else {
                $secretId = Wait-ChinaOperation "Storing $key" {
                    (Invoke-ChinaRequest PUT "${uri}?api-version=7.4" @{ value = $value } $kvToken).id
                }
            }
        } finally { $value = $current = $null }
        if ($secretId -notmatch ('^' + [regex]::Escape($uri) + '/[a-f0-9]{32}\z')) { throw 'Missing or unexpected secret version.' }
        $settings[$key] = "@Microsoft.KeyVault(SecretUri=$secretId)"
    }
    if ($updating) {
        foreach ($key in $previous.Keys) {
            if (!$settings.ContainsKey($key)) { $settings[$key] = $previous[$key] }
        }
        $null = Invoke-ChinaRequest PATCH $siteUrl @{ properties = @{ publicNetworkAccess = 'Disabled' } }
        if ((Invoke-ChinaRequest GET $siteUrl).properties.publicNetworkAccess -ne 'Disabled') { throw 'Could not close ingress for update.' }
    }
    $null = Invoke-ChinaRequest PUT "$arm$site/config/appsettings?api-version=2024-04-01" @{ properties = $settings }
    $actual = (Invoke-ChinaRequest POST "$arm$site/config/appsettings/list?api-version=2024-04-01").properties
    foreach ($key in $settings.Keys) {
        if ($actual[$key] -cne $settings[$key]) { throw "Unexpected Function App setting: $key." }
    }
    $refs = "$arm$site/config/configreferences/appsettings"
    Wait-ChinaOperation 'Resolving Key Vault references' {
        $null = Invoke-ChinaRequest POST "$refs/refresh?api-version=2024-04-01"
        foreach ($key in $secrets.Keys) {
            $ref = (Invoke-ChinaRequest GET "$refs/${key}?api-version=2024-04-01").properties
            if ($ref.status -ne 'Resolved' -or $ref.reference -cne $settings[$key] -or !$ref.secretVersion -or
                !$settings[$key].EndsWith("/$($ref.secretVersion))") -or
                ($ref.activeVersion -and $ref.activeVersion -ne $ref.secretVersion)) { throw "Unresolved version for $key." }
        }
    }
    $endpoint = "https://$($app.properties.defaultHostName)/api/SendOtp"
    $verified = $false
    try {
        $null = Invoke-ChinaRequest PATCH $siteUrl @{ properties = @{ publicNetworkAccess = 'Enabled' } }
        $null = Invoke-ChinaCli functionapp deployment source config-zip --subscription $SubscriptionId `
            --resource-group $ResourceGroupName --name $FunctionAppName --src $zip --build-remote false --timeout 600
        Wait-ChinaOperation 'Syncing Function triggers' {
            $null = Invoke-ChinaRequest POST "$arm$site/syncfunctiontriggers?api-version=2024-04-01"
            $function = Invoke-ChinaRequest GET "$arm$site/functions/SendOtp?api-version=2024-04-01"
            if ($function.name -notmatch '(^|/)SendOtp$') { throw 'SendOtp not indexed.' }
        }
        for ($attempt = 0; $attempt -lt 12; $attempt++) {
            $probe = Invoke-WebRequest -Uri $endpoint -Method POST -Body '{}' -ContentType 'application/json' -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 15
            if ($probe.StatusCode -eq 401) { $verified = $true; break }
            if ($probe.StatusCode -notin 403,502,503) { break }
            Start-Sleep -Seconds 5
        }
        if (!$verified) { throw "Expected anonymous POST 401, received $($probe.StatusCode)." }
    } finally {
        if (!$verified) {
            try {
                $null = Invoke-ChinaRequest PATCH $siteUrl @{ properties = @{ publicNetworkAccess = 'Disabled' } }
                if ((Invoke-ChinaRequest GET $siteUrl).properties.publicNetworkAccess -ne 'Disabled') { throw 'Ingress still enabled.' }
            } catch {
                $null = Invoke-ChinaRequest POST "$arm$site/stop?api-version=2024-04-01"
                throw 'Ingress rollback failed; stop requested. Verify the app manually.'
            }
        }
    }
    Write-Host "Verified anonymous POST rejection (401): $endpoint"
}

try {
    $null = & (Join-Path $root 'package-dotnet.ps1') -China -OutputPath $zip
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    try {
        foreach ($entry in 'aliyun-21v.json','host.json','dotnet.dll','worker.config.json') {
            if (!$archive.GetEntry($entry).Length) { throw "Missing China package entry: $entry" }
        }
    } finally { $archive.Dispose() }
    Publish-ChinaFunction
} finally { if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force } }
