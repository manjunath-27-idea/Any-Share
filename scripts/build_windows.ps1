#!/usr/bin/env pwsh
# Build the Windows release bundle. Requires the Visual Studio C++ workload.
$ErrorActionPreference = 'Stop'

$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$app = Join-Path $root 'app'
$dist = Join-Path $root 'dist\windows'

if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    throw 'flutter is not on PATH. Install the Flutter SDK first.'
}

Push-Location $app
try {
    flutter pub get
    if ($LASTEXITCODE -ne 0) { throw 'flutter pub get failed' }

    flutter analyze
    if ($LASTEXITCODE -ne 0) { throw 'flutter analyze failed' }

    flutter build windows --release
    if ($LASTEXITCODE -ne 0) {
        throw 'flutter build windows failed. Install the Visual Studio "Desktop development with C++" workload.'
    }

    New-Item -ItemType Directory -Force -Path $dist | Out-Null
    $bundle = Join-Path $app 'build\windows\x64\runner\Release'
    if (-not (Test-Path $bundle)) {
        $bundle = Join-Path $app 'build\windows\runner\Release'
    }
    Copy-Item -Recurse -Force (Join-Path $bundle '*') $dist
    $zip = Join-Path $root 'dist\Any-Share-windows-x64.zip'
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path (Join-Path $dist '*') -DestinationPath $zip
    Write-Host "`nWindows bundle: $dist"
    Write-Host "Portable zip:   $zip"
    Write-Host 'Reminder: allow peershare_app.exe through the firewall for Private networks.'
} finally {
    Pop-Location
}
