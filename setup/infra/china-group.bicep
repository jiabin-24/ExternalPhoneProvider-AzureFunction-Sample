targetScope = 'subscription'

param resourceGroupName string
param location string
param deploymentId string

resource group 'Microsoft.Resources/resourceGroups@2022-09-01' = {
  name: resourceGroupName
  location: location
  tags: {
    managedBy: 'EPP-AliyunChina'
    deployment: deploymentId
  }
}
