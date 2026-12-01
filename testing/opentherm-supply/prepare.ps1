# Read-only local verification. No services stopped or device files changed.
# Run without arguments to retrieve the exact installed image and journal
# over SSH, or use both paths to reuse copies previously retrieved.
param([string]$InstalledNative,[string]$OriginalJournal)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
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

if ([bool]$InstalledNative -ne [bool]$OriginalJournal) { throw 'Specify both local inputs or neither.' }
$normal=Join-Path $PSScriptRoot 'normal/custom-screen.o'
$managed=Join-Path $PSScriptRoot 'managed/managed-custom-screen.o'
Check-Hash $normal '741ff0e23aa4555406f73b06b4d5c9c583d8b7b465493ea924354fd9fd852b7f'
Check-Hash $managed 'f97f12beb2d38f8025df9d4ce551b045307116eb422b2c07352b58219e66cf76'
$staging=Join-Path ([IO.Path]::GetTempPath()) ('ot-supply-verify-'+[guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $staging)
try {
    if (!$InstalledNative) {
        do { $ip=(Read-Host 'Nest IP address').Trim() } until (Valid-IP $ip)
        Get-CurrentNative $ip $staging
        $InstalledNative=Join-Path $staging 'nestlabs/sbin/nlclient'
        $OriginalJournal=Join-Path $staging 'etc/unfr0zen/nlclient.undo.gz'
    } else { Write-Host 'Using existing private local inputs. No SSH connection.' }
    & (Join-Path $PSScriptRoot 'apply-local.ps1') -InstalledNative $InstalledNative -OriginalJournal $OriginalJournal -NormalObject $normal -ManagedObject $managed -OutputDirectory (Join-Path $staging 'candidate')
    Write-Host 'Read-only verification passed. Temporary native files will be removed.'
} finally { Remove-Item -LiteralPath $staging -Recurse -Force }
