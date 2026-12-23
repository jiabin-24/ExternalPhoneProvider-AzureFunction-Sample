#Requires -Version 7.0
<#
.SYNOPSIS
    Load local EPP deployment tools, collect settings, and review one deployment plan.
.DESCRIPTION
    Run this file from a repository checkout. Supporting PowerShell, Bicep, and provider JSON
    files are read from its setup directory, including on a pipeline agent.
    Microsoft Graph operations reuse the Azure CLI user session through az ad and az rest.
    Interactive setup can select cached tenants, subscriptions, applications, and Azure regions,
    or create a dedicated app registration after final deployment approval.
    Press Enter to accept a displayed default; use 0 or Cancel where offered to cancel.
    Provider selection has no default. Deployment approval still defaults to No.
    The endpoint supports SMS and voice, selected by each request.
    Policy activation remains manual.
    No Azure resources or app registrations are changed until you approve the complete plan.
    For aliyun-21v, first sign in to AzureCloud and run -ConfigureGlobal with explicit approval.
    Then sign in to AzureChinaCloud and run with -ChinaSettings to deploy the Function.
.PARAMETER ChinaSettings
    For -Provider aliyun-21v only. Hashtable of Deploy-AliyunChina.ps1 parameters, excluding
    ApproveDeployment. Global trust and private key are loaded from GlobalConfigurationPath
    unless all five legacy global trust settings are supplied explicitly.
.PARAMETER ConfigureGlobal
    For -Provider aliyun-21v only. Create or reuse a dedicated global application, encryption
    certificate and incoming Microsoft permissions. Sign in to AzureCloud first.
.PARAMETER GlobalConfigurationPath
    For aliyun-21v only. Local state shared by both phases. Its private key is protected with
    Windows DPAPI; use the same Windows user and machine. Never delete it before migration.
.PARAMETER ApplicationId
    Existing application client ID. Omit interactively to select, enter, or plan a new application.
    Enter at the application picker or manual client-ID prompt defaults to creating a new application.
    Press Enter at the new application name prompt to use EPP Application.
    New applications use an alphabetized provider list and are created only after deployment approval.
    Required for unattended setup except -ConfigureGlobal, which creates an application by default.
.PARAMETER SourceRepository
    GitHub owner/repository used for package release lookup when PackagePath is omitted.
    Does not affect local setup files.
.PARAMETER PackageReleaseTag
    Optional exact stable epp-packages-<run>-<attempt>-<language> tag (javascript, dotnet, or python).
    By default, setup uses the latest stable CI release for the selected language; C# uses dotnet.
.PARAMETER ProviderEnvironment
    Provider-specific non-secret settings declared in deployment.environmentVariables.
    Credentials are never collected here; upload real Key Vault secret versions after deployment.
.PARAMETER PackagePath
    Ready-to-deploy ZIP at a local file path or public HTTPS URL. Bypasses GitHub release lookup.
    Checksum comparison is skipped; archive validation and hash recording remain enabled.
.PARAMETER ServicePlan
    FC1 for Flex Consumption with a free usage grant, or EP1 for Premium with a warm instance.
    Prompts with FC1 as the interactive default when omitted; required for unattended setup.
.PARAMETER Language
    JavaScript by default, without a prompt. Use csharp or python to select another language.
    The value dotnet is also accepted for C#.
.PARAMETER EndpointRegion
    Optional eu/global provider route assertion. Setup detects the tenant replication scope
    and rejects a conflicting value. Omit to use the detected route.
.PARAMETER ResourcePrefix
    Interactive resource-name prefix, defaulting to epp on Enter. Required for unattended setup.
.PARAMETER InstallPrerequisites
    Install the Azure CLI Bicep component after explicit opt-in.
.PARAMETER ForceAuthentication
    Require fresh tenant-specific Azure CLI device-code sign-in. Graph reuses that CLI session.
.PARAMETER PassThru
    Return the structured deployment result in addition to console output. The summary JSON is
    saved whether or not this switch is supplied.
.PARAMETER CertificateAction
    Create when no encryption certificate is registered, Reuse a selected certificate, or Replace
    all registered encryption certificates. Interactive selection defaults to Replace when
    encryption certificates exist; changes still require final deployment approval.
    An explicit choice is required for existing certificates in unattended mode.
    For aliyun-21v global setup, Reuse is the default; Replace starts or resumes rotation.
.PARAMETER EncryptionKeyId
    App-registration key ID to keep when reusing a certificate. Required for unattended reuse.
.PARAMETER KeyVaultCertificateId
    Versioned Key Vault certificate URL for reuse, not a public certificate file or secret value.
    When omitted, search certificate versions in this deployment's Key Vault for a unique match.
