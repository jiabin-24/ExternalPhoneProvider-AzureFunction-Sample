param location string
param deploymentId string
param tenantId string
param functionAppName string

@allowed(['base', 'site', 'vault-role', 'storage-role', 'insights-role'])
param phase string

param createWorkspace bool = false
param createInsights bool = false
param createStorage bool = false
param createVault bool = false
param createPlan bool = false
param createShare bool = false
param createSite bool = false
param principalId string = ''
param principalType string = ''
param roleDefinitionId string = ''

var suffix = substring(deploymentId, 0, 20)
var storageName = 'epp${suffix}'
var vaultName = 'epp-${suffix}'
var workspaceName = 'epp-${suffix}-logs'
var insightsName = 'epp-${suffix}-insights'
var planName = '${functionAppName}-y1'
var tags = {
  managedBy: 'EPP-AliyunChina'
  deployment: deploymentId
}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = if (phase == 'base' && createWorkspace) {
  name: workspaceName
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
    features: { enableLogAccessUsingOnlyResourcePermissions: true }
  }
}

resource insights 'Microsoft.Insights/components@2020-02-02' = if (phase == 'base' && createInsights) {
  name: insightsName
  location: location
  kind: 'web'
  tags: tags
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: resourceId('Microsoft.OperationalInsights/workspaces', workspaceName)
    DisableLocalAuth: true
    IngestionMode: 'LogAnalytics'
    RetentionInDays: 30
    Flow_Type: 'Bluefield'
  }
  dependsOn: [workspace]
}

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = if (phase == 'base' && createStorage) {
  name: storageName
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    allowBlobPublicAccess: false
    allowSharedKeyAccess: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
  }
}

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = if (phase == 'base' && createVault) {
  name: vaultName
  location: location
  tags: tags
  properties: {
    tenantId: tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enablePurgeProtection: true
    accessPolicies: []
  }
}

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = if (phase == 'base' && createPlan) {
  name: planName
  location: location
  tags: tags
  kind: 'functionapp'
  sku: { name: 'Y1', tier: 'Dynamic' }
  properties: { reserved: false }
}

resource share 'Microsoft.Storage/storageAccounts/fileServices/shares@2023-05-01' = if (phase == 'site' && createShare) {
  name: '${storageName}/default/${functionAppName}'
  properties: { shareQuota: 5 }
}

resource site 'Microsoft.Web/sites@2024-04-01' = if (phase == 'site' && createSite) {
  name: functionAppName
  location: location
  tags: tags
  kind: 'functionapp'
  identity: { type: 'SystemAssigned' }
  properties: {
    serverFarmId: resourceId('Microsoft.Web/serverfarms', planName)
    httpsOnly: true
    publicNetworkAccess: 'Disabled'
    keyVaultReferenceIdentity: 'SystemAssigned'
    siteConfig: {
      http20Enabled: true
      minTlsVersion: '1.2'
      netFrameworkVersion: 'v11.0'
      use32BitWorkerProcess: false
    }
  }
  dependsOn: [share]
}

resource existingVault 'Microsoft.KeyVault/vaults@2023-07-01' existing = { name: vaultName }
resource existingStorage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = { name: storageName }
resource existingInsights 'Microsoft.Insights/components@2020-02-02' existing = { name: insightsName }

resource vaultRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (phase == 'vault-role') {
  scope: existingVault
  name: guid(existingVault.id, principalId, roleDefinitionId)
  properties: {
    principalId: principalId
    principalType: principalType
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
  }
}

resource storageRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (phase == 'storage-role') {
  scope: existingStorage
  name: guid(existingStorage.id, principalId, roleDefinitionId)
  properties: {
    principalId: principalId
    principalType: principalType
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
  }
}

resource insightsRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (phase == 'insights-role') {
  scope: existingInsights
  name: guid(existingInsights.id, principalId, roleDefinitionId)
  properties: {
    principalId: principalId
    principalType: principalType
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
  }
}
