# Read-only offline generation. No device writes.
param(
    [Parameter(Mandatory=$true)][string]$InstalledNative,
    [Parameter(Mandatory=$true)][string]$OriginalJournal,
    [Parameter(Mandatory=$true)][string]$OutputDirectory,
    [string]$NormalObject=(Join-Path $PSScriptRoot 'normal/custom-screen.o'),
    [string]$ManagedObject=(Join-Path $PSScriptRoot 'managed/managed-custom-screen.o')
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'local-native.ps1')
function Read-LocalFile([string]$Path,[long]$Limit) {
    $f=Get-Item -LiteralPath $Path
    Assert-Local (!$f.PSIsContainer -and $f.Length -gt 0 -and $f.Length -le $Limit) "Invalid input file $Path"
    return ,([IO.File]::ReadAllBytes($f.FullName))
}
Assert-Local (!(Test-Path -LiteralPath $OutputDirectory)) 'Output directory exists'
$installed=Read-LocalFile $InstalledNative 33554432
$original=Read-LocalFile $OriginalJournal 1048576
$normal=Read-LocalFile $NormalObject 1048576
$managed=Read-LocalFile $ManagedObject 1048576
Assert-Local ((Get-NativeSha256 $installed) -ceq $LocalNativeProfile.installed) 'Unsupported installed image'
$previous=Read-NativeJournal $original
Assert-Local ($previous.StockHash -ceq $LocalNativeProfile.stock -and $previous.OutputHash -ceq $LocalNativeProfile.installed) 'Incompatible original journal'
$stock=Invoke-NativeJournal -Source $installed -Journal $previous -Reverse
[void](Invoke-NativeJournal -Source $stock -Journal $previous)
Write-Host 'Locally linking the official and managed open-source native objects...'
[void](Build-LocalNative $stock $normal -Normal)
$candidate=Build-LocalNative $stock $managed
$raw=New-LocalRawJournal $stock $candidate
Assert-Local ((Get-NativeSha256 $raw) -ceq $LocalNativeProfile.raw_journal) 'Generated expanded journal checksum mismatch'
$compressed=Compress-LocalJournal $raw
$journal=Read-NativeJournal $compressed
[void](Invoke-NativeJournal -Source $stock -Journal $journal)
[void](Invoke-NativeJournal -Source $candidate -Journal $journal -Reverse)
$dir=New-Item -ItemType Directory -Path $OutputDirectory -ErrorAction Stop
[IO.File]::WriteAllBytes((Join-Path $dir.FullName 'nlclient.candidate'),$candidate)
[IO.File]::WriteAllBytes((Join-Path $dir.FullName 'nlclient.undo.gz'),$compressed)
Write-Host "Verified stock SHA256: $($LocalNativeProfile.stock)"
Write-Host "Verified candidate SHA256: $($LocalNativeProfile.managed)"
Write-Host "Verified reconstructed journal content SHA256: $($LocalNativeProfile.raw_journal)"
Write-Host 'Offline patch generation and reverse verification succeeded. No device changes made.'
