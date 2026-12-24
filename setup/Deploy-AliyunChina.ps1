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
function Invoke-ChinaTemplate($Phase, $Parameters = @{}) {
    $values = @(
        "phase=$Phase", "location=$Location", "deploymentId=$nonce",
        "tenantId=$($account.tenantId)", "functionAppName=$FunctionAppName",
        "legacyNames=$($legacyNames.ToString().ToLowerInvariant())"
    )
    foreach ($key in $Parameters.Keys) {
        $value = $Parameters[$key]
        if ($value -is [bool]) { $value = $value.ToString().ToLowerInvariant() }
        $values += "$key=$value"
    }
    $name = "epp-$Phase-$([guid]::NewGuid().ToString('N'))"
    $result = Invoke-ChinaCli deployment group create --subscription $SubscriptionId `
        --resource-group $ResourceGroupName --name $name --mode Incremental `
        --template-file (Join-Path $PSScriptRoot 'infra\china-resources.bicep') --parameters @values
    if ($result.properties.provisioningState -ne 'Succeeded') { throw "China Bicep deployment $Phase did not succeed." }
}
function Grant-ChinaRole($Scope, $Principal, $Type, $Role) {
    $roleId = "$sub/providers/Microsoft.Authorization/roleDefinitions/$Role"
    $collection = "$arm$Scope/providers/Microsoft.Authorization/roleAssignments"
    $next = "${collection}?api-version=2022-04-01&`$filter=atScope()"
    do {
        $assignments = Invoke-ChinaRequest GET $next
        if ($assignments.value | Where-Object {
            $_.properties.principalId -eq $Principal -and $_.properties.roleDefinitionId -eq $roleId -and
            $_.properties.scope -eq $Scope
        }) { return }
        $next = $assignments.nextLink
        if ($next -and !$next.StartsWith("${collection}?", [StringComparison]::OrdinalIgnoreCase)) {
            throw 'Unexpected role assignment pagination URL.'
        }
    } while ($next)
    $phase = if ($Scope -eq $vault) { 'vault-role' } elseif ($Scope -eq $storage) { 'storage-role' } elseif ($Scope -eq $insights) { 'insights-role' }
    else { throw 'Unexpected role assignment scope.' }
    Invoke-ChinaTemplate $phase @{ principalId = $Principal; principalType = $Type; roleDefinitionId = $Role }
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
function Get-ChinaManagedResource($Id, $Version, $AllowMissing = $false) {
    $resource = Invoke-ChinaRequest GET "$arm${Id}?api-version=$Version" -AcceptMissing $true
    if (!$resource -and $AllowMissing) { return $null }
    if (!$resource -or $resource.tags.managedBy -cne 'EPP-AliyunChina' -or $resource.tags.deployment -cne $nonce -or
        ($resource.location -replace ' ', '') -ne $Location) { throw "Missing or mismatched aliyun-21v resource: $Id." }
    return $resource
}
function Wait-ChinaManagedResource($Id, $Version) {
    Wait-ChinaOperation "Provisioning $Id" {
        $resource = Get-ChinaManagedResource $Id $Version
        if ($Id -eq $site) {
            if ($resource.properties.state -ne 'Running') { throw 'Function App not ready.' }
        } elseif ($resource.properties.provisioningState -ne 'Succeeded') { throw 'Resource not ready.' }
        return $resource
    }
}
function Assert-ChinaCoreResources($Storage, $Vault, $Plan) {
    if (($Vault -and ($Vault.properties.tenantId -ne $account.tenantId -or
            !$Vault.properties.enableRbacAuthorization -or !$Vault.properties.enablePurgeProtection)) -or
        ($Storage -and ($Storage.kind -ne 'StorageV2' -or $Storage.sku.name -ne 'Standard_LRS' -or
            !$Storage.properties.allowSharedKeyAccess -or $Storage.properties.allowBlobPublicAccess -or
            !$Storage.properties.supportsHttpsTrafficOnly -or $Storage.properties.minimumTlsVersion -ne 'TLS1_2')) -or
        ($Plan -and ($Plan.sku.name -ne 'B1' -or $Plan.sku.tier -ne 'Basic' -or
            $Plan.sku.capacity -ne 1 -or !$Plan.properties.reserved))) {
        throw 'Unexpected Key Vault, Linux App Service B1 plan, storage or Function App state.'
    }
}
$deploymentId = Get-ChinaDeploymentId
$updating = $null -ne $deploymentId
$regions = Invoke-ChinaCli appservice list-locations --sku B1 --linux-workers-enabled --subscription $SubscriptionId
if (!($regions | Where-Object { ($_.name -replace ' ', '') -eq $Location })) { throw 'Linux App Service B1 unavailable in this region.' }
$stacks = Invoke-ChinaRequest GET "$arm/providers/Microsoft.Web/locations/$Location/functionAppStacks?stackOsType=Linux&api-version=2024-04-01"
$runtimes = @($stacks.value | ForEach-Object { $_.properties.majorVersions } | ForEach-Object { $_.minorVersions } |
    ForEach-Object { $_.stackSettings.linuxRuntimeSettings })
if (!($runtimes | Where-Object {
    $_.runtimeVersion -eq 'DOTNET-ISOLATED|11.0' -and $_.appSettingsDictionary.FUNCTIONS_WORKER_RUNTIME -eq 'dotnet-isolated' -and
    '~4' -in $_.supportedFunctionsExtensionVersions -and !$_.isDeprecated -and !$_.isHidden -and
    @($_.Sku | Where-Object { $_.skuCode -eq 'Dedicated' }).Count -gt 0
})) { throw 'Linux dedicated .NET 11 isolated unavailable in this region. No runtime downgrade was performed.' }

foreach ($template in 'china-group.bicep', 'china-resources.bicep') {
    $path = Join-Path $PSScriptRoot "infra\$template"
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing China Bicep template: $template." }
    $null = & az bicep build --file $path --stdout --only-show-errors 2>$null
    if ($LASTEXITCODE -ne 0) { throw "Could not compile $template; verify the Bicep CLI installation." }
}

$buildId = [guid]::NewGuid().ToString('N')
$nonce = $deploymentId ?? $buildId
$root = Split-Path -Parent $PSScriptRoot
$zip = Join-Path $root "artifacts\dotnet\china-$buildId.zip"

function Publish-ChinaFunction {
    $plan = "$group/providers/Microsoft.Web/serverfarms/$FunctionAppName-b1"
    $legacyPlan = "$group/providers/Microsoft.Web/serverfarms/$FunctionAppName-y1"
    $site = "$group/providers/Microsoft.Web/sites/$FunctionAppName"
    $siteUrl = "$arm${site}?api-version=2024-04-01"
    $kvToken = Get-ChinaToken 'https://vault.azure.cn'
    # The local build may take several minutes. Recheck before the first write.
    if ((Get-ChinaDeploymentId) -cne $deploymentId) { throw 'Resource group changed during build.' }
    if (Invoke-ChinaRequest GET "$arm${legacyPlan}?api-version=2024-04-01" -AcceptMissing $true) {
        throw 'Existing Y1 deployment cannot be migrated automatically. Create a separate B1 deployment and validate it before switching traffic.'
    }
    $short = $nonce.Substring(0, 10)
    $old = $nonce.Substring(0, 20)
    $newNames = @("entrasms$short", "entra-sms-$short-kv", "entra-sms-$short-logs", "entra-sms-$short-insights")
    $oldNames = @("epp$old", "epp-$old", "epp-$old-logs", "epp-$old-insights")
    $paths = @('Microsoft.Storage/storageAccounts', 'Microsoft.KeyVault/vaults',
        'Microsoft.OperationalInsights/workspaces', 'Microsoft.Insights/components')
    $versions = @('2023-05-01', '2023-07-01', '2023-09-01', '2020-02-02')
    $newResources = @()
    $oldResources = @()
    for ($i = 0; $i -lt $paths.Count; $i++) {
        $newResources += Get-ChinaManagedResource "$group/providers/$($paths[$i])/$($newNames[$i])" $versions[$i] $true
        $oldResources += if ($updating) {
            Get-ChinaManagedResource "$group/providers/$($paths[$i])/$($oldNames[$i])" $versions[$i] $true
        } else { $null }
    }
    $legacyNames = @($oldResources | Where-Object { $null -ne $_ }).Count -gt 0
    if ($legacyNames -and @($newResources | Where-Object { $null -ne $_ }).Count -gt 0) {
        throw 'Both legacy and new resource names exist. Resolve the naming conflict before deploying.'
    }
    $names = if ($legacyNames) { $oldNames } else { $newNames }
    $resources = if ($legacyNames) { $oldResources } else { $newResources }
    $storageName, $vaultName = $names[0], $names[1]
    $storage, $vault, $workspace, $insights = for ($i = 0; $i -lt $paths.Count; $i++) {
        "$group/providers/$($paths[$i])/$($names[$i])"
    }
    $existingStorage, $existingVault, $existingWorkspace, $existingInsights = $resources
    $blob = "https://$storageName.blob.core.chinacloudapi.cn"
    $existingPlan = Get-ChinaManagedResource $plan '2024-04-01' $true
    $app = Get-ChinaManagedResource $site '2024-04-01' $true
    $creatingApp = $null -eq $app
    $initializingApp = $creatingApp
    Assert-ChinaCoreResources $existingStorage $existingVault $existingPlan
    if ($app -and ($app.kind -ne 'functionapp,linux' -or $app.properties.serverFarmId -ne $plan -or $app.properties.state -ne 'Running')) {
        throw 'Unexpected Key Vault, Linux App Service B1 plan, storage or Function App state.'
    }
    if ($existingInsights -and (!$existingWorkspace -or
            $existingInsights.properties.WorkspaceResourceId -ine $workspace -or
            !$existingInsights.properties.DisableLocalAuth -or
            [string]::IsNullOrWhiteSpace($existingInsights.properties.ConnectionString))) {
        throw 'Unexpected Application Insights configuration or missing workspace.'
    }
    if (!$creatingApp) {
        if (!$existingStorage -or !$existingVault -or !$existingPlan) {
            throw 'Missing resources for an existing Function App; automatic recovery is only supported before Function App creation.'
        }
        Write-Host "Updating $FunctionAppName in $ResourceGroupName (Linux App Service B1, one always-on instance)."
        $previous = (Invoke-ChinaRequest POST "$arm$site/config/appsettings/list?api-version=2024-04-01").properties
        $initializingApp = $app.properties.publicNetworkAccess -eq 'Disabled' -and $previous.Count -eq 0
        if (!$initializingApp -and ($previous.EPP_PROVIDER_NAME -cne 'aliyun-21v' -or
            $previous.AzureWebJobsStorage__blobServiceUri -ne $blob)) {
            throw 'Existing app is not the expected aliyun-21v deployment.'
        }
        if (($previous.APPLICATIONINSIGHTS_CONNECTION_STRING -and
                (!$existingInsights -or $previous.APPLICATIONINSIGHTS_CONNECTION_STRING -cne $existingInsights.properties.ConnectionString)) -or
            ($previous.APPLICATIONINSIGHTS_AUTHENTICATION_STRING -and
                $previous.APPLICATIONINSIGHTS_AUTHENTICATION_STRING -cne 'Authorization=AAD')) {
            throw 'Existing Application Insights settings differ from the managed deployment; resolve them before continuing.'
        }
    } else {
        $availability = Invoke-ChinaRequest POST "$arm$sub/providers/Microsoft.Web/checknameavailability?api-version=2024-04-01" @{
            name = $FunctionAppName; type = 'Microsoft.Web/sites'
        }
        if ($availability.nameAvailable -ne $true) { throw 'Function App name unavailable in Azure China.' }
        if ($updating) {
            Write-Host "Resuming $FunctionAppName in $ResourceGroupName (Linux App Service B1, one always-on instance)."
        } else {
            Write-Host "Creating China resources in $ResourceGroupName (Linux App Service B1, one always-on instance; continuously billed)."
            $result = Invoke-ChinaCli deployment sub create --subscription $SubscriptionId --location $Location `
                --name "epp-group-$buildId" --template-file (Join-Path $PSScriptRoot 'infra\china-group.bicep') `
                --parameters "resourceGroupName=$ResourceGroupName" "location=$Location" "deploymentId=$nonce"
            if ($result.properties.provisioningState -ne 'Succeeded' -or (Get-ChinaDeploymentId) -cne $nonce) {
                throw 'China Bicep resource group deployment did not succeed.'
            }
        }
    }
    if (!$existingWorkspace -or !$existingInsights -or !$existingStorage -or !$existingVault -or !$existingPlan) {
        Invoke-ChinaTemplate 'base' @{
            createWorkspace = !$existingWorkspace; createInsights = !$existingInsights
            createStorage = !$existingStorage; createVault = !$existingVault; createPlan = !$existingPlan
        }
    }
    $existingWorkspace ??= Wait-ChinaManagedResource $workspace '2023-09-01'
    $existingInsights ??= Wait-ChinaManagedResource $insights '2020-02-02'
    $existingStorage ??= Wait-ChinaManagedResource $storage '2023-05-01'
    $existingVault ??= Wait-ChinaManagedResource $vault '2023-07-01'
    $existingPlan ??= Wait-ChinaManagedResource $plan '2024-04-01'
    Assert-ChinaCoreResources $existingStorage $existingVault $existingPlan
    if ($existingInsights.properties.WorkspaceResourceId -ine $workspace -or
        !$existingInsights.properties.DisableLocalAuth -or
        [string]::IsNullOrWhiteSpace($existingInsights.properties.ConnectionString)) {
        throw 'Unexpected Application Insights configuration or missing connection string.'
    }
    if ($initializingApp) {
        Grant-ChinaRole $vault $operator User 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7' # Key Vault Secrets Officer
    }
    if ($creatingApp) {
        if ($null -ne (Invoke-ChinaRequest GET $siteUrl -AcceptMissing $true)) { throw 'Refusing to overwrite an existing Function App.' }
    }
    if ($creatingApp) {
        Invoke-ChinaTemplate 'site' @{ createSite = $true }
        $app = Wait-ChinaManagedResource $site '2024-04-01'
    }
    if ($app.tags.deployment -ne $nonce -or !$app.identity.principalId -or !$app.properties.httpsOnly -or
        ($creatingApp -and $app.properties.publicNetworkAccess -ne 'Disabled') -or $app.properties.defaultHostName -notmatch '^[a-z0-9-]+(?:\.[a-z0-9-]+)?\.chinacloudsites\.cn\z') {
        throw 'Unexpected Function App identity, ingress or hostname.'
    }
    $config = (Invoke-ChinaRequest GET "$arm$site/config/web?api-version=2024-04-01").properties
    if ($config.linuxFxVersion -ne 'DOTNET-ISOLATED|11.0' -or $config.alwaysOn -ne $true) {
        throw 'Unexpected Linux .NET 11 runtime or Always On configuration.'
    }
    Grant-ChinaRole $vault $app.identity.principalId ServicePrincipal '4633458b-17de-408a-b874-0445c86b69e6' # Key Vault Secrets User
    Grant-ChinaRole $storage $app.identity.principalId ServicePrincipal 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b' # Storage Blob Data Owner
    Grant-ChinaRole $insights $app.identity.principalId ServicePrincipal '3913510d-42f4-4e42-8a64-420c390055eb' # Monitoring Metrics Publisher
    $settings = @{
        FUNCTIONS_EXTENSION_VERSION = '~4'; FUNCTIONS_WORKER_RUNTIME = 'dotnet-isolated'
        APPLICATIONINSIGHTS_CONNECTION_STRING = $existingInsights.properties.ConnectionString
        APPLICATIONINSIGHTS_AUTHENTICATION_STRING = 'Authorization=AAD'
        WEBSITE_RUN_FROM_PACKAGE = '1'; WEBSITE_ENABLE_SYNC_UPDATE_SITE = 'true'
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
    if (!$creatingApp) {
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
