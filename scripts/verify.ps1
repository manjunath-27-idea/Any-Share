#!/usr/bin/env pwsh
# Verify the core and the Flutter shell: analyze + tests.
$ErrorActionPreference = 'Stop'

$root = Resolve-Path (Join-Path $PSScriptRoot '..')

Push-Location (Join-Path $root 'packages\peershare_core')
try {
    dart pub get
    dart analyze
    if ($LASTEXITCODE -ne 0) { throw 'core analyze failed' }
    dart test
    if ($LASTEXITCODE -ne 0) { throw 'core tests failed' }
} finally {
    Pop-Location
}

Push-Location (Join-Path $root 'app')
try {
    flutter pub get
    flutter analyze
    if ($LASTEXITCODE -ne 0) { throw 'app analyze failed' }
    flutter test
    if ($LASTEXITCODE -ne 0) { throw 'app tests failed' }
} finally {
    Pop-Location
}

Write-Host "`nAll analyzers and tests passed."
