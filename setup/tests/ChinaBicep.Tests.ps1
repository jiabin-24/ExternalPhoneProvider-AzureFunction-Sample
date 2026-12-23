#Requires -Version 7.0
param(
    [Parameter(Mandatory)][string] $GroupTemplatePath,
    [Parameter(Mandatory)][string] $ResourcesTemplatePath
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
function Assert($Value, $Message) { if (!$Value) { throw $Message } }

$group = Get-Content -LiteralPath $GroupTemplatePath -Raw | ConvertFrom-Json -AsHashtable
$template = Get-Content -LiteralPath $ResourcesTemplatePath -Raw | ConvertFrom-Json -AsHashtable
Assert (@($group.resources).Count -eq 1 -and $group.resources[0].type -eq 'Microsoft.Resources/resourceGroups') 'Expected a subscription-scoped resource group.'

$guards = @{
    'Microsoft.OperationalInsights/workspaces' = 'createWorkspace'
    'Microsoft.Insights/components' = 'createInsights'
    'Microsoft.Storage/storageAccounts' = 'createStorage'
    'Microsoft.KeyVault/vaults' = 'createVault'
    'Microsoft.Web/serverfarms' = 'createPlan'
    'Microsoft.Storage/storageAccounts/fileServices/shares' = 'createShare'
    'Microsoft.Web/sites' = 'createSite'
}
foreach ($type in $guards.Keys) {
    $resources = @($template.resources | Where-Object type -eq $type)
    $flag = $guards[$type]
    Assert ($resources.Count -eq 1 -and $resources[0].condition.Contains("parameters('$flag')") -and
        $template.parameters[$flag].defaultValue -eq $false) "Missing create-only guard for $type."
}
$workspace = @($template.resources | Where-Object type -eq 'Microsoft.OperationalInsights/workspaces')[0]
$insights = @($template.resources | Where-Object type -eq 'Microsoft.Insights/components')[0]
$storage = @($template.resources | Where-Object type -eq 'Microsoft.Storage/storageAccounts')[0]
$plan = @($template.resources | Where-Object type -eq 'Microsoft.Web/serverfarms')[0]
$site = @($template.resources | Where-Object type -eq 'Microsoft.Web/sites')[0]
Assert ($workspace.properties.retentionInDays -eq 30 -and $insights.properties.DisableLocalAuth -and
    $insights.properties.WorkspaceResourceId -match 'Microsoft\.OperationalInsights/workspaces' -and
    $insights.dependsOn.Count -eq 1) 'Application Insights must use the managed workspace and Entra authentication.'
Assert ($storage.properties.allowSharedKeyAccess -and !$storage.properties.allowBlobPublicAccess -and
    $storage.properties.minimumTlsVersion -eq 'TLS1_2') 'Unexpected storage security settings.'
Assert ($plan.sku.name -eq 'Y1' -and $plan.sku.tier -eq 'Dynamic' -and !$plan.properties.reserved) 'Expected a Windows Consumption plan.'
Assert ($site.identity.type -eq 'SystemAssigned' -and $site.properties.publicNetworkAccess -eq 'Disabled' -and
    $site.properties.httpsOnly -and $site.properties.siteConfig.netFrameworkVersion -eq 'v11.0' -and
    !$site.properties.siteConfig.use32BitWorkerProcess -and $site.dependsOn.Count -eq 1) 'Expected a closed Windows x64 Function App depending on its content share.'
$roles = @($template.resources | Where-Object type -eq 'Microsoft.Authorization/roleAssignments')
Assert ($roles.Count -eq 3) 'Expected one role declaration per resource scope.'
foreach ($role in $roles) {
    Assert ($role.name -match '^\[guid\(' -and $role.condition -match "parameters\('phase'\)") 'Role assignments must have stable names and explicit phases.'
}
Write-Host 'China Bicep template tests passed.'
