#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$setupDirectory = Split-Path -Parent $PSScriptRoot
$directory = Join-Path ([IO.Path]::GetTempPath()) "epp-launcher-tests-$([Guid]::NewGuid().ToString('N'))"
$checkout = Join-Path $directory 'checkout/setup'
$launcher = Join-Path $checkout 'Setup-Epp.ps1'
$state = @{}
$requiredAssets = @(
    'support/Epp.Setup.psm1', 'support/Epp.Packages.ps1', 'support/Epp.Graph.ps1'
    'providers/catalog.json', 'packages/catalog.json', 'infra/main.bicep', 'infra/resources.bicep'
    'providers/telesign.json', 'providers/soprano.json', 'providers/infobip.json', 'providers/aliyun.json'
)
function Assert($Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}
function Assert-Throws([scriptblock] $Action, [string] $Pattern) {
    try { $null = & $Action }
    catch {
        Assert ($_.Exception.Message -match $Pattern) "Unexpected failure: $($_.Exception.Message)"
        return
    }
    throw "Expected failure matching '$Pattern'."
}
function Reset-TestState {
    $state.Imports = 0; $state.Unloads = 0
    $state.AssetDirectory = ''; $state.SetupArguments = $null; $state.SetupError = ''
    $state.Completion = $null
    $state.Repository = 'Azure-Samples/ExternalPhoneProvider-AzureFunction-Sample'
}
function Invoke-RestMethod { throw 'Local setup must not request GitHub.' }
function Invoke-WebRequest { throw 'Local setup must not download assets.' }
function Import-Module {
    param($Name, [switch] $PassThru, [switch] $Force)
    $state.Imports++
    if ($Name -ceq (Join-Path $checkout 'support\Epp.Setup.psm1')) {
        return [pscustomobject]@{ Name = 'OfflineSetupProbe' }
    }
    $state.AssetDirectory = Split-Path -Parent (Split-Path -Parent $Name)
    Assert ($state.AssetDirectory -cne $checkout) 'Stage assets without changing the checkout.'
    foreach ($asset in $requiredAssets) {
        Assert (Test-Path -LiteralPath (Join-Path $state.AssetDirectory $asset)) "Missing launcher asset: $asset"
    }
    $catalog = Get-Content -LiteralPath (Join-Path $state.AssetDirectory 'providers/catalog.json') -Raw | ConvertFrom-Json
    Assert (@($catalog.providers | Where-Object id -eq 'local-test').Count -eq 1) 'Read the uncommitted local catalog.'
    Assert ((Get-Content -LiteralPath (Join-Path $state.AssetDirectory 'providers/local-test.json') -Raw).Trim() -ceq '{"local":true}') 'Stage the locally added provider profile.'
    return [pscustomobject]@{ Name = 'OfflineSetupProbe' }
}
function Remove-Module {
    param($ModuleInfo, $ErrorAction)
    Assert ($ModuleInfo.Name -ceq 'OfflineSetupProbe') 'Only unload the staged helper.'
    $state.Unloads++
}
function Invoke-EppSetup {
    [CmdletBinding()]
    param(
        $TenantId, $SubscriptionId, $ApplicationId, $Provider, $OutputDirectory,
        $SourceRepository, $AssetDirectory, $SourceBaseUri, $ProviderEnvironment, $PackagePath, [switch] $PassThru
    )
    $state.SetupArguments = @{} + $PSBoundParameters
    Assert ($SourceRepository -ceq $state.Repository -and $AssetDirectory -ceq $state.AssetDirectory) 'Preserve package repository and staged local assets.'
    Assert (([Uri]$SourceBaseUri).IsFile -and ([Uri]$SourceBaseUri).LocalPath.TrimEnd([IO.Path]::DirectorySeparatorChar) -ceq $checkout) 'Record the checkout as the setup source.'
    if ($state.SetupError) { throw $state.SetupError }
    if ($PassThru) { return [pscustomobject]@{ Marker = 'completed' } }
}
function Invoke-EppChinaGlobalSetup {
    param($TenantId, $ApplicationId, $ConfigurationPath, $CertificateAction)
    $state.SetupArguments = @{} + $PSBoundParameters
    if ($state.SetupError) { throw $state.SetupError }
    return [pscustomobject]@{ Marker = 'global-configured' }
}
function Complete-EppChinaCertificateRotation {
    param($Path, $KeyId)
    $state.Completion = @{ Path = $Path; KeyId = $KeyId }
}
function Read-EppChinaGlobalConfiguration {
    param($Path)
    $state.ConfigurationPath = $Path
    $state.Key = ConvertTo-SecureString 'private-key-probe' -AsPlainText -Force
    return @{
        GlobalTenantId = 'global-tenant'; GlobalTokenVersion = '2'; GlobalAudience = 'global-app'
        EncryptionKeyId = 'key-id'; DecryptionKeyPem = $state.Key
    }
}
function Assert-Cleanup {
    if ($state.AssetDirectory) { Assert (-not (Test-Path -LiteralPath $state.AssetDirectory)) 'Remove staged assets on success or failure.' }
    Assert ($state.Unloads -eq $state.Imports) 'Unload the helper whenever it was imported.'
    Assert (Test-Path -LiteralPath $launcher) 'Preserve the local checkout.'
}
$parameters = @{
    TenantId = '11111111-1111-1111-1111-111111111111'
    SubscriptionId = '22222222-2222-2222-2222-222222222222'
    ApplicationId = '33333333-3333-3333-3333-333333333333'
}
try {
    foreach ($asset in ($requiredAssets + 'Setup-Epp.ps1')) {
        $destination = Join-Path $checkout $asset
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $setupDirectory $asset) -Destination $destination
    }
    $catalogPath = Join-Path $checkout 'providers/catalog.json'
    $catalog = Get-Content -LiteralPath $catalogPath -Raw | ConvertFrom-Json
    $catalog.providers += [pscustomobject]@{ id = 'local-test'; displayName = 'Local'; file = 'local-test.json' }
    $catalogText = $catalog | ConvertTo-Json -Depth 8
    Set-Content -LiteralPath $catalogPath -Value $catalogText
    Set-Content -LiteralPath (Join-Path $checkout 'providers/local-test.json') -Value '{"local":true}'
    Push-Location $directory
    try {
        Reset-TestState
        Set-Content -LiteralPath (Join-Path $checkout 'Deploy-AliyunChina.ps1') -Value @'
param($Location, $GlobalTenantId, $GlobalTokenVersion, $GlobalAudience, $EncryptionKeyId, $DecryptionKeyPem, [switch] $ApproveDeployment)
if ($ApproveDeployment) {
    if ($Location -eq 'fail-deployment') { throw 'china-deployment-failed' }
    if ($GlobalTenantId -ne 'global-tenant' -or $GlobalAudience -ne 'global-app' -or $GlobalTokenVersion -ne '2' -or
        $EncryptionKeyId -ne 'key-id' -or (ConvertFrom-SecureString $DecryptionKeyPem -AsPlainText) -ne 'private-key-probe') { throw 'Missing automatic trust settings.' }
    $Location
}
'@
        $china = @{ Location = 'chinanorth3' }
        Assert-Throws { & $launcher -Provider aliyun-21v -ChinaSettings $china } 'ApproveDeployment'
        Assert-Throws { & $launcher -Provider aliyun -ChinaSettings $china } 'requires -Provider'
        Assert-Throws { & $launcher -Provider aliyun-21v -ChinaSettings $china -ApproveDeployment -Language python } 'only supports .NET'
        $region = & $launcher -Provider aliyun-21v -ChinaSettings $china -ApproveDeployment -GlobalConfigurationPath (Join-Path $directory 'global.json')
        Assert ($region -eq 'chinanorth3' -and $state.Imports -eq 1 -and $state.Unloads -eq 1 -and
            $state.ConfigurationPath -eq (Join-Path $directory 'global.json') -and $china.Count -eq 1) 'Read automatic China trust without changing caller settings.'
        Assert ($state.Completion.KeyId -eq 'key-id' -and $state.Completion.Path -eq $state.ConfigurationPath) 'Record rotation completion only after successful automatic deployment.'
        Assert-Throws { ConvertFrom-SecureString $state.Key -AsPlainText } 'disposed|释放|ObjectDisposed'
        Assert-Throws { & $launcher -Provider aliyun-21v -ChinaSettings @{ GlobalTenantId = 'partial' } -ApproveDeployment } 'all legacy'
        Reset-TestState
        Assert-Throws { & $launcher -Provider aliyun-21v -ChinaSettings @{ Location = 'fail-deployment' } -ApproveDeployment } 'china-deployment-failed'
        Assert ($state.Imports -eq 1 -and $state.Unloads -eq 1 -and -not $state.Completion) 'Unload the helper and leave rotation pending after China deployment failure.'
        Assert-Throws { ConvertFrom-SecureString $state.Key -AsPlainText } 'disposed|释放|ObjectDisposed'
        Reset-TestState
        $legacy = @{ Location = 'chinanorth3'; GlobalTenantId = 'global-tenant'; GlobalTokenVersion = '2'; GlobalAudience = 'global-app';
            EncryptionKeyId = 'key-id'; DecryptionKeyPem = ConvertTo-SecureString 'private-key-probe' -AsPlainText -Force }
        try {
            $region = & $launcher -Provider aliyun-21v -ChinaSettings $legacy -ApproveDeployment
            Assert ($region -eq 'chinanorth3' -and $state.Imports -eq 0 -and
                (ConvertFrom-SecureString $legacy.DecryptionKeyPem -AsPlainText) -eq 'private-key-probe') 'Preserve complete manual trust settings and caller-owned SecureString.'
            Assert-Throws { & $launcher -Provider aliyun-21v -ChinaSettings $legacy -ApproveDeployment -GlobalConfigurationPath 'mixed.json' } 'Do not combine'
        } finally { $legacy.DecryptionKeyPem.Dispose() }
        Reset-TestState

        Assert-Throws { & $launcher -Provider aliyun-21v -ConfigureGlobal -TenantId $parameters.TenantId -ApplicationId $parameters.ApplicationId } 'ApproveDeployment'
        Assert-Throws { & $launcher -Provider aliyun -ConfigureGlobal } 'requires -Provider'
        Assert-Throws { & $launcher -Provider aliyun-21v -ConfigureGlobal -TenantId $parameters.TenantId -ApplicationId $parameters.ApplicationId -ApproveDeployment -ChinaSettings $china } 'not supported'
        Assert-Throws { & $launcher -Provider aliyun-21v -ConfigureGlobal -TenantId $parameters.TenantId -ApproveDeployment -CertificateAction Create } 'only.*Reuse or Replace'
        Assert-Throws { & $launcher -Provider aliyun-21v -ChinaSettings $china -ApproveDeployment -CertificateAction Replace } 'only supports'
        $result = & $launcher -Provider aliyun-21v -ConfigureGlobal -TenantId $parameters.TenantId -ApplicationId $parameters.ApplicationId -ApproveDeployment -PassThru
        Assert ($result.Marker -ceq 'global-configured' -and $state.SetupArguments.Count -eq 3 -and
            $state.SetupArguments.ApplicationId -ceq $parameters.ApplicationId -and $state.Unloads -eq 1) 'Route global-only setup without deployment parameters and unload its helper.'
        Reset-TestState
        $result = & $launcher -Provider aliyun-21v -ConfigureGlobal -TenantId $parameters.TenantId -ApproveDeployment -PassThru
        Assert ($result.Marker -eq 'global-configured' -and -not $state.SetupArguments.ApplicationId) 'Allow automatic application creation without a client ID.'
        Reset-TestState
        $null = & $launcher -Provider aliyun-21v -ConfigureGlobal -TenantId $parameters.TenantId -ApproveDeployment -CertificateAction Replace
        Assert ($state.SetupArguments.CertificateAction -eq 'Replace') 'Forward explicit certificate replacement to the global phase.'
        Reset-TestState
        $state.SetupError = 'global-setup-failure'
        Assert-Throws { & $launcher -Provider aliyun-21v -ConfigureGlobal -TenantId $parameters.TenantId -ApplicationId $parameters.ApplicationId -ApproveDeployment } 'global-setup-failure'
        Assert ($state.Unloads -eq 1) 'Unload the global helper on failure.'
        Reset-TestState

        $result = & $launcher @parameters -Provider local-test -PackagePath '.\provider.zip' -PassThru
        Assert ($result.Marker -ceq 'completed' -and $state.SetupArguments.PassThru) 'Return the helper result.'
        Assert ($state.SetupArguments.PackagePath -ceq '.\provider.zip' -and $state.SetupArguments.Provider -ceq 'local-test') 'Forward the package and provider unchanged.'
        foreach ($name in $parameters.Keys) { Assert ($state.SetupArguments[$name] -ceq $parameters[$name]) "Forward $name unchanged." }
        Assert-Cleanup

        Reset-TestState
        $state.Repository = 'unit/epp-fork'
        $environment = @{ SAMPLE_SERVICE_ID = 'svc-1234' }
        $result = & $launcher @parameters -SourceRepository $state.Repository -ProviderEnvironment $environment
        Assert ($null -eq $result -and -not $state.SetupArguments.ContainsKey('Provider') -and -not $state.SetupArguments.ContainsKey('PackagePath')) 'Preserve omitted provider and default release selection.'
        Assert ($state.SetupArguments.ProviderEnvironment.SAMPLE_SERVICE_ID -ceq 'svc-1234') 'Forward non-secret settings.'
        Assert-Cleanup

        foreach ($invalidCatalog in @('not-json', '{"schemaVersion":2,"providers":[{"file":"telesign.json"}]}', '{"schemaVersion":1,"providers":[]}')) {
            Reset-TestState
            Set-Content -LiteralPath $catalogPath -Value $invalidCatalog
            Assert-Throws { & $launcher @parameters } 'ConvertFrom-Json|JSON|unsupported or empty'
            Assert ($state.Imports -eq 0) 'Reject malformed or unsupported catalogs before importing helpers.'
            Assert-Cleanup
        }
        foreach ($files in @(@('../escape.json'), @('Telesign.json'), @('telesign.json', 'telesign.json'))) {
            Reset-TestState
            @{ schemaVersion = 1; providers = @($files | ForEach-Object { @{ file = $_ } }) } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $catalogPath
            Assert-Throws { & $launcher @parameters } 'invalid or duplicate file'
            Assert ($state.Imports -eq 0) 'Validate the catalog before importing executable helpers.'
            Assert-Cleanup
        }
        Set-Content -LiteralPath $catalogPath -Value $catalogText
        foreach ($asset in @('support/Epp.Graph.ps1', 'providers/local-test.json')) {
            $path = Join-Path $checkout $asset
            $content = [IO.File]::ReadAllText($path)
            try {
                Reset-TestState
                Remove-Item -LiteralPath $path
                Assert-Throws { & $launcher @parameters } 'Missing local setup file'
                Assert ($state.Imports -eq 0) 'Do not import incomplete local assets.'
                Assert-Cleanup
                [IO.File]::WriteAllText($path, '')
                Assert-Throws { & $launcher @parameters } 'Local setup file is empty'
                Assert-Cleanup
            }
            finally { [IO.File]::WriteAllText($path, $content) }
        }
        Reset-TestState
        $state.SetupError = 'offline-setup-failure'
        Assert-Throws { & $launcher @parameters } 'offline-setup-failure'
        Assert-Cleanup
    }
    finally { Pop-Location }
    Write-Host 'Local checkout, provider edits, package forwarding, catalog guards, and cleanup checks passed.'
}
finally { Remove-Item -LiteralPath $directory -Recurse -Force }
