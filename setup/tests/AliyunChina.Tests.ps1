#Requires -Version 7.5
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$folder = Join-Path $PSScriptRoot ('china-test-' + [guid]::NewGuid().ToString('N'))
$deploy = Join-Path $folder 'setup\Deploy-AliyunChina.ps1'
$rsa = [Security.Cryptography.RSA]::Create(2048)
$parameters = @{
    SubscriptionId = [guid]::NewGuid(); ResourceGroupName = 'china-test'; Location = 'chinaeast2'; FunctionAppName = 'test-epp'
    GlobalTenantId = [guid]::NewGuid(); GlobalTokenVersion = '2'; GlobalAudience = [guid]::NewGuid().ToString()
    EncryptionKeyId = [guid]::NewGuid(); DecryptionKeyPem = ConvertTo-SecureString $rsa.ExportPkcs8PrivateKeyPem() -AsPlainText -Force
    AliyunAccessKeyId = ConvertTo-SecureString 'fake-identity' -AsPlainText -Force
    AliyunAccessKeySecret = ConvertTo-SecureString 'fake-secret' -AsPlainText -Force
    SmsSignName = '测试'; SmsTemplateCode = 'template'
}
$rsa.Dispose()
$testSubscriptionId = $parameters.SubscriptionId
$testResourceGroupName = $parameters.ResourceGroupName
$tenant = [guid]::NewGuid().ToString()
$operatorId = [guid]::NewGuid().ToString()
function Reset-State {
    $script:state = @{
        region = 'China East 2'; publishError = $false; cloud = 'AzureChinaCloud'; version = 'DOTNET-ISOLATED|11.0'; probe = 401; exists = $false; writes = 0
        sites = @{}; settings = @{}; ingress = @(); uploaded = $false; synced = $false; resolved = 0
        cli = @(); secrets = @(); vault = @{}; omitMarker = $false; resolvedVersion = $null
        deprecated = $false; worker = 'dotnet-isolated'; extension = '~4'; dedicated = $true; failPattern = ''
        insightsMissingConnection = $false; mutations = 0; failRole = ''; failBicep = $false; failAfterSite = $false
        reads = @{}; nameAvailable = $true
    }
}
function Assert($Value, $Message) { if (!$Value) { throw $Message } }
function Expect-Failure([scriptblock] $Action, $Pattern) {
    try { & $Action } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected failure: $Pattern"
}
function Start-Sleep { }
function Invoke-MockDeploymentResource($Path, $Data) {
    $result = Invoke-WebRequest -Method PUT -Uri "https://management.chinacloudapi.cn${Path}?api-version=test" `
        -Token (ConvertTo-SecureString 'fake-token' -AsPlainText -Force) -MaximumRedirection 0 `
        -Body (ConvertTo-Json -InputObject $Data -Depth 20 -Compress)
    if ($result.StatusCode -notin 200, 201, 202, 204) { throw 'Mock Bicep deployment failed.' }
}
function az {
    $script:LASTEXITCODE = 0
    $state.cli += ($args -join ' ')
    switch ($args[1]) {
        'build' {
            Assert ($args[0] -eq 'bicep' -and $args -contains '--stdout' -and
                (Test-Path -LiteralPath $args[$args.IndexOf('--file') + 1])) 'Expected a local Bicep compile.'
            if ($state.failBicep) { $script:LASTEXITCODE = 1; return }
            '{}'
        }
        'show' { @{ environmentName = $state.cloud; id = $parameters.SubscriptionId; tenantId = $tenant; user = @{ type = 'user' } } | ConvertTo-Json }
        'list-locations' {
            Assert ($args[0] -eq 'appservice' -and $args -contains 'B1' -and
                $args -contains '--linux-workers-enabled') 'App Service preflight must target Linux B1.'
            @{ name = $state.region } | ConvertTo-Json
        }
        'deployment' {
            Assert ($args[3] -eq 'config-zip' -and (Test-Path -LiteralPath $args[($args.IndexOf('--src') + 1)])) 'Missing deployment ZIP.'
            if ($state.publishError) { $script:LASTEXITCODE = 1; return }
            $state.uploaded = $true
            '{}'
        }
        { $_ -in @('sub', 'group') } {
            $values = @{}
            $start = $args.IndexOf('--parameters') + 1
            for ($i = $start; $i -lt $args.Count -and !$args[$i].StartsWith('--'); $i++) {
                $parts = $args[$i].Split('=', 2)
                $values[$parts[0]] = $parts[1]
            }
            $template = $args[$args.IndexOf('--template-file') + 1]
            Assert (Test-Path -LiteralPath $template) 'Missing Bicep template.'
            $group = "/subscriptions/$testSubscriptionId/resourceGroups/$testResourceGroupName"
            $base = @{ location = $values.location; tags = @{ managedBy = 'EPP-AliyunChina'; deployment = $values.deploymentId } }
            try {
                if ($args[1] -eq 'sub') {
                    Assert ($template.EndsWith('china-group.bicep')) 'Expected resource group Bicep.'
                    Invoke-MockDeploymentResource $group $base
                } else {
                    Assert ($template.EndsWith('china-resources.bicep') -and $args -contains 'Incremental') 'Expected incremental resource Bicep.'
                    if ($values.legacyNames -eq 'true') {
                        $suffix = $values.deploymentId.Substring(0, 20)
                        $names = @("epp$suffix", "epp-$suffix", "epp-$suffix-logs", "epp-$suffix-insights")
                    } else {
                        Assert ($values.legacyNames -eq 'false') 'Missing naming convention.'
                        $suffix = $values.deploymentId.Substring(0, 10)
                        $names = @("entrasms$suffix", "entra-sms-$suffix-kv", "entra-sms-$suffix-logs", "entra-sms-$suffix-insights")
                    }
                    $storage = "$group/providers/Microsoft.Storage/storageAccounts/$($names[0])"
                    $vault = "$group/providers/Microsoft.KeyVault/vaults/$($names[1])"
                    $workspace = "$group/providers/Microsoft.OperationalInsights/workspaces/$($names[2])"
                    $insights = "$group/providers/Microsoft.Insights/components/$($names[3])"
                    switch ($values.phase) {
                        'base' {
                            if ($values.createWorkspace -eq 'true') {
                                Invoke-MockDeploymentResource $workspace ($base + @{ properties = @{ sku = @{ name = 'PerGB2018' }; retentionInDays = 30 } })
                            }
                            if ($values.createInsights -eq 'true') {
                                Invoke-MockDeploymentResource $insights ($base + @{ kind = 'web'; properties = @{
                                    WorkspaceResourceId = $workspace; DisableLocalAuth = $true
                                } })
                            }
                            if ($values.createStorage -eq 'true') {
                                Invoke-MockDeploymentResource $storage ($base + @{ kind = 'StorageV2'; sku = @{ name = 'Standard_LRS' }; properties = @{
                                    allowBlobPublicAccess = $false; allowSharedKeyAccess = $true; minimumTlsVersion = 'TLS1_2'; supportsHttpsTrafficOnly = $true
                                } })
                            }
                            if ($values.createVault -eq 'true') {
                                Invoke-MockDeploymentResource $vault ($base + @{ properties = @{
                                    tenantId = $tenant; enableRbacAuthorization = $true; enablePurgeProtection = $true
                                } })
                            }
                            if ($values.createPlan -eq 'true') {
                                Invoke-MockDeploymentResource "$group/providers/Microsoft.Web/serverfarms/test-epp-b1" ($base + @{
                                    kind = 'linux'; sku = @{ name = 'B1'; tier = 'Basic'; capacity = 1 }; properties = @{ reserved = $true }
                                })
                            }
                        }
                        'site' {
                            if ($values.createSite -eq 'true') {
                                Invoke-MockDeploymentResource "$group/providers/Microsoft.Web/sites/test-epp" ($base + @{
                                    kind = 'functionapp,linux'; identity = @{ type = 'SystemAssigned' }; properties = @{
                                        serverFarmId = "$group/providers/Microsoft.Web/serverfarms/test-epp-b1"
                                        httpsOnly = $true; publicNetworkAccess = 'Disabled'
                                        siteConfig = @{ linuxFxVersion = 'DOTNET-ISOLATED|11.0'; alwaysOn = $true }
                                    }
                                })
                                if ($state.failAfterSite) { throw 'Mock deployment failed after creating the site.' }
                            }
                        }
                        { $_ -in 'vault-role', 'storage-role', 'insights-role' } {
                            if ($values.roleDefinitionId -eq $state.failRole) { throw 'Mock role deployment failed.' }
                            $scope = switch ($values.phase) { 'vault-role' { $vault } 'storage-role' { $storage } 'insights-role' { $insights } }
                            Invoke-MockDeploymentResource "$scope/providers/Microsoft.Authorization/roleAssignments/$([guid]::NewGuid())" @{
                                properties = @{
                                    roleDefinitionId = "/subscriptions/$testSubscriptionId/providers/Microsoft.Authorization/roleDefinitions/$($values.roleDefinitionId)"
                                    principalId = $values.principalId; principalType = $values.principalType
                                }
                            }
                        }
                        default { throw 'Unexpected Bicep deployment phase.' }
                    }
                }
            } catch { $script:LASTEXITCODE = 1; return }
            @{ properties = @{ provisioningState = 'Succeeded' } } | ConvertTo-Json -Depth 10
        }
        'signed-in-user' { @{ id = $operatorId } | ConvertTo-Json }
        'get-access-token' { @{ subscription = $parameters.SubscriptionId; tenant = $tenant; accessToken = 'fake-token' } | ConvertTo-Json }
        default { throw 'Unexpected az operation.' }
    }
}
function Reply($Data, $Code = 200) { @{ StatusCode = $Code; Content = ConvertTo-Json -InputObject $Data -Depth 20 } }
function Invoke-WebRequest {
    param([uri]$Uri, $Method, $Authentication, $Token, $Body, $Headers, $ContentType, $MaximumRedirection, [switch]$SkipHttpErrorCheck, $TimeoutSec)
    Assert ($MaximumRedirection -eq 0) 'Redirects must be disabled.'
    if ($Uri.Host -eq 'test-epp.chinacloudsites.cn') {
        Assert (!$Token -and $Body -ceq '{}' -and $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/api/SendOtp') 'Invalid anonymous probe.'
        return Reply @{} $state.probe
    }
    Assert ($Token -is [securestring]) 'Expected in-memory Azure authorization.'
    $path = $Uri.AbsolutePath
    if ($path.EndsWith('/functionAppStacks')) {
        Assert ($Uri.Query -match 'stackOsType=Linux') 'Expected regional Linux runtime query.'
        return Reply @{ value = @(@{ properties = @{ majorVersions = @(@{ minorVersions = @(@{ stackSettings = @{
            linuxRuntimeSettings = @{ runtimeVersion = $state.version; isDeprecated = $state.deprecated
                appSettingsDictionary = @{ FUNCTIONS_WORKER_RUNTIME = $state.worker }
                supportedFunctionsExtensionVersions = @($state.extension)
                Sku = @(@{ skuCode = $(if ($state.dedicated) { 'Dedicated' } else { 'FC1' }) }) }
        } }) }) } }) }
    }
    if ($path.EndsWith('/checknameavailability')) { return Reply @{ nameAvailable = $state.nameAvailable } }
    if ($Method -eq 'GET') {
        if (!$state.reads.ContainsKey($path)) { $state.reads[$path] = 0 }
        $state.reads[$path]++
    }
    if ($Method -ne 'GET') { $state.writes++ }
    if ($Method -in 'PUT', 'PATCH', 'DELETE') { $state.mutations++ }
    if ($Uri.Host.EndsWith('.vault.azure.cn')) {
        if ($Method -eq 'GET') {
            if (!$state.vault.ContainsKey($path)) { return Reply @{} 404 }
            return Reply $state.vault[$path]
        }
        $value = ($Body | ConvertFrom-Json).value
        $state.secrets += $value
        $version = if ($state.vault.ContainsKey($path)) { 'c' * 32 } else { 'a' * 32 }
        $state.vault[$path] = @{ id = $Uri.GetLeftPart('Path') + '/' + $version; value = $value; attributes = @{ enabled = $true } }
        return Reply @{ id = $state.vault[$path].id }
    }
    Assert ($Body -notmatch 'fake-identity|fake-secret|PRIVATE KEY') 'Secret sent outside Key Vault.'
    Assert ($Uri.Host -eq 'management.chinacloudapi.cn') 'Unexpected ARM host.'
    if ($Method -eq 'PUT' -and $state.failPattern -and $path -match $state.failPattern) { return Reply @{} 409 }
    if ($Method -eq 'GET' -and $path.EndsWith('/roleAssignments')) {
        $scope = $path.Substring(0, $path.Length - '/providers/Microsoft.Authorization/roleAssignments'.Length)
        return Reply @{ value = @($state.sites.Values | Where-Object { $_.properties.scope -eq $scope }) }
    }
    if ($path.EndsWith('/config/appsettings')) { $state.settings = ($Body | ConvertFrom-Json -AsHashtable -DateKind String).properties; return Reply @{} }
    if ($path.EndsWith('/config/appsettings/list')) { return Reply @{ properties = $state.settings } }
    if ($path.EndsWith('/config/web')) {
        return Reply @{ properties = $state.sites[$path.Substring(0, $path.Length - '/config/web'.Length)].properties.siteConfig }
    }
    if ($path.EndsWith('/refresh')) { return Reply @{} }
    if ($path -match '/configreferences/appsettings/(.+)$') {
        $state.resolved++
        return Reply @{ properties = @{ status = 'Resolved'; reference = $state.settings[$Matches[1]]; secretVersion = if ($state.resolvedVersion) { $state.resolvedVersion } else { $state.settings[$Matches[1]].Substring($state.settings[$Matches[1]].Length - 33, 32) } } }
    }
    if ($path.EndsWith('/syncfunctiontriggers')) { $state.synced = $true; return Reply @{} }
    if ($path.EndsWith('/functions/SendOtp')) { return Reply @{ name = 'test-epp/SendOtp' } }
    if ($Method -eq 'GET') {
        if ($state.sites.ContainsKey($path)) { return Reply $state.sites[$path] }
        if ($state.exists) { return Reply @{ id = 'existing' } }
        return Reply @{} 404
    }
    $data = $Body | ConvertFrom-Json -AsHashtable
    if ($path -match '/providers/Microsoft.Authorization/roleAssignments/') {
        $data.properties.scope = $path.Substring(0, $path.LastIndexOf('/providers/Microsoft.Authorization/roleAssignments/'))
    }
    if ($path -match '/providers/Microsoft.Insights/components/[^/]+$' -and !$state.insightsMissingConnection) {
        $data.properties.ConnectionString = 'InstrumentationKey=00000000-0000-0000-0000-000000000001;IngestionEndpoint=https://chinaeast2.in.applicationinsights.azure.cn/'
    }
    if ($path.EndsWith('/sites/test-epp')) {
        $state.ingress += $data.properties.publicNetworkAccess
        if ($Method -eq 'PATCH') {
            if ($data.properties.publicNetworkAccess -eq 'Enabled') { Assert ($state.resolved -eq 3) 'Ingress opened before secret checks.' }
            $state.sites[$path].properties.publicNetworkAccess = $data.properties.publicNetworkAccess
            return Reply @{}
        }
        $data.properties.state = 'Running'; $data.properties.defaultHostName = 'test-epp.chinacloudsites.cn'
        $data.identity.principalId = [guid]::NewGuid()
    } else { $data.properties ??= @{}; $data.properties.provisioningState = 'Succeeded' }
    $state.sites[$path] = $data
    return Reply @{}
}
try {
    $null = New-Item -ItemType Directory -Path (Join-Path $folder 'setup')
    Copy-Item (Join-Path $PSScriptRoot '..\Deploy-AliyunChina.ps1') $deploy
    Copy-Item (Join-Path $PSScriptRoot '..\infra') (Join-Path $folder 'setup\infra') -Recurse
    @'
param([switch]$China, $OutputPath)
if (!$China) { throw 'Missing -China.' }
$null = New-Item -ItemType Directory -Path (Split-Path $OutputPath) -Force
$archive = [IO.Compression.ZipFile]::Open($OutputPath, 'Create')
try {
    foreach ($name in 'aliyun-21v.json','host.json','dotnet.dll','worker.config.json') {
        if ($state.omitMarker -and $name -eq 'aliyun-21v.json') { continue }
        $stream = $archive.CreateEntry($name).Open()
        $stream.WriteByte(42); $stream.Dispose()
    }
} finally { $archive.Dispose() }
'@ | Set-Content (Join-Path $folder 'package-dotnet.ps1')
    Reset-State
    Expect-Failure { & $deploy @parameters } 'ApproveDeployment'
    $state.cloud = 'AzureCloud'
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'AzureChinaCloud'
    $state.cloud = 'AzureChinaCloud'; $state.exists = $true
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Not a managed'
    $state.exists = $false; $state.region = 'China North'
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Linux App Service B1 unavailable'
    $state.region = 'China East 2'; $state.version = 'DOTNET-ISOLATED|10.0'
    Expect-Failure { & $deploy @parameters -ApproveDeployment } '11 isolated'
    $state.version = 'DOTNET-ISOLATED|11.0'; $state.omitMarker = $true
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'aliyun-21v.json'
    Assert ($state.writes -eq 0) 'Preflight failure wrote cloud resources.'
    foreach ($property in 'deprecated', 'worker', 'extension', 'dedicated') {
        Reset-State
        $state[$property] = switch ($property) { deprecated { $true } worker { 'dotnet' } extension { '~3' } dedicated { $false } }
        Expect-Failure { & $deploy @parameters -ApproveDeployment } '11 isolated unavailable'
        Assert ($state.writes -eq 0) 'Unsupported Linux runtime wrote cloud resources.'
    }
    Reset-State
    $state.failBicep = $true
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Could not compile'
    Assert ($state.writes -eq 0) 'Bicep compilation failure must occur before resource writes.'
    Reset-State
    $state.nameAvailable = $false
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Function App name unavailable'
    Assert ($state.mutations -eq 0) 'Unavailable Function App name must not create resources.'
    Reset-State
    $output = & $deploy @parameters -ApproveDeployment *>&1 | Out-String
    $plan = $state.sites[($state.sites.Keys -like '*/serverfarms/*')[0]]
    Assert ($plan.sku.name -eq 'B1' -and $plan.sku.tier -eq 'Basic' -and $plan.sku.capacity -eq 1 -and
        $plan.properties.reserved -and $state.uploaded -and $state.synced) 'Expected single-instance Linux B1 ZIP publishing and indexing.'
    $site = $state.sites[($state.sites.Keys -like '*/sites/test-epp')[0]]
    Assert ($site.kind -eq 'functionapp,linux' -and !$site.properties.ContainsKey('functionAppConfig') -and
        $site.properties.siteConfig.linuxFxVersion -eq 'DOTNET-ISOLATED|11.0' -and
        $site.properties.siteConfig.alwaysOn) 'Expected always-on Linux site without Flex configuration.'
    Assert ($state.settings.WEBSITE_RUN_FROM_PACKAGE -eq '1' -and $state.settings.FUNCTIONS_WORKER_RUNTIME -eq 'dotnet-isolated' -and
        $state.settings.FUNCTIONS_EXTENSION_VERSION -eq '~4') 'Missing Linux runtime/package settings.'
    $workspacePath = @($state.sites.Keys | Where-Object { $_ -match '/providers/Microsoft.OperationalInsights/workspaces/[^/]+$' })[0]
    $insightsPath = @($state.sites.Keys | Where-Object { $_ -match '/providers/Microsoft.Insights/components/[^/]+$' })[0]
    $suffix = $site.tags.deployment.Substring(0, 10)
    Assert ($workspacePath.EndsWith("/entra-sms-$suffix-logs") -and $insightsPath.EndsWith("/entra-sms-$suffix-insights") -and
        @($state.sites.Keys | Where-Object { $_ -like "*/storageAccounts/entrasms$suffix" }).Count -eq 1 -and
        @($state.sites.Keys | Where-Object { $_ -like "*/vaults/entra-sms-$suffix-kv" }).Count -eq 1) 'Unexpected new resource names.'
    $insights = $state.sites[$insightsPath]
    $metricsRolePath = @($state.sites.Keys | Where-Object {
        $_ -like "$insightsPath/providers/Microsoft.Authorization/roleAssignments/*"
    })[0]
    Assert ($workspacePath -and $insightsPath -and $insights.properties.WorkspaceResourceId -eq $workspacePath -and
        $insights.properties.DisableLocalAuth -and $state.sites[$workspacePath].properties.retentionInDays -eq 30) 'Missing workspace-based, Entra-only monitoring.'
    Assert ($state.settings.APPLICATIONINSIGHTS_CONNECTION_STRING -ceq $insights.properties.ConnectionString -and
        $state.settings.APPLICATIONINSIGHTS_AUTHENTICATION_STRING -ceq 'Authorization=AAD' -and
        $state.sites[$metricsRolePath].properties.principalId -eq $site.identity.principalId -and
        $state.sites[$metricsRolePath].properties.roleDefinitionId -match '/3913510d-42f4-4e42-8a64-420c390055eb$') 'Missing monitoring connection or identity role.'
    Assert (!$state.settings.ContainsKey('WEBSITE_CONTENTSHARE') -and
        !$state.settings.ContainsKey('WEBSITE_CONTENTAZUREFILECONNECTIONSTRING') -and
        ($state.sites.Keys -like '*/fileServices/default/shares/test-epp').Count -eq 0) 'Linux deployment must not use a Windows content share.'
    Assert ($state.ingress -join ',' -eq 'Disabled,Enabled') 'Unexpected ingress sequence.'
    Assert ($state.secrets.Count -eq 3 -and $state.secrets -contains 'fake-secret') 'Missing secrets.'
    Assert ((($state.cli -join ' ') + $output) -notmatch 'fake-identity|fake-secret|PRIVATE KEY|fake-token|fake-storage-key') 'Secret in CLI or logs.'
    Assert ($state.settings.EPP_GLOBAL_AUDIENCE -ceq $parameters.GlobalAudience -and $state.settings.EPP_PROVIDER_NAME -ceq 'aliyun-21v') 'Wrong trust settings.'
    Assert ($state.settings.EPP_DECRYPTION_KEY_PEM -match '\.vault\.azure\.cn/secrets/epp-decryption-key-pem/[a-f0-9]{32}\)$') 'Unversioned secret.'
    $count = $state.sites.Count
    $state.settings.CUSTOM_SETTING = 'preserve'
    $state.resolved = 0; $state.uploaded = $state.synced = $false
    $state.reads = @{}
    $update = $parameters.Clone()
    $update.SmsTemplateCode = 'updated'
    $update.AliyunAccessKeySecret = ConvertTo-SecureString 'rotated-secret' -AsPlainText -Force
    $output = & $deploy @update -ApproveDeployment *>&1 | Out-String
    Assert ($state.sites.Count -eq $count -and $state.uploaded -and $state.synced) 'Update must republish without creating resources or grants.'
    foreach ($path in @($workspacePath, $insightsPath) + @($state.sites.Keys | Where-Object {
        $_ -match '/providers/Microsoft\.(Storage/storageAccounts|KeyVault/vaults|Web/serverfarms)/[^/]+$'
    })) {
        Assert ($state.reads[$path] -eq 1) "Existing resource should be read once: $path"
    }
    Assert ($state.settings.CUSTOM_SETTING -eq 'preserve' -and $state.settings.ALIYUN_SMS_TEMPLATE_CODE -eq 'updated') 'Settings merge failed.'
    Assert ($state.secrets.Count -eq 4 -and $state.settings.ALIBABA_CLOUD_ACCESS_KEY_SECRET.EndsWith('/' + ('c' * 32) + ')')) 'Only the changed credential should rotate.'
    Assert ($output -notmatch 'rotated-secret|PRIVATE KEY' -and ($state.ingress -join ',') -eq 'Disabled,Enabled,Disabled,Enabled') 'Unsafe update.'
    $state.resolved = 0; $state.uploaded = $false
    $state.settings.Timestamp = '2026-12-22T11:00:00Z'
    $null = & $deploy @update -ApproveDeployment 6>$null
    Assert ($state.uploaded -and $state.secrets.Count -eq 4 -and $state.settings.Timestamp -ceq '2026-12-22T11:00:00Z') 'Identical redeploy changed secrets or custom settings.'
    $state.settings.APPLICATIONINSIGHTS_CONNECTION_STRING = 'external-connection'
    $mutations = $state.mutations
    Expect-Failure { & $deploy @update -ApproveDeployment } 'Existing Application Insights settings differ'
    Assert ($state.mutations -eq $mutations -and $state.settings.APPLICATIONINSIGHTS_CONNECTION_STRING -eq 'external-connection') 'Custom monitoring must not be overwritten.'
    $state.settings.APPLICATIONINSIGHTS_CONNECTION_STRING = $insights.properties.ConnectionString
    $state.settings.APPLICATIONINSIGHTS_AUTHENTICATION_STRING = 'Authorization=Other'
    Expect-Failure { & $deploy @update -ApproveDeployment } 'Existing Application Insights settings differ'
    Assert ($state.mutations -eq $mutations) 'Custom monitoring authentication must not be overwritten.'
    $state.settings.APPLICATIONINSIGHTS_AUTHENTICATION_STRING = 'Authorization=AAD'
    $insights.properties.DisableLocalAuth = $false
    Expect-Failure { & $deploy @update -ApproveDeployment } 'Unexpected Application Insights configuration'
    Assert ($state.mutations -eq $mutations) 'Unexpected monitoring configuration must block writes.'
    $insights.properties.DisableLocalAuth = $true
    $state.settings.Remove('APPLICATIONINSIGHTS_CONNECTION_STRING')
    $state.settings.Remove('APPLICATIONINSIGHTS_AUTHENTICATION_STRING')
    $state.sites.Remove($workspacePath)
    $state.sites.Remove($insightsPath)
    $state.sites.Remove($metricsRolePath)
    $state.resolved = 0
    $null = & $deploy @update -ApproveDeployment 6>$null
    Assert ($state.sites.ContainsKey($workspacePath) -and $state.sites.ContainsKey($insightsPath) -and
        $state.settings.APPLICATIONINSIGHTS_CONNECTION_STRING -eq $state.sites[$insightsPath].properties.ConnectionString -and
        $state.settings.APPLICATIONINSIGHTS_AUTHENTICATION_STRING -eq 'Authorization=AAD' -and
        @($state.sites.Keys | Where-Object { $_ -like "$insightsPath/providers/Microsoft.Authorization/roleAssignments/*" }).Count -eq 1 -and
        [object]::ReferenceEquals($site, $state.sites[($state.sites.Keys -like '*/sites/test-epp')[0]])) 'Legacy deployment must gain monitoring without replacing the app.'
    $planPath = @($state.sites.Keys | Where-Object { $_ -match '/serverfarms/test-epp-b1$' })[0]
    $legacyPlanPath = $planPath -replace '-b1$', '-y1'
    $state.sites[$legacyPlanPath] = @{ sku = @{ name = 'Y1'; tier = 'Dynamic' } }
    $writes = $state.writes
    Expect-Failure { & $deploy @update -ApproveDeployment } 'Existing Y1 deployment cannot be migrated automatically'
    Assert ($state.writes -eq $writes -and $state.sites.ContainsKey($planPath)) 'Legacy Y1 must block deployment before writes.'
    $state.sites.Remove($legacyPlanPath)
    $site.properties.siteConfig.alwaysOn = $false
    $mutations = $state.mutations
    Expect-Failure { & $deploy @update -ApproveDeployment } 'Always On configuration'
    Assert ($state.mutations -eq $mutations) 'An app with Always On disabled must not be updated.'
    $site.properties.siteConfig.alwaysOn = $true
    $plan.sku.capacity = 2
    Expect-Failure { & $deploy @update -ApproveDeployment } 'Linux App Service B1'
    Assert ($state.mutations -eq $mutations) 'An unexpected worker count must block the update.'
    $plan.sku.capacity = 1
    $state.sites.Remove($planPath)
    $writes = $state.writes
    Expect-Failure { & $deploy @update -ApproveDeployment } 'automatic recovery is only supported before Function App creation'
    Assert ($state.writes -eq $writes) 'Recovery must not recreate dependencies of an existing Function App.'
    $state.sites[$planPath] = $plan
    $plan.sku.name = 'FC1'
    $writes = $state.writes
    Expect-Failure { & $deploy @update -ApproveDeployment } 'Unexpected Key Vault, Linux App Service B1'
    Assert ($state.writes -eq $writes) 'Must not convert an existing Flex plan.'
    $plan.sku.name = 'B1'
    $plan.tags.deployment = 'foreign'
    $writes = $state.writes
    Expect-Failure { & $deploy @update -ApproveDeployment } 'mismatched'
    Assert ($state.writes -eq $writes) 'Mismatched resource must block all writes.'
    Reset-State
    $deployment = '0123456789abcdef0123456789abcdef'
    $groupPath = "/subscriptions/$testSubscriptionId/resourceGroups/$testResourceGroupName"
    $tags = @{ managedBy = 'EPP-AliyunChina'; deployment = $deployment }
    $state.sites[$groupPath] = @{ location = 'chinaeast2'; tags = $tags }
    $legacyWorkspace = "$groupPath/providers/Microsoft.OperationalInsights/workspaces/epp-$($deployment.Substring(0, 20))-logs"
    $state.sites[$legacyWorkspace] = @{ location = 'chinaeast2'; tags = $tags; properties = @{ retentionInDays = 30 } }
    $retainedWorkspace = $state.sites[$legacyWorkspace]
    $null = & $deploy @parameters -ApproveDeployment 6>$null
    Assert ([object]::ReferenceEquals($retainedWorkspace, $state.sites[$legacyWorkspace]) -and $state.uploaded -and
        @($state.sites.Keys | Where-Object { $_ -like "*/storageAccounts/epp$($deployment.Substring(0, 20))" }).Count -eq 1 -and
        ($state.cli -join ' ') -match 'legacyNames=true') 'Legacy partial deployment must retain its naming convention.'
    $count = $state.sites.Count
    $state.resolved = 0
    $null = & $deploy @parameters -ApproveDeployment 6>$null
    Assert ($state.sites.Count -eq $count -and $state.secrets.Count -eq 3) 'Legacy redeployment must reuse existing resources.'
    $newWorkspace = "$groupPath/providers/Microsoft.OperationalInsights/workspaces/entra-sms-$($deployment.Substring(0, 10))-logs"
    $state.sites[$newWorkspace] = $retainedWorkspace
    $writes = $state.writes
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Both legacy and new resource names exist'
    Assert ($state.writes -eq $writes) 'Mixed naming conventions must block writes.'
    foreach ($failure in '/workspaces/[^/]+$', '/components/[^/]+$', '/storageAccounts/[^/]+$', '/vaults/[^/]+$', '/serverfarms/test-epp-b1$', '/sites/test-epp$') {
        Reset-State
        $state.failPattern = $failure
        Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Azure CLI failed'
        $retained = $state.sites.Clone()
        $state.failPattern = ''
        $output = & $deploy @parameters -ApproveDeployment *>&1 | Out-String
        Assert ($output -match 'Resuming' -and $state.uploaded -and $state.synced) 'Partial deployment did not resume and publish.'
        foreach ($path in $retained.Keys) {
            Assert ([object]::ReferenceEquals($retained[$path], $state.sites[$path])) 'Recovery replaced an existing resource or role assignment.'
        }
        Assert (($state.sites.Keys -like '*/roleAssignments/*').Count -eq 4) 'Recovery duplicated or omitted role grants.'
        Assert ($state.ingress -join ',' -eq 'Disabled,Enabled') 'Recovery opened ingress before verification.'
        $count = $state.sites.Count; $state.resolved = 0; $state.uploaded = $false
        $null = & $deploy @parameters -ApproveDeployment 6>$null
        Assert ($state.uploaded -and $state.sites.Count -eq $count -and $state.secrets.Count -eq 3) 'Recovered deployment was not idempotent.'
    }
    foreach ($role in 'site', '4633458b-17de-408a-b874-0445c86b69e6', 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b', '3913510d-42f4-4e42-8a64-420c390055eb') {
        Reset-State
        if ($role -eq 'site') { $state.failAfterSite = $true } else { $state.failRole = $role }
        Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Azure CLI failed'
        $sitePath = @($state.sites.Keys | Where-Object { $_ -match '/sites/test-epp$' })[0]
        $partialSite = $state.sites[$sitePath]
        Assert ($partialSite -and $partialSite.properties.publicNetworkAccess -eq 'Disabled' -and !$state.uploaded) 'Role failure must leave the new app closed.'
        $state.failRole = ''; $state.failAfterSite = $false
        $null = & $deploy @parameters -ApproveDeployment 6>$null
        Assert ([object]::ReferenceEquals($partialSite, $state.sites[$sitePath]) -and $state.uploaded -and
            ($state.sites.Keys -like '*/roleAssignments/*').Count -eq 4) 'Retry must finish role grants without replacing the app.'
    }
    Reset-State
    $state.failPattern = '/serverfarms/test-epp-b1$'
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Azure CLI failed'
    $state.failPattern = ''
    $storage = $state.sites[@($state.sites.Keys | Where-Object { $_ -match '/storageAccounts/[^/]+$' })[0]]
    $deployment = $storage.tags.deployment
    $storage.tags.deployment = 'foreign'
    $writes = $state.writes
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'mismatched'
    Assert ($state.writes -eq $writes) 'Recovery wrote resources before ownership validation.'
    $storage.tags.deployment = $deployment
    $storage.properties.allowSharedKeyAccess = $false
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Unexpected Key Vault, Linux App Service B1'
    Assert ($state.writes -eq $writes) 'Recovery wrote resources before configuration validation.'
    Reset-State
    $state.insightsMissingConnection = $true
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'missing connection string'
    Assert (!$state.uploaded -and !$state.synced) 'Missing monitoring connection must block publishing.'
    Reset-State
    $state.resolvedVersion = 'b' * 32
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Unresolved version'
    Assert ($state.ingress -join ',' -eq 'Disabled' -and !$state.synced) 'Version mismatch opened ingress.'
    Reset-State
    $state.publishError = $true
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'Azure CLI failed'
    Assert ($state.ingress -join ',' -eq 'Disabled,Enabled,Disabled' -and !$state.synced) 'Failed ZIP publishing did not close ingress.'
    Reset-State
    $state.probe = 200
    $parameters.GlobalTokenVersion = '1'
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'v1 audience'
    $parameters.GlobalAudience = 'api://example.com/test/'
    Expect-Failure { & $deploy @parameters -SmsProduct verification -ApproveDeployment } 'Expected anonymous POST 401'
    Assert ($state.settings.EPP_GLOBAL_AUDIENCE -ceq 'api://example.com/test/' -and
        $state.settings.EPP_PROVIDER_SMS_ENDPOINT -ceq 'https://dypnsapi.aliyuncs.com/') 'Incorrect v1 or verification configuration.'
    Assert ($state.ingress -join ',' -eq 'Disabled,Enabled,Disabled') 'Probe failure left ingress open.'
    Copy-Item (Join-Path $PSScriptRoot '..\..\package-dotnet.ps1') (Join-Path $folder 'package-dotnet.ps1') -Force
    function dotnet {
        $script:LASTEXITCODE = 0
        $state.publishArguments = @($args)
        $stage = $args[($args.IndexOf('--output') + 1)]
        foreach ($name in 'host.json', 'dotnet.dll', 'dotnet.runtimeconfig.json', 'worker.config.json', 'extensions.json') {
            Set-Content -LiteralPath (Join-Path $stage $name) -Value '{}'
        }
        $null = New-Item -ItemType Directory -Path (Join-Path $stage '.azurefunctions')
    }
    foreach ($china in $false, $true) {
        $zip = Join-Path $folder "package-$china.zip"
        $null = & (Join-Path $folder 'package-dotnet.ps1') -China:$china -OutputPath $zip
        $publishArguments = $state.publishArguments
        Assert ($publishArguments[($publishArguments.IndexOf('--runtime') + 1)] -eq 'linux-x64' -and
            $publishArguments -contains "-p:AliyunChina=$china") "Package runtime or China compilation flag mismatch: $($publishArguments -join ' ')"
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        try { Assert (($null -ne $archive.GetEntry('aliyun-21v.json')) -eq $china) 'Wrong China package marker.' }
        finally { $archive.Dispose() }
    }
    Write-Host 'Aliyun China deployment tests passed.'
} finally { if (Test-Path $folder) { Remove-Item -LiteralPath $folder -Recurse -Force } }
