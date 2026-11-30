param(
    [string]$NestIP,
    [switch]$Rollback
)
$ErrorActionPreference = 'Stop'
function Test-NestIPv4([string]$Address) {
    if ($Address -notmatch '^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}
$operation = if ($Rollback) { 'rollback' } else { 'install' }
$dir = $PSScriptRoot
$binary = Join-Path $dir 'nestlocal-armv7'
$expected = ((Get-Content (Join-Path $dir 'nestlocal-armv7.sha256') -TotalCount 1) -split '\s+')[0].ToLowerInvariant()
if ($expected -notmatch '^[a-f0-9]{64}$') { throw 'Invalid checksum file' }
if (!$Rollback -and (Get-FileHash $binary -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) { throw 'Local binary checksum mismatch' }
$remote = "operation=$operation; expected=$expected" + [char]10 + ([IO.File]::ReadAllText((Join-Path $dir 'remote-deploy.sh')).Replace([string][char]13,''))
# Use password pre-entry automatically if the local SSH helper is ready.
$helper = Join-Path $dir 'deploy-password.py'
$python = Get-Command py.exe -ErrorAction SilentlyContinue
$pythonArgs = @()
if ($python) { $pythonArgs = @('-3') }
else { $python = Get-Command python.exe -ErrorAction SilentlyContinue }
if ($python -and (Test-Path $helper)) {
    # Suppress probe diagnostics; Windows may have Python without Paramiko.
    & $python.Source @pythonArgs $helper --available $NestIP 2>$null
    if ($LASTEXITCODE -eq 0) {
        & $python.Source @pythonArgs $helper $NestIP $operation $expected
        if ($LASTEXITCODE -ne 0) { throw "Deployment failed ($LASTEXITCODE); check Monit/sleep if connected" }
        return
    }
}
Write-Host 'Using standard SSH authentication; enter the password when prompted.'
function Quote-Native([string]$s) {
    '"' + [regex]::Replace([regex]::Replace($s, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1') + '"'
}
$info = New-Object Diagnostics.ProcessStartInfo
$info.FileName = (Get-Command ssh.exe -ErrorAction Stop).Source
$info.Arguments = "-T -o ConnectTimeout=15 -o ConnectionAttempts=3 root@$NestIP " + (Quote-Native $remote)
$info.UseShellExecute = $false
$info.RedirectStandardInput = $true
if ((Read-Host "Type DEPLOY to $operation on $NestIP") -cne 'DEPLOY') { return }
Write-Host 'Wake the Nest by pressing its ring (do not change the setpoint).'
[void](Read-Host 'Press Enter when it is awake; enter the SSH password promptly if requested')
$p = [Diagnostics.Process]::Start($info)
try {
    if (!$Rollback) {
        $stream = [IO.File]::OpenRead($binary)
        try { $stream.CopyTo($p.StandardInput.BaseStream) } finally { $stream.Dispose() }
    }
} finally {
    $p.StandardInput.Close()
    $p.WaitForExit()
}
if ($p.ExitCode -ne 0) { throw "SSH deployment failed ($($p.ExitCode)); wake the Nest, reconnect and check Monit/sleep. Do not retry until the previous deployment has finished." }
) { return $false }
    foreach ($part in $Address.Split('.')) {
        if ([int]$part -gt 255) { return $false }
    }
    return $true
}
if (-not $PSBoundParameters.ContainsKey('NestIP')) {
    do {
        $NestIP = (Read-Host 'Nest IP address').Trim()
        if (-not (Test-NestIPv4 $NestIP)) { Write-Host 'Enter a valid IPv4 address, for example 192.168.0.123.' }
    } until (Test-NestIPv4 $NestIP)
} elseif (-not (Test-NestIPv4 $NestIP)) { throw 'Invalid IPv4 address' }
$operation = if ($Rollback) { 'rollback' } else { 'install' }
$dir = $PSScriptRoot
$binary = Join-Path $dir 'nestlocal-armv7'
$expected = ((Get-Content (Join-Path $dir 'nestlocal-armv7.sha256') -TotalCount 1) -split '\s+')[0].ToLowerInvariant()
if ($expected -notmatch '^[a-f0-9]{64}$') { throw 'Invalid checksum file' }
if (!$Rollback -and (Get-FileHash $binary -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) { throw 'Local binary checksum mismatch' }
$remote = "operation=$operation; expected=$expected" + [char]10 + ([IO.File]::ReadAllText((Join-Path $dir 'remote-deploy.sh')).Replace([string][char]13,''))
# Use password pre-entry automatically if the local SSH helper is ready.
$helper = Join-Path $dir 'deploy-password.py'
$python = Get-Command py.exe -ErrorAction SilentlyContinue
$pythonArgs = @()
if ($python) { $pythonArgs = @('-3') }
else { $python = Get-Command python.exe -ErrorAction SilentlyContinue }
if ($python -and (Test-Path $helper)) {
    # Suppress probe diagnostics; Windows may have Python without Paramiko.
    & $python.Source @pythonArgs $helper --available $NestIP 2>$null
    if ($LASTEXITCODE -eq 0) {
        & $python.Source @pythonArgs $helper $NestIP $operation $expected
        if ($LASTEXITCODE -ne 0) { throw "Deployment failed ($LASTEXITCODE); check Monit/sleep if connected" }
        return
    }
}
Write-Host 'Using standard SSH authentication; enter the password when prompted.'
function Quote-Native([string]$s) {
    '"' + [regex]::Replace([regex]::Replace($s, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1') + '"'
}
$info = New-Object Diagnostics.ProcessStartInfo
$info.FileName = (Get-Command ssh.exe -ErrorAction Stop).Source
$info.Arguments = "-T -o ConnectTimeout=15 -o ConnectionAttempts=3 root@$NestIP " + (Quote-Native $remote)
$info.UseShellExecute = $false
$info.RedirectStandardInput = $true
if ((Read-Host "Type DEPLOY to $operation on $NestIP") -cne 'DEPLOY') { return }
Write-Host 'Wake the Nest by pressing its ring (do not change the setpoint).'
[void](Read-Host 'Press Enter when it is awake; enter the SSH password promptly if requested')
$p = [Diagnostics.Process]::Start($info)
try {
    if (!$Rollback) {
        $stream = [IO.File]::OpenRead($binary)
        try { $stream.CopyTo($p.StandardInput.BaseStream) } finally { $stream.Dispose() }
    }
} finally {
    $p.StandardInput.Close()
    $p.WaitForExit()
}
if ($p.ExitCode -ne 0) { throw "SSH deployment failed ($($p.ExitCode)); wake the Nest, reconnect and check Monit/sleep. Do not retry until the previous deployment has finished." }
