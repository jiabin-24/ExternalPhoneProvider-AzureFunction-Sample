#Requires -Version 7.0
[CmdletBinding()]
param(
    [switch]$China,
    [string]$OutputPath = (Join-Path $PSScriptRoot $(if ($China) { 'artifacts\dotnet\aliyun-21v.zip' } else { 'artifacts\dotnet\released-package.zip' }))
)

$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot 'dotnet'
$archive = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
if (Test-Path -LiteralPath $archive) { [IO.File]::Delete($archive) }
$temporary = Join-Path ([IO.Path]::GetTempPath()) ('epp-dotnet-' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $temporary 'app'
$runtime = if ($China) { 'win-x64' } else { 'linux-x64' }

try {
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    dotnet publish (Join-Path $source 'dotnet.csproj') --configuration Release --runtime $runtime `
        --self-contained false -p:UseAppHost=false "-p:AliyunChina=$($China.IsPresent)" --output $stage --nologo
    if ($LASTEXITCODE -ne 0) { throw '.NET publish failed.' }
    foreach ($name in @('host.json', 'dotnet.dll', 'dotnet.runtimeconfig.json', 'worker.config.json', 'extensions.json', '.azurefunctions')) {
        if (-not (Test-Path -LiteralPath (Join-Path $stage $name))) { throw "Missing .NET publish output: $name." }
    }
    if ($China) {
        Set-Content -LiteralPath (Join-Path $stage 'aliyun-21v.json') -Value '{"provider":"aliyun-21v"}'
    }
    $zip = Join-Path $temporary 'app.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip)
    New-Item -ItemType Directory -Path (Split-Path $archive) -Force | Out-Null
    [IO.File]::Move($zip, $archive)
    Write-Host "Framework-dependent .NET 11 $runtime ZIP created."
    Get-Item -LiteralPath $archive | Select-Object FullName, Length
} finally {
    if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Recurse -Force }
}