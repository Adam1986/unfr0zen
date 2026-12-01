# Read-only native patch preparation. Nothing is installed on the Nest.
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot
function Test-NestIPv4([string]$Address) {
    if ($Address -notmatch '^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$') { return $false }
    foreach ($part in $Address.Split('.')) { if ([int]$part -gt 255) { return $false } }
    return $true
}
do {
    $NestIP = (Read-Host 'Nest IP address').Trim()
    if (!(Test-NestIPv4 $NestIP)) { Write-Host 'Enter a valid IPv4 address.' }
} until (Test-NestIPv4 $NestIP)
$tool = Join-Path $PSScriptRoot 'nlclient-patch-tool.exe'
$normal = Join-Path $PSScriptRoot 'normal\custom-screen.o'
$managed = Join-Path $PSScriptRoot 'managed\managed-custom-screen.o'
foreach ($line in Get-Content (Join-Path $PSScriptRoot 'SHA256SUMS')) {
    if ($line -notmatch '^([a-f0-9]{64})  (nlclient-patch-tool\.exe|normal/custom-screen\.o|managed/managed-custom-screen\.o)$') { throw 'Unexpected checksum entry' }
    $file = Join-Path $PSScriptRoot $Matches[2]
    $sha = $Matches[1]
    if ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() -ne $sha) { throw "Package checksum mismatch: $file" }
}
foreach ($file in @($tool,$normal,$managed)) { if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing $file" } }
$dir = Join-Path $PSScriptRoot ('local-preflight-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Path $dir)
$archive = Join-Path $dir 'native.tar'
$ssh = (Get-Command ssh.exe -ErrorAction Stop).Source
$tar = (Get-Command tar.exe -ErrorAction Stop).Source
Write-Host 'Read-only preparation: no service stops, firmware changes or reboot.'
Write-Host 'The native files remain on your computer. Do not upload or redistribute them.'
Write-Host 'Wake the Nest by pressing the ring and keep it awake during the transfer.'
[void](Read-Host 'Press Enter to connect and enter the SSH password promptly')
$info = New-Object Diagnostics.ProcessStartInfo
$info.FileName = $ssh
$info.Arguments = '-T -o ConnectTimeout=15 root@' + $NestIP + ' "tar -cf - -C / nestlabs/sbin/nlclient etc/unfr0zen/nlclient.undo.gz"'
$info.UseShellExecute = $false
$info.RedirectStandardOutput = $true
$p = [Diagnostics.Process]::Start($info)
try {
    $out = [IO.File]::Create($archive)
    try { $p.StandardOutput.BaseStream.CopyTo($out) } finally { $out.Dispose() }
    $p.WaitForExit()
    if ($p.ExitCode -ne 0) { throw 'Read-only SSH transfer failed; no changes made. Reawaken the Nest and retry.' }
} finally { $p.Dispose() }
$names = @(& $tar -tf $archive)
if ($LASTEXITCODE -ne 0 -or $names.Count -ne 2 -or
    !($names -ccontains 'nestlabs/sbin/nlclient') -or
    !($names -ccontains 'etc/unfr0zen/nlclient.undo.gz')) { throw 'Unexpected native archive; refusing extraction.' }
& $tar -xf $archive -C $dir
if ($LASTEXITCODE -ne 0) { throw 'Archive extraction failed.' }
$native = Join-Path $dir 'nestlabs\sbin\nlclient'
$journal = Join-Path $dir 'etc\unfr0zen\nlclient.undo.gz'
Write-Host "Installed native SHA256: $((Get-FileHash -LiteralPath $native -Algorithm SHA256).Hash.ToLowerInvariant())"
Write-Host "Undo journal SHA256: $((Get-FileHash -LiteralPath $journal -Algorithm SHA256).Hash.ToLowerInvariant())"
& $tool --prepare-supply $native $journal $normal $managed (Join-Path $dir 'candidate')
if ($LASTEXITCODE -ne 0) { throw "Offline preparation refused. Original files remain private in $dir. No device changes made." }
Get-Content (Join-Path $dir 'candidate\manifest.json')
Write-Host 'Offline candidate prepared. Do not install manually.'
