param([switch]$Rollback)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$dir=$PSScriptRoot
function Quote-Native([string]$s) {
    '"' + [regex]::Replace([regex]::Replace($s, '(\\*)"', '$1$1\"'), '(\\+)$', '$1$1') + '"'
}
function Valid-IP([string]$s) {
    if ($s -notmatch '^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$') { return $false }
    foreach ($v in $s.Split('.')) { if ([int]$v -gt 255) { return $false } }
    return $true
}
function Check-Hash([string]$Path,[string]$Expected) {
    if ($Expected -cnotmatch '^[a-f0-9]{64}$' -or
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() -cne $Expected) { throw "Checksum mismatch: $Path" }
}
$archiveBytes=0; $expected='0'*64; $originalJournal='0'*64; $min=0; $max=0; $staging=$null
$operation=if ($Rollback) {'rollback'} else {'install'}
if (!$Rollback) {
    Write-Host 'Pilot only: official Unfr0zen v0.6.1, reviewed 6.4-8 native image, OpenTherm, MQTT for write control.'
    Write-Host 'Restore the standard OpenTherm test to official v0.6.1 first. Disable any automations that could change supply temperature.'
    if ((Read-Host 'Type BACKUP to confirm a verified NAND backup of THIS thermostat and physical recovery access') -cne 'BACKUP') { return }
    $candidate=Read-Host 'Path to the candidate folder created by the successful script-only verification'
    $candidate=$candidate.Trim().Trim('"')
    $native=Join-Path $candidate 'nlclient.candidate'
    $journal=Join-Path $candidate 'nlclient.undo.gz'
    Check-Hash $native '659aa48b5a4b1c2a2e0b40f2e4633301c1985282959fe91698ade254c0dc13a1'
    Check-Hash $journal 'df64d5919a317ff8a4cdb602f5c2d5a0e559141db6320fac0d16f7a4319b101a'
    $originalJournal='77cb486440decfb8945c472e65737e1bc371c4141bd400a281fcc17d627b3b77'
    $binary=Join-Path $dir 'nestlocal-armv7'
    $expected=((Get-Content (Join-Path $dir 'nestlocal-armv7.sha256') -TotalCount 1) -split '\s+')[0]
    Check-Hash $binary $expected
    Write-Host 'Choose the permitted maximum-supply setting range for your heating system, not a generic boiler range. Installation does not change the current setting.'
    do {
        $lo=Read-Host 'Minimum permitted setting (whole degrees C)'
        $hi=Read-Host 'Maximum permitted setting (whole degrees C)'
    } until ($lo -match '^[1-9][0-9]?$' -and $hi -match '^([1-9][0-9]?|100)$' -and [int]$lo -lt [int]$hi)
    $min=[int]$lo; $max=[int]$hi
}
do { $ip=(Read-Host 'Nest IP address').Trim() } until (Valid-IP $ip)
$confirm=if ($Rollback) {'ROLLBACK'} else {'DEPLOY'}
if ((Read-Host "Type $confirm to $operation on $ip") -cne $confirm) { return }
try {
    if (!$Rollback) {
        $staging=Join-Path ([IO.Path]::GetTempPath()) ('ot-supply-'+[guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $staging)
        Copy-Item -LiteralPath $native -Destination (Join-Path $staging 'nlclient.candidate')
        Copy-Item -LiteralPath $journal -Destination (Join-Path $staging 'nlclient.undo.gz')
        Copy-Item -LiteralPath $binary -Destination (Join-Path $staging 'nestlocal-armv7')
        $archive=Join-Path $staging 'input.tar'
        & (Get-Command tar.exe).Source -cf $archive -C $staging nlclient.candidate nlclient.undo.gz nestlocal-armv7
        if ($LASTEXITCODE -ne 0) { throw 'Could not prepare transfer archive' }
        $archiveBytes=(Get-Item -LiteralPath $archive).Length
    }
    $remote="operation=$operation; expected=$expected; original_journal=$originalJournal; min=$min; max=$max; archive_bytes=$archiveBytes" + [char]10 +
        ([IO.File]::ReadAllText((Join-Path $dir 'remote-deploy.sh')).Replace([string][char]13,''))
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=(Get-Command ssh.exe).Source
    $info.Arguments="-T -o ConnectTimeout=15 root@$ip " + (Quote-Native $remote)
    $info.UseShellExecute=$false
    $info.RedirectStandardInput=$true
    Write-Host 'A successful operation reboots the thermostat. Wake the Nest now and authenticate promptly.'
    [void](Read-Host 'Press Enter when awake')
    $p=[Diagnostics.Process]::Start($info)
    $failed=$false
    try {
        if (!$Rollback) {
            $stream=[IO.File]::OpenRead($archive)
            try { $stream.CopyTo($p.StandardInput.BaseStream) } catch { $failed=$true } finally { $stream.Dispose() }
        }
    } finally {
        try { $p.StandardInput.Close() } catch { $failed=$true }
        $p.WaitForExit()
        $code=$p.ExitCode
        $p.Dispose()
    }
    if ($code -ne 0 -or $failed) { throw "SSH/transfer failure ($code). Check remote output and physical operation; do not blindly retry." }
} finally {
    if ($staging -and (Test-Path -LiteralPath $staging)) { Remove-Item -LiteralPath $staging -Recurse -Force }
}
