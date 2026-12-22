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
$tenant = [guid]::NewGuid().ToString()
function Reset-State {
    $script:state = @{
        region = 'China East 2'; publishError = $false; cloud = 'AzureChinaCloud'; version = '11.0'; probe = 401; exists = $false; writes = 0
        sites = @{}; settings = @{}; ingress = @(); uploaded = $false; synced = $false; resolved = 0
        cli = @(); secrets = @(); vault = @{}; omitMarker = $false; resolvedVersion = $null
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
function az {
    $script:LASTEXITCODE = 0
    $state.cli += ($args -join ' ')
    switch ($args[1]) {
        'show' { @{ environmentName = $state.cloud; id = $parameters.SubscriptionId; tenantId = $tenant; user = @{ type = 'user' } } | ConvertTo-Json }
        'list-flexconsumption-locations' { @{ name = $state.region } | ConvertTo-Json }
        'list-flexconsumption-runtimes' { @{ version = $state.version } | ConvertTo-Json }
        'deployment' {
            Assert ($args[3] -eq 'config-zip' -and (Test-Path -LiteralPath $args[($args.IndexOf('--src') + 1)])) 'Missing deployment ZIP.'
            if ($state.publishError) { $script:LASTEXITCODE = 1; return }
            $state.uploaded = $true
            '{}'
        }
        'signed-in-user' { @{ id = [guid]::NewGuid() } | ConvertTo-Json }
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
    if ($path.EndsWith('/checknameavailability')) { return Reply @{ nameAvailable = $true } }
    if ($Method -ne 'GET') { $state.writes++ }
    if ($Uri.Host.EndsWith('.vault.azure.cn')) {
        if ($Method -eq 'GET') { return Reply $state.vault[$path] }
        $value = ($Body | ConvertFrom-Json).value
        $state.secrets += $value
        $version = if ($state.vault.ContainsKey($path)) { 'c' * 32 } else { 'a' * 32 }
        $state.vault[$path] = @{ id = $Uri.GetLeftPart('Path') + '/' + $version; value = $value; attributes = @{ enabled = $true } }
        return Reply @{ id = $state.vault[$path].id }
    }
    Assert ($Body -notmatch 'fake-identity|fake-secret|PRIVATE KEY') 'Secret sent outside Key Vault.'
    Assert ($Uri.Host -eq 'management.chinacloudapi.cn') 'Unexpected ARM host.'
    if ($path.EndsWith('/config/appsettings')) { $state.settings = ($Body | ConvertFrom-Json -AsHashtable -DateKind String).properties; return Reply @{} }
    if ($path.EndsWith('/config/appsettings/list')) { return Reply @{ properties = $state.settings } }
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
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'FC1 unavailable'
    $state.region = 'China East 2'; $state.version = '10.0'
    Expect-Failure { & $deploy @parameters -ApproveDeployment } '11 isolated'
    $state.version = '11.0'; $state.omitMarker = $true
    Expect-Failure { & $deploy @parameters -ApproveDeployment } 'aliyun-21v.json'
    Assert ($state.writes -eq 0) 'Preflight failure wrote cloud resources.'
    Reset-State
    $output = & $deploy @parameters -ApproveDeployment *>&1 | Out-String
    $plan = $state.sites[($state.sites.Keys -like '*/serverfarms/*')[0]]
    Assert ($plan.sku.tier -eq 'FlexConsumption' -and $state.uploaded -and $state.synced) 'Expected FC1 ZIP publishing and indexing.'
    Assert (!$state.settings.ContainsKey('WEBSITE_RUN_FROM_PACKAGE') -and !$state.settings.ContainsKey('FUNCTIONS_WORKER_RUNTIME')) 'Incompatible Flex settings.'
    Assert ($state.ingress -join ',' -eq 'Disabled,Enabled') 'Unexpected ingress sequence.'
    Assert ($state.secrets.Count -eq 3 -and $state.secrets -contains 'fake-secret') 'Missing secrets.'
    Assert ((($state.cli -join ' ') + $output) -notmatch 'fake-identity|fake-secret|PRIVATE KEY|fake-token') 'Secret in CLI or logs.'
    Assert ($state.settings.EPP_GLOBAL_AUDIENCE -ceq $parameters.GlobalAudience -and $state.settings.EPP_PROVIDER_NAME -ceq 'aliyun-21v') 'Wrong trust settings.'
    Assert ($state.settings.EPP_DECRYPTION_KEY_PEM -match '\.vault\.azure\.cn/secrets/epp-decryption-key-pem/[a-f0-9]{32}\)$') 'Unversioned secret.'
    $count = $state.sites.Count
    $state.settings.CUSTOM_SETTING = 'preserve'
    $state.resolved = 0; $state.uploaded = $state.synced = $false
    $update = $parameters.Clone()
    $update.SmsTemplateCode = 'updated'
    $update.AliyunAccessKeySecret = ConvertTo-SecureString 'rotated-secret' -AsPlainText -Force
    $output = & $deploy @update -ApproveDeployment *>&1 | Out-String
    Assert ($state.sites.Count -eq $count -and $state.uploaded -and $state.synced) 'Update must republish without creating resources or grants.'
    Assert ($state.settings.CUSTOM_SETTING -eq 'preserve' -and $state.settings.ALIYUN_SMS_TEMPLATE_CODE -eq 'updated') 'Settings merge failed.'
    Assert ($state.secrets.Count -eq 4 -and $state.settings.ALIBABA_CLOUD_ACCESS_KEY_SECRET.EndsWith('/' + ('c' * 32) + ')')) 'Only the changed credential should rotate.'
    Assert ($output -notmatch 'rotated-secret|PRIVATE KEY' -and ($state.ingress -join ',') -eq 'Disabled,Enabled,Disabled,Enabled') 'Unsafe update.'
    $state.resolved = 0; $state.uploaded = $false
    $state.settings.Timestamp = '2026-12-22T11:00:00Z'
    $null = & $deploy @update -ApproveDeployment 6>$null
    Assert ($state.uploaded -and $state.secrets.Count -eq 4 -and $state.settings.Timestamp -ceq '2026-12-22T11:00:00Z') 'Identical redeploy changed secrets or custom settings.'
    $plan.tags.deployment = 'foreign'
    $writes = $state.writes
    Expect-Failure { & $deploy @update -ApproveDeployment } 'mismatched'
    Assert ($state.writes -eq $writes) 'Mismatched resource must block all writes.'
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
    Write-Host 'Aliyun China deployment tests passed.'
} finally { if (Test-Path $folder) { Remove-Item -LiteralPath $folder -Recurse -Force } }
