param([switch]$Rollback,[switch]$Verify,[switch]$Enable)
if (@($Rollback,$Verify,$Enable).Where({$_}).Count -gt 1) { throw 'Choose one operation.' }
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
# Retrieve only regular native files in a read-only SSH session. Use binary
# streams (Windows PowerShell 5.1 redirection would corrupt the archive).
function Get-CurrentNative([string]$Ip,[string]$Destination) {
    $command = 'set -eu; n=/nestlabs/sbin/nlclient; j=/etc/unfr0zen/nlclient.undo.gz; [ "$(id -u)" = 0 ]; [ "$(uname -m)" = armv7l ]; [ -e /sys/bus/platform/devices/0.sensor-mcu-gpios/detect#/value ]; case "$(cat /etc/unfr0zen/version)" in "unfr0zen v0.6.1"|"unfr0zen 0.6.1"|v0.6.1|0.6.1) ;; *) echo "Official v0.6.1 required" >&2; exit 1;; esac; for f in "$n" "$j"; do [ -f "$f" ] && [ ! -L "$f" ] || exit 1; done; [ "$(sha256sum "$n" | awk ''{print $1}'')" = d382a5571fa8d8e83016c7ee3ec7104560ffc4d63f57b041654d16ddfc5db12e ] || { echo "Unsupported native image" >&2; exit 1; }; d=/media/scratch/.unfr0zen; h=$(sha256sum "$d/bin/nestlocal" | awk ''{print $1}''); official=$(awk ''$2=="bin/nestlocal" {print $1}'' "$d/manifest"); case "$h" in "$official"|5d64c7e6b339cd6f623bb2c4e2292f371ebe87a03e0eeeeabb63b695b30f0926) ;; *) echo "Unsupported daemon baseline" >&2; exit 1;; esac; tar -cf - -C / nestlabs/sbin/nlclient etc/unfr0zen/nlclient.undo.gz'
    $archive = Join-Path $Destination 'native.tar'
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = (Get-Command ssh.exe -ErrorAction Stop).Source
    $info.Arguments = "-T -o ConnectTimeout=15 root@$Ip " + (Quote-Native $command)
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    Write-Host 'Read-only preflight. Wake the Nest and enter the SSH password promptly.'
    [void](Read-Host 'Press Enter when awake')
    $p = [Diagnostics.Process]::Start($info)
    try {
        $out = [IO.File]::Create($archive)
        try {
            $buffer = New-Object byte[] 8192
            while (($n = $p.StandardOutput.BaseStream.Read($buffer,0,$buffer.Length)) -gt 0) {
                if ($out.Length + $n -gt 34603008) { throw 'Native archive exceeds size limit' }
                $out.Write($buffer,0,$n)
            }
        } finally { $out.Dispose() }
        $p.WaitForExit()
        if ($p.ExitCode -ne 0) { throw 'Read-only preflight refused or interrupted; no thermostat changes made.' }
    } finally {
        if (!$p.HasExited) { $p.Kill(); $p.WaitForExit() }
        $p.Dispose()
    }
    $tar = (Get-Command tar.exe -ErrorAction Stop).Source
    $names = @(& $tar -tf $archive)
    if ($LASTEXITCODE -ne 0 -or $names.Count -ne 2 -or
        !($names -ccontains 'nestlabs/sbin/nlclient') -or
        !($names -ccontains 'etc/unfr0zen/nlclient.undo.gz')) { throw 'Unexpected native archive' }
    $listing = @(& $tar -tvf $archive)
    if ($LASTEXITCODE -ne 0 -or $listing.Count -ne 2 -or @($listing | Where-Object { $_ -notmatch '^-' }).Count -ne 0) { throw 'Unexpected native archive entry type' }
    & $tar -xf $archive -C $Destination
    if ($LASTEXITCODE -ne 0) { throw 'Native archive extraction failed' }
    Remove-Item -LiteralPath $archive
}
$archiveBytes=0; $expected='0'*64; $originalJournal='0'*64; $managedJournal='0'*64; $staging=$null
$operation=if ($Rollback) {'rollback'} elseif ($Verify) {'verify'} elseif ($Enable) {'enable'} else {'install'}
if ($operation -eq 'install') {
    Write-Host 'Experimental maximum supply control: official Unfr0zen v0.6.1, reviewed 6.4-8 native image, OpenTherm, MQTT/Zigbee/Matter controls.'
    Write-Host 'Official v0.6.1 or reviewed OpenTherm public testing r5 supported directly. Disable supply-temperature automations first.'
    if ((Read-Host 'Type BACKUP to confirm a verified NAND backup of THIS thermostat and physical recovery access') -cne 'BACKUP') { return }
    $normal=Join-Path $dir 'normal/custom-screen.o'
    $managed=Join-Path $dir 'managed/managed-custom-screen.o'
    Check-Hash $normal '741ff0e23aa4555406f73b06b4d5c9c583d8b7b465493ea924354fd9fd852b7f'
    Check-Hash $managed 'f97f12beb2d38f8025df9d4ce551b045307116eb422b2c07352b58219e66cf76'
    $binary=Join-Path $dir 'nestlocal-armv7'
    $expected=((Get-Content (Join-Path $dir 'nestlocal-armv7.sha256') -TotalCount 1) -split '\s+')[0]
    Check-Hash $binary $expected
    Write-Host 'Using the Nest Pro Setup setting range (1-100 C). Your current maximum is unchanged.'
}
do { $ip=(Read-Host 'Nest IP address').Trim() } until (Valid-IP $ip)
$confirm=if ($Rollback) {'ROLLBACK'} elseif ($Verify) {'VERIFY'} elseif ($Enable) {'ENABLE'} else {'DEPLOY'}
try {
    if ($operation -eq 'install') {
        $staging=Join-Path ([IO.Path]::GetTempPath()) ('ot-supply-'+[guid]::NewGuid().ToString('N'))
        [void](New-Item -ItemType Directory -Path $staging)
        Get-CurrentNative $ip $staging
        $installed=Join-Path $staging 'nestlabs/sbin/nlclient'
        $oldJournal=Join-Path $staging 'etc/unfr0zen/nlclient.undo.gz'
        $originalJournal=(Get-FileHash -LiteralPath $oldJournal -Algorithm SHA256).Hash.ToLowerInvariant()
        $candidate=Join-Path $staging 'candidate'
        & (Join-Path $dir 'apply-local.ps1') -InstalledNative $installed -OriginalJournal $oldJournal -NormalObject $normal -ManagedObject $managed -OutputDirectory $candidate
        $native=Join-Path $candidate 'nlclient.candidate'
        $journal=Join-Path $candidate 'nlclient.undo.gz'
        Check-Hash $native '659aa48b5a4b1c2a2e0b40f2e4633301c1985282959fe91698ade254c0dc13a1'
        $managedJournal=(Get-FileHash -LiteralPath $journal -Algorithm SHA256).Hash.ToLowerInvariant()
        Copy-Item -LiteralPath $native -Destination (Join-Path $staging 'nlclient.candidate')
        Copy-Item -LiteralPath $journal -Destination (Join-Path $staging 'nlclient.undo.gz')
        Copy-Item -LiteralPath $binary -Destination (Join-Path $staging 'nestlocal-armv7')
        $archive=Join-Path $staging 'input.tar'
        & (Get-Command tar.exe).Source -cf $archive -C $staging nlclient.candidate nlclient.undo.gz nestlocal-armv7
        if ($LASTEXITCODE -ne 0) { throw 'Could not prepare transfer archive' }
        $archiveBytes=(Get-Item -LiteralPath $archive).Length
    }
    if ($Enable) { Write-Host 'Disable any supply-temperature automations first. This enables the native 1-100 C setting range without changing the current temperature; a normal reboot follows.' }
    if ((Read-Host "Type $confirm to $operation on $ip") -cne $confirm) { return }
    $remote="operation=$operation; expected=$expected; original_journal=$originalJournal; managed_journal=$managedJournal; archive_bytes=$archiveBytes" + [char]10 +
        ([IO.File]::ReadAllText((Join-Path $dir 'remote-deploy.sh')).Replace([string][char]13,''))
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=(Get-Command ssh.exe).Source
    $info.Arguments="-T -o ConnectTimeout=15 root@$ip " + (Quote-Native $remote)
    $info.UseShellExecute=$false
    $info.RedirectStandardInput=$true
    if ($Verify) { Write-Host 'Read-only postboot checks. No services stopped or files changed.' }
    elseif ($Enable) { Write-Host 'Checking the installed pilot before creating the write opt-in and rebooting. No binaries will be replaced.' }
    else { Write-Host 'A successful operation reboots the thermostat. Installation enables guarded supply control without changing the temperature.' }
    Write-Host 'Wake the Nest now and authenticate promptly.'
    [void](Read-Host 'Press Enter when awake')
    $p=[Diagnostics.Process]::Start($info)
    $failed=$false
    try {
        if ($operation -eq 'install') {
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
