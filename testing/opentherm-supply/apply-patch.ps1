# Offline preparation only. Do not install the candidate manually.
param(
    [Parameter(Mandatory=$true)][string]$InstalledNative,
    [Parameter(Mandatory=$true)][string]$OriginalJournal,
    [Parameter(Mandatory=$true)][string]$ManagedJournal,
    [Parameter(Mandatory=$true)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'native-journal.ps1')
$stockHash='d28f3e8ec232c4ef122f72ceb1028ddf480a0ad8454677bfc9e818a13cbb7c52'
$installedHash='d382a5571fa8d8e83016c7ee3ec7104560ffc4d63f57b041654d16ddfc5db12e'
$managedHash='659aa48b5a4b1c2a2e0b40f2e4633301c1985282959fe91698ade254c0dc13a1'
$managedJournalHash='df64d5919a317ff8a4cdb602f5c2d5a0e559141db6320fac0d16f7a4319b101a'
function Read-LimitedFile([string]$Path,[long]$Limit) {
    $file = Get-Item -LiteralPath $Path
    if ($file.PSIsContainer -or $file.Length -gt $Limit) { throw "Invalid input file: $Path" }
    return ,([IO.File]::ReadAllBytes($file.FullName))
}
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Output directory already exists; no files overwritten' }
$installed = Read-LimitedFile $InstalledNative 33554432
if ((Get-NativeSha256 $installed) -cne $installedHash) { throw 'Unsupported installed native binary; refusing to patch' }
$originalBytes = Read-LimitedFile $OriginalJournal 1048576
$managedBytes = Read-LimitedFile $ManagedJournal 1048576
if ((Get-NativeSha256 $managedBytes) -cne $managedJournalHash) { throw 'Managed journal SHA256 mismatch' }
$original = Read-NativeJournal $originalBytes
$managed = Read-NativeJournal $managedBytes
if ($original.StockHash -cne $stockHash -or $original.OutputHash -cne $installedHash -or
    $managed.StockHash -cne $stockHash -or $managed.OutputHash -cne $managedHash) { throw 'Incompatible native journal hashes' }
$stock = Invoke-NativeJournal -Source $installed -Journal $original -Reverse
[void](Invoke-NativeJournal -Source $stock -Journal $original)
$candidate = Invoke-NativeJournal -Source $stock -Journal $managed
[void](Invoke-NativeJournal -Source $candidate -Journal $managed -Reverse)
$dir = New-Item -ItemType Directory -Path $OutputDirectory -ErrorAction Stop
[IO.File]::WriteAllBytes((Join-Path $dir.FullName 'nlclient.candidate'),$candidate)
[IO.File]::WriteAllBytes((Join-Path $dir.FullName 'nlclient.undo.gz'),$managedBytes)
Write-Host "Verified stock SHA256: $stockHash"
Write-Host "Verified candidate SHA256: $managedHash"
Write-Host "Verified managed journal SHA256: $managedJournalHash"
Write-Host 'Offline patch application and reverse verification succeeded. No device changes made.'
