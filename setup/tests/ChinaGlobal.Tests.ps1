#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$module = Import-Module (Join-Path $PSScriptRoot '..\support\Epp.Setup.psm1') -Force -PassThru
$directory = Join-Path ([IO.Path]::GetTempPath()) "epp-china-global-tests-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $directory | Out-Null
try {
    & $module {
        param($Directory)
        function script:Assert($Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
        function script:Assert-Throws([scriptblock] $Action, [string] $Pattern) {
            try { $null = & $Action }
            catch { Assert ($_.Exception.Message -match $Pattern) "Unexpected failure: $($_.Exception.Message)"; return }
            throw "Expected failure matching '$Pattern'."
        }
        $script:Tenant = '11111111-1111-1111-1111-111111111111'
        $script:AppId = '22222222-2222-2222-2222-222222222222'
        $script:ObjectId = '33333333-3333-3333-3333-333333333333'
        $script:Account = @{ id = '44444444-4444-4444-4444-444444444444'; tenantId = $script:Tenant; environmentName = 'AzureCloud'; user = @{ type = 'user' } }
        $script:Creates = 0; $script:Writes = 0; $script:GrantFailure = $false; $script:SkipGrant = $false
        $script:Application = $null
        $script:Assignments = [Collections.Generic.List[object]]::new()
        $script:Principals = @{
            endpoint = @{ Id = 'endpoint'; AppRoleAssignmentRequired = $false }
            'Microsoft phone-provider' = @{ Id = 'caller'; AccountEnabled = $true }
            'Microsoft Graph' = @{ Id = 'graph'; AppRoles = @(@{ Id = $script:MicrosoftGraphApplicationReadAllRoleId; Value = 'Application.Read.All'; IsEnabled = $true; AllowedMemberTypes = @('Application') }) }
        }
        function script:Invoke-EppAz {
            Assert (($args -join ' ') -eq 'account show --output json') 'Global setup must never deploy Azure resources or change the CLI login.'
            return $script:Account | ConvertTo-Json
        }
        function script:Get-EppApplication {
            param($Inputs, $ClientId, $ObjectId)
            Assert ($script:Application -and (-not $ClientId -or $ClientId -eq $script:Application.AppId)) 'Read the selected application only.'
            return $script:Application
        }
        function script:Invoke-EppGraphRequest {
            param($Inputs, $Method, $Path, $Body, $Query)
            $script:Writes++
            if ($Method -eq 'POST' -and $Path -eq '/v1.0/applications') {
                $script:Creates++
                $raw = @{ id = $script:ObjectId; appId = $script:AppId; displayName = $Body.displayName; signInAudience = $Body.signInAudience;
                    api = @{ requestedAccessTokenVersion = $null }; appRoles = @(); identifierUris = @(); keyCredentials = @(); tokenEncryptionKeyId = $null }
                $script:Application = ConvertFrom-EppGraphApplication $raw
                return $raw
            }
            Assert ($Method -eq 'PATCH') 'Only approved application creation and PATCH operations are expected.'
            if ($Path -eq "/v1.0/applications/$script:ObjectId") {
                if ($Body.ContainsKey('appRoles')) { $script:Application.AppRoles = $Body.appRoles }
                if ($Body.ContainsKey('api')) { $script:Application.Api.RequestedAccessTokenVersion = $Body.api.requestedAccessTokenVersion }
                if ($Body.ContainsKey('identifierUris')) { $script:Application.IdentifierUris = $Body.identifierUris }
                if ($Body.ContainsKey('keyCredentials')) {
                    $script:Application.KeyCredentials = @($Body.keyCredentials | ForEach-Object {
                        $key = @{} + $_
                        $key.key = [Convert]::FromBase64String($key.key)
                        if ($key.customKeyIdentifier) { $key.customKeyIdentifier = [Convert]::FromBase64String($key.customKeyIdentifier) }
                        $key
                    })
                }
            } elseif ($Path -eq '/v1.0/servicePrincipals/endpoint') {
                $script:Principals.endpoint.AppRoleAssignmentRequired = $Body.appRoleAssignmentRequired
            } else { throw "Unexpected Graph path: $Path" }
        }
        function script:Get-EppServicePrincipal { param($Inputs, $AppId, $Description) return $script:Principals[$Description] }
        function script:Ensure-EppServicePrincipal { param($Inputs, $AppId, $Description) return $script:Principals[$Description] }
        function script:Ensure-EppAppRoleAssignment {
            param($Inputs, $Principal, $Resource, $AppRoleId, $Description)
            Assert ($Principal.Id -eq 'caller') 'Grant only to Microsoft Phone Provider.'
            if ($Resource.Id -eq 'graph') {
                if ($script:GrantFailure) { throw 'Authorization_RequestDenied' }
                if ($script:SkipGrant) { return }
            }
            if (-not @($script:Assignments | Where-Object { $_.ResourceId -eq $Resource.Id -and $_.AppRoleId -eq $AppRoleId }).Count) {
                $script:Assignments.Add(@{ ResourceId = $Resource.Id; AppRoleId = $AppRoleId })
            }
        }
        function script:Get-EppAppRoleAssignments { param($Inputs, $PrincipalId) return $script:Assignments.ToArray() }

        $path = Join-Path $Directory 'global.json'
        $arguments = @{ TenantId = $script:Tenant; ConfigurationPath = $path }
        $script:GrantFailure = $true
        Assert-Throws { Invoke-EppChinaGlobalSetup @arguments } 'Privileged Role Administrator'
        $pending = Read-EppChinaGlobalState -Path $path -AllowPending
        Assert ($pending.status -eq 'pending' -and $script:Creates -eq 1) 'Save the matching private key before Graph mutations so failures can be resumed.'
        Assert-Throws { Read-EppChinaGlobalConfiguration -Path $path } 'unverified'
        $script:GrantFailure = $false
        $result = Invoke-EppChinaGlobalSetup @arguments
        $ready = Read-EppChinaGlobalState -Path $path
        Assert ($script:Creates -eq 1 -and $ready.keyId -eq $pending.keyId -and $ready.privateKey -ceq $pending.privateKey -and
            $script:Application.Api.RequestedAccessTokenVersion -eq 2 -and $script:Assignments.Count -eq 2 -and
            $result.ApplicationId -eq $script:AppId) 'Resume without duplicating the application or losing the original key; verify v2, encryption and both grants.'
        $text = Get-Content -LiteralPath $path -Raw
        Assert ($text -notmatch 'BEGIN.*PRIVATE KEY') 'Never persist plaintext private PEM.'
        $configuration = Read-EppChinaGlobalConfiguration -Path $path
        try {
            Assert ($configuration.GlobalAudience -eq $script:AppId -and $configuration.EncryptionKeyId -eq $ready.keyId -and
                (ConvertFrom-SecureString $configuration.DecryptionKeyPem -AsPlainText) -match 'BEGIN PRIVATE KEY') 'Hand off the matching RSA private key as SecureString.'
        } finally { $configuration.DecryptionKeyPem.Dispose() }
        $writes = $script:Writes
        $null = Invoke-EppChinaGlobalSetup @arguments
        Assert ($script:Writes -eq $writes -and $script:Creates -eq 1 -and (Read-EppChinaGlobalState -Path $path).keyId -eq $ready.keyId) 'Rerunning verified setup must not rotate certificates or mutate Graph.'
        Assert-Throws { Invoke-EppChinaGlobalSetup @arguments -ApplicationId ([guid]::NewGuid().ToString()) } 'different tenant or application'
        foreach ($change in @(@{ environmentName = 'AzureChinaCloud' }, @{ tenantId = [guid]::NewGuid().ToString() }, @{ user = @{ type = 'servicePrincipal' } })) {
            $original = $script:Account.Clone()
            foreach ($key in $change.Keys) { $script:Account[$key] = $change[$key] }
            Assert-Throws { Invoke-EppChinaGlobalSetup @arguments } 'public-cloud user session'
            $script:Account = $original
        }
        $script:Application.SignInAudience = 'AzureADMultipleOrgs'
        Assert-Throws { Invoke-EppChinaGlobalSetup @arguments } 'single-tenant'
        $script:Application.SignInAudience = 'AzureADMyOrg'
        $keyId = $script:Application.KeyCredentials[0].keyId
        $script:Application.KeyCredentials[0].keyId = [guid]::NewGuid().ToString()
        Assert-Throws { Invoke-EppChinaGlobalSetup @arguments } 'differs from the saved'
        $script:Application.KeyCredentials[0].keyId = $keyId
        Assert-Throws { Invoke-EppChinaGlobalSetup -TenantId $script:Tenant -ApplicationId $script:AppId -ConfigurationPath (Join-Path $Directory 'missing.json') } 'no saved private key'
        Assert ($script:Writes -eq $writes) 'Rejected contexts and certificates must not mutate Graph.'
        $script:Assignments.RemoveAt(1); $script:SkipGrant = $true
        Assert-Throws { Invoke-EppChinaGlobalSetup @arguments } 'missing Epp.Invoke or Microsoft Graph'
        Assert-Throws { Read-EppChinaGlobalConfiguration -Path $path } 'unverified'
        $script:SkipGrant = $false
        $null = Invoke-EppChinaGlobalSetup @arguments

        $damaged = $ready.Clone(); $damaged.privateKey = 'invalid-dpapi'
        Save-EppChinaGlobalState -Path (Join-Path $Directory 'damaged.json') -State $damaged
        Assert-Throws { Read-EppChinaGlobalState -Path (Join-Path $Directory 'damaged.json') } '.'
        $rsa = [Security.Cryptography.RSA]::Create(2048)
        $certificate = $null; $secret = $null
        try {
            $secret = ConvertTo-SecureString $rsa.ExportPkcs8PrivateKeyPem() -AsPlainText -Force
            $damaged = $ready.Clone(); $damaged.privateKey = ConvertFrom-SecureString $secret
            Assert-Throws { Assert-EppChinaKeyMaterial -State $damaged } 'does not match'
            $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=Expired', $rsa,
                [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $certificate = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-2), [DateTimeOffset]::UtcNow.AddDays(-1))
            $damaged.certificate = [Convert]::ToBase64String($certificate.RawData)
            Assert-Throws { Assert-EppChinaKeyMaterial -State $damaged } 'expired'
        } finally { foreach ($item in @($rsa, $certificate, $secret)) { if ($item) { $item.Dispose() } } }

        $verifyKey = @{} + $script:Application.KeyCredentials[0]
        $verifyKey.usage = 'Verify'; $verifyKey.keyId = [guid]::NewGuid().ToString()
        $script:Application.KeyCredentials = @($verifyKey)
        $script:Application.AppRoles = @(@{ Id = 'custom-role'; Value = 'Sms.Send'; IsEnabled = $true; AllowedMemberTypes = @('Application') })
        $script:Application.Api.RequestedAccessTokenVersion = $null
        $script:Application.IdentifierUris = @()
        $existingPath = Join-Path $Directory 'existing.json'
        $null = Invoke-EppChinaGlobalSetup -TenantId $script:Tenant -ApplicationId $script:AppId -ConfigurationPath $existingPath
        $configuration = Read-EppChinaGlobalConfiguration -Path $existingPath
        try {
            Assert ($script:Creates -eq 1 -and $configuration.GlobalTokenVersion -eq '1' -and
                $configuration.GlobalAudience -eq "api://$script:AppId" -and
                $script:Application.KeyCredentials.Count -eq 2 -and
                @($script:Application.KeyCredentials | Where-Object { $_.keyId -eq $verifyKey.keyId -and $_.usage -eq 'Verify' }).Count -eq 1 -and
                @($script:Application.AppRoles | Where-Object Value -eq 'Sms.Send').Count -eq 1) 'Reuse an existing default-v1 app, add its identifier URI, and preserve unrelated roles and Verify certificates.'
        } finally { $configuration.DecryptionKeyPem.Dispose() }
    } $directory
    Write-Host 'Automatic global creation, encrypted key handoff, retry, reuse, trust and certificate guards passed.'
} finally {
    Remove-Module -ModuleInfo $module -Force
    Remove-Item -LiteralPath $directory -Recurse -Force
}