.PARAMETER KeyVaultSubscriptionId
    Subscription containing the reused certificate's vault. Defaults to the deployment subscription.
.EXAMPLE
    .\Setup-Epp.ps1
.EXAMPLE
    .\Setup-Epp.ps1 -TenantId '<tenant-id>' -SubscriptionId '<subscription-id>' -ApplicationId '<client-id>'
.EXAMPLE
    .\Setup-Epp.ps1 -Provider aliyun-21v -ConfigureGlobal -TenantId '<global-tenant-id>' -ApproveDeployment
#>
[CmdletBinding()]
param(
    [string] $TenantId,
    [string] $SubscriptionId,
    [string] $ApplicationId,
    [string] $Location,
    [string] $Provider,
    [string] $EndpointRegion,
    [string] $ResourcePrefix,
    [string] $Language = 'javascript',
    [string] $ServicePlan,
    [ValidateSet('Create', 'Reuse', 'Replace')]
    [string] $CertificateAction,
    [string] $EncryptionKeyId,
    [string] $KeyVaultCertificateId,
    [string] $KeyVaultSubscriptionId,
    [string] $OutputDirectory = (Join-Path $PSScriptRoot 'epp-output'),
    [ValidatePattern('^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$')]
    [string] $SourceRepository = 'Azure-Samples/ExternalPhoneProvider-AzureFunction-Sample',
    [string] $PackageReleaseTag,
    [ValidateNotNullOrEmpty()]
    [string] $PackagePath,
    [hashtable] $ProviderEnvironment,
    [switch] $NonInteractive,
    [switch] $InstallPrerequisites,
    [switch] $ForceAuthentication,
    [switch] $ApproveDeployment,
    [switch] $PassThru,
    [hashtable] $ChinaSettings,
    [switch] $ConfigureGlobal,
    [string] $GlobalConfigurationPath = (Join-Path $HOME '.azure-epp\aliyun-21v-global.json')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ($Provider -eq 'aliyun-21v') {
    if ($ConfigureGlobal) {
        $unsupported = @($PSBoundParameters.Keys | Where-Object { $_ -notin @('Provider', 'ConfigureGlobal', 'TenantId', 'ApplicationId', 'ApproveDeployment', 'PassThru', 'GlobalConfigurationPath', 'CertificateAction') })
        if ($unsupported.Count -or !$TenantId -or !$ApproveDeployment) {
            throw 'Global configuration requires -TenantId and -ApproveDeployment; China deployment parameters are not supported.'
        }
        if ($CertificateAction -and $CertificateAction -notin @('Reuse', 'Replace')) {
            throw 'Global China setup supports only -CertificateAction Reuse or Replace.'
        }
        $globalModule = Import-Module (Join-Path $PSScriptRoot 'support\Epp.Setup.psm1') -PassThru -Force
        try {
            $globalArguments = @{ TenantId = $TenantId; ApplicationId = $ApplicationId; ConfigurationPath = $GlobalConfigurationPath }
            if ($CertificateAction) { $globalArguments.CertificateAction = $CertificateAction }
            $result = Invoke-EppChinaGlobalSetup @globalArguments
            if ($PassThru) { $result }
        } finally { Remove-Module -ModuleInfo $globalModule }
        return
    }
    if (!$ChinaSettings -or !$ApproveDeployment) {
        throw 'aliyun-21v requires -ChinaSettings and explicit -ApproveDeployment. See dotnet/README.md.'
    }
    $unsupported = @($PSBoundParameters.Keys | Where-Object { $_ -notin @('Provider', 'ChinaSettings', 'ApproveDeployment', 'Language', 'GlobalConfigurationPath') })
    if ($unsupported.Count -or ($PSBoundParameters.ContainsKey('Language') -and $Language -notin @('csharp', 'dotnet'))) {
        throw 'aliyun-21v only supports .NET. Pass deployment parameters inside -ChinaSettings, not as global setup options.'
    }
    if ($ChinaSettings.ContainsKey('ApproveDeployment')) { throw 'Pass -ApproveDeployment separately.' }
    $settings = @{} + $ChinaSettings
    $trustFields = @('GlobalTenantId', 'GlobalTokenVersion', 'GlobalAudience', 'EncryptionKeyId', 'DecryptionKeyPem')
    $providedFields = @($trustFields | Where-Object { $settings.ContainsKey($_) })
    if ($providedFields.Count -and $providedFields.Count -ne $trustFields.Count) {
        throw 'Supply all legacy global trust fields together, or omit all of them to use the automatic global configuration.'
    }
    if ($providedFields.Count -and $PSBoundParameters.ContainsKey('GlobalConfigurationPath')) {
        throw 'Do not combine -GlobalConfigurationPath with legacy global trust fields.'
    }
    $configurationModule = $null
    $key = $null
    try {
        if (-not $providedFields.Count) {
            $configurationModule = Import-Module (Join-Path $PSScriptRoot 'support\Epp.Setup.psm1') -PassThru -Force
            $globalSettings = Read-EppChinaGlobalConfiguration -Path $GlobalConfigurationPath
            $key = $globalSettings.DecryptionKeyPem
            foreach ($field in $trustFields) { $settings[$field] = $globalSettings[$field] }
        }
        & (Join-Path $PSScriptRoot 'Deploy-AliyunChina.ps1') @settings -ApproveDeployment
        if ($configurationModule) {
            Complete-EppChinaCertificateRotation -Path $GlobalConfigurationPath -KeyId $globalSettings.EncryptionKeyId
        }
    } finally {
        if ($key) { $key.Dispose() }
        if ($configurationModule) { Remove-Module -ModuleInfo $configurationModule }
    }
    return
}
if ($ConfigureGlobal) { throw '-ConfigureGlobal requires -Provider aliyun-21v.' }
if ($PSBoundParameters.ContainsKey('GlobalConfigurationPath')) { throw '-GlobalConfigurationPath requires -Provider aliyun-21v.' }
if ($PSBoundParameters.ContainsKey('ChinaSettings')) { throw '-ChinaSettings requires -Provider aliyun-21v.' }
$arguments = @{} + $PSBoundParameters
$arguments.OutputDirectory = $OutputDirectory
$arguments.SourceRepository = $SourceRepository
$assetDirectory = Join-Path ([IO.Path]::GetTempPath()) "epp-assets-$([Guid]::NewGuid().ToString('N'))"
$module = $null

try {
    $sourceBaseUri = ([Uri]::new($PSScriptRoot + [IO.Path]::DirectorySeparatorChar)).AbsoluteUri
    Write-Host "Reading deployment tools from $PSScriptRoot"

    foreach ($file in @('support/Epp.Setup.psm1', 'support/Epp.Packages.ps1', 'support/Epp.Graph.ps1', 'providers/catalog.json', 'packages/catalog.json', 'infra/main.bicep', 'infra/resources.bicep')) {
        $source = Join-Path $PSScriptRoot $file
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Missing local setup file: $file" }
        if ((Get-Item -LiteralPath $source).Length -eq 0) { throw "Local setup file is empty: $file" }
        $destination = Join-Path $assetDirectory $file
        New-Item -ItemType Directory -Path (Split-Path -Parent $destination) -Force | Out-Null
        Copy-Item -LiteralPath $source -Destination $destination
    }

    $providerCatalog = Get-Content -LiteralPath (Join-Path $assetDirectory 'providers/catalog.json') -Raw |
        ConvertFrom-Json -ErrorAction Stop
    if ($providerCatalog.schemaVersion -ne 1 -or -not @($providerCatalog.providers).Count) {
        throw 'The local provider catalog is unsupported or empty.'
    }
    $providerFiles = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($providerEntry in @($providerCatalog.providers)) {
        $file = [string]$providerEntry.file
        if ($file -cnotmatch '^[a-z][a-z0-9-]{1,31}\.json$' -or -not $providerFiles.Add($file)) {
            throw 'The local provider catalog contains an invalid or duplicate file.'
        }
        $relativePath = "providers/$file"
        $source = Join-Path $PSScriptRoot $relativePath
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Missing local setup file: $relativePath" }
        if ((Get-Item -LiteralPath $source).Length -eq 0) { throw "Local setup file is empty: $relativePath" }
        Copy-Item -LiteralPath $source -Destination (Join-Path $assetDirectory $relativePath)
    }

    $module = Import-Module (Join-Path $assetDirectory 'support/Epp.Setup.psm1') -PassThru -Force
    Invoke-EppSetup @arguments -AssetDirectory $assetDirectory -SourceBaseUri $sourceBaseUri
}
finally {
    try {
        if ($module) { Remove-Module -ModuleInfo $module -ErrorAction Stop }
    }
    catch {
        Write-Warning "Could not unload the temporary EPP helper: $($_.Exception.Message)" -WarningAction Continue
    }
    try {
        if (Test-Path -LiteralPath $assetDirectory) {
            Remove-Item -LiteralPath $assetDirectory -Recurse -Force -ErrorAction Stop
        }
    }
    catch {
        Write-Warning "Could not remove temporary setup assets at '$assetDirectory': $($_.Exception.Message)" -WarningAction Continue
    }
}
