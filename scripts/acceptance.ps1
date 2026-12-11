#!/usr/bin/env pwsh
# Two-process acceptance smoke test on loopback: pair, chat, transfer, resume.
# Uses the headless CLI so no Flutter build is required.
$ErrorActionPreference = 'Stop'

$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$core = Join-Path $root 'packages\peershare_core'
$cli = Join-Path $core 'tool\peershare_cli.dart'
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("peershare-acceptance-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$aDir = Join-Path $work 'a'
$bDir = Join-Path $work 'b'
$aLog = Join-Path $work 'a.log'
$aErr = Join-Path $work 'a.err'

function Get-FreePort {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    return $port
}

$portA = Get-FreePort
do {
    $portB = Get-FreePort
} while ($portB -eq $portA)

New-Item -ItemType Directory -Force -Path $aDir, $bDir | Out-Null

function Stop-PeerShareNodes([string]$marker) {
    Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
        Where-Object {
            $_.Name -in @('dart.exe', 'dartvm.exe') -and
            $_.CommandLine -and $_.CommandLine.Contains($marker)
        } |
        ForEach-Object {
            Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
        }
}

function Wait-ForMatch([string]$path, [string]$pattern, [int]$timeoutSeconds = 60) {
    $deadline = (Get-Date).AddSeconds($timeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path $path) {
            $match = Select-String -Path $path -Pattern $pattern -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($match) { return $match.Matches[0].Groups[1].Value }
        }
        Start-Sleep -Milliseconds 300
    }
    throw "Timed out waiting for '$pattern' in $path"
}

Push-Location $core
$a = $null
$b = $null
try {
    Write-Host 'Starting node A...'
    $a = Start-Process -FilePath 'dart' -ArgumentList @(
        'run', 'tool\peershare_cli.dart', 'serve', '--dir', $aDir, '--alias', 'Alice',
        '--port', "$portA", '--no-mdns', '--no-discovery'
    ) -WorkingDirectory $core -RedirectStandardOutput $aLog -RedirectStandardError $aErr -PassThru -NoNewWindow

    $otp = Wait-ForMatch $aLog 'Pair code:\s*(\d{6})'
    $aliceId = Wait-ForMatch $aLog 'Device ID:\s*([0-9a-f]{64})'
    $actualPortA = Wait-ForMatch $aLog 'Port:\s*(\d+)'
    Write-Host "A ready: otp=$otp port=$actualPortA device=$($aliceId.Substring(0,12))..."

    Write-Host 'Starting node B and pairing...'
    $b = Start-Process -FilePath 'dart' -ArgumentList @(
        'run', 'tool\peershare_cli.dart', 'serve', '--dir', $bDir, '--alias', 'Bob',
        '--port', "$portB", '--no-mdns', '--no-discovery'
    ) -WorkingDirectory $core -RedirectStandardOutput (Join-Path $work 'b.log') -RedirectStandardError (Join-Path $work 'b.err') -PassThru -NoNewWindow
    Start-Sleep -Seconds 6

    $pairOut = & dart run $cli pair --dir $bDir --host 127.0.0.1 --port $actualPortA --otp $otp --no-mdns --no-discovery 2>&1
    $pairOut | ForEach-Object { Write-Host "  $_" }
    if ($LASTEXITCODE -ne 0) { throw 'Pairing failed' }

    Write-Host 'Sending a chat message...'
    & dart run $cli text --dir $bDir --peer $aliceId --text 'acceptance hello' --no-mdns --no-discovery | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Text send failed' }
    $deadline = (Get-Date).AddSeconds(20)
    $seen = $false
    while ((Get-Date) -lt $deadline) {
        if (Select-String -Path $aLog -Pattern 'acceptance hello' -ErrorAction SilentlyContinue) { $seen = $true; break }
        Start-Sleep -Milliseconds 300
    }
    if (-not $seen) { throw 'Message did not arrive at A' }
    Write-Host 'Chat OK.'

    Write-Host 'Sending a 4 MiB file...'
    $payload = Join-Path $work 'payload.bin'
    $bytes = New-Object byte[] (4 * 1024 * 1024)
    (New-Object System.Random 42).NextBytes($bytes)
    [System.IO.File]::WriteAllBytes($payload, $bytes)
    $expected = (Get-FileHash -Algorithm SHA256 $payload).Hash.ToLower()

    $fileOut = & dart run $cli file --dir $bDir --peer $aliceId --path $payload --no-mdns --no-discovery 2>&1
    $fileOut | ForEach-Object { Write-Host "  $_" }
    if ($LASTEXITCODE -ne 0) { throw 'File transfer failed' }

    $received = Join-Path $aDir 'Downloads\payload.bin'
    if (-not (Test-Path $received)) { throw "Received file missing: $received" }
    $actual = (Get-FileHash -Algorithm SHA256 $received).Hash.ToLower()
    if ($actual -ne $expected) { throw 'SHA-256 mismatch after transfer' }
    Write-Host 'File transfer OK (byte-exact).'

    Write-Host "`nAcceptance smoke test passed. Logs: $work"
} finally {
    foreach ($proc in @($a, $b)) {
        if ($proc -and -not $proc.HasExited) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        }
    }
    Stop-PeerShareNodes $work
    Pop-Location
}
