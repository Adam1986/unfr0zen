param(
    [string]$NestIP,
    [switch]$Rollback
)
$ErrorActionPreference = 'Stop'
function Test-NestIPv4([string]$Address) {
    if ($Address -notmatch '^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$') { return $false }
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
$expected = '0' * 64
if (!$Rollback) {
    $expected = ((Get-Content (Join-Path $dir 'nestlocal-armv7.sha256') -TotalCount 1) -split '\s+')[0].ToLowerInvariant()
    if ($expected -notmatch '^[a-f0-9]{64}$') { throw 'Invalid checksum file' }
    if ((Get-FileHash $binary -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expected) { throw 'Local binary checksum mismatch' }
}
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
if (!$Rollback) {
    Write-Host 'Before installing, you must have a NAND backup of this thermostat from the official Unfr0zen installer, stored safely on your computer.'
    Write-Host 'If you do not have one, cancel and use the official installer Backups page first: https://unfr0zen.com/integrations/#backup'
    if ((Read-Host 'Type BACKUP to confirm you have a usable NAND backup') -cne 'BACKUP') {
        Write-Host 'Installation cancelled. No changes made to the thermostat.'
        exit 1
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
$confirm = if ($Rollback) { 'ROLLBACK' } else { 'DEPLOY' }
if ((Read-Host "Type $confirm to $operation on $NestIP") -cne $confirm) { return }
Write-Host 'A successful operation will reboot the thermostat automatically.'
Write-Host 'Wake the Nest by pressing its ring (do not change the setpoint).'
[void](Read-Host 'Press Enter when it is awake; enter the SSH password promptly if requested')
$p = [Diagnostics.Process]::Start($info)
$transferFailed = $false
try {
    if (!$Rollback) {
        $stream = [IO.File]::OpenRead($binary)
        try { $stream.CopyTo($p.StandardInput.BaseStream) }
        catch { $transferFailed = $true }
        finally { $stream.Dispose() }
    }
} finally {
    try { $p.StandardInput.Close() } catch { $transferFailed = $true }
    $p.WaitForExit()
}
$code = $p.ExitCode
$p.Dispose()
if ($code -ne 0) {
    Write-Host "Deployment stopped (SSH exit $code). See the thermostat error above. If interrupted, check Monit/sleep before retrying."
    exit 1
}
if ($transferFailed) { Write-Host 'Transfer was interrupted; verify deployment status before retrying.'; exit 1 }
