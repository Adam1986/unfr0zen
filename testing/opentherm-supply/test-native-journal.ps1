$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'native-journal.ps1')
function Assert-Refused([scriptblock]$Action) {
    $rejected=$false
    try { & $Action | Out-Null } catch { $rejected=$true }
    if (!$rejected) { throw 'Invalid journal or input accepted' }
}
[byte[]]$stock = @(1,2,3,4)
[byte[]]$target = @(1,9,3,4,7,8)
function Make-TestJournal([switch]$Overlap,[switch]$WrongBefore,[switch]$Trailing) {
    $ms = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter($ms)
    $writer.Write([Text.Encoding]::ASCII.GetBytes('UFP1'))
    $writer.Write([uint32]4); $writer.Write([uint32]6)
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $writer.Write($sha.ComputeHash($stock)); $writer.Write($sha.ComputeHash($target)) } finally { $sha.Dispose() }
    if ($Overlap) { $writer.Write([uint32]3) } else { $writer.Write([uint32]2) }
    $writer.Write([uint32]1); $writer.Write([uint32]1); $writer.Write([uint32]1)
    if ($WrongBefore) { $writer.Write([byte]5) } else { $writer.Write([byte]2) }
    $writer.Write([byte]9)
    if ($Overlap) {
        $writer.Write([uint32]1); $writer.Write([uint32]1); $writer.Write([uint32]1)
        $writer.Write([byte]2); $writer.Write([byte]9)
    }
    $writer.Write([uint32]4); $writer.Write([uint32]0); $writer.Write([uint32]2)
    $writer.Write([byte[]]@(7,8))
    if ($Trailing) { $writer.Write([byte]0) }
    $writer.Flush()
    $compressed=New-Object IO.MemoryStream
    $gz=New-Object IO.Compression.GZipStream($compressed,[IO.Compression.CompressionMode]::Compress,$true)
    try { $bytes=$ms.ToArray(); $gz.Write($bytes,0,$bytes.Length) } finally { $gz.Dispose(); $writer.Dispose(); $ms.Dispose() }
    try { return ,$compressed.ToArray() } finally { $compressed.Dispose() }
}
$journal = Read-NativeJournal (Make-TestJournal)
$forward = Invoke-NativeJournal -Source $stock -Journal $journal
$backward = Invoke-NativeJournal -Source $forward -Journal $journal -Reverse
if ((Get-NativeSha256 $forward) -cne (Get-NativeSha256 $target) -or
    (Get-NativeSha256 $backward) -cne (Get-NativeSha256 $stock)) { throw 'Roundtrip failed' }
Assert-Refused { Invoke-NativeJournal -Source ([byte[]]@(0,2,3,4)) -Journal $journal }
Assert-Refused { Read-NativeJournal (Make-TestJournal -Overlap) }
Assert-Refused { Read-NativeJournal (Make-TestJournal -Trailing) }
Assert-Refused { Invoke-NativeJournal -Source $stock -Journal (Read-NativeJournal (Make-TestJournal -WrongBefore)) }
Assert-Refused { Read-NativeJournal ([byte[]]@(1,2,3)) }
Write-Host 'UFP1 forward, reverse and rejection tests passed.'

# Construct a forward-only recipe with no original stock edit bytes.
$ms = New-Object IO.MemoryStream
$bw = New-Object IO.BinaryWriter($ms)
$bw.Write([Text.Encoding]::ASCII.GetBytes('UFR1'))
$bw.Write([uint32]4); $bw.Write([uint32]6)
$sha=[Security.Cryptography.SHA256]::Create()
try { $bw.Write($sha.ComputeHash($stock)); $bw.Write($sha.ComputeHash($target)) } finally { $sha.Dispose() }
$bw.Write([uint32]2)
$bw.Write([uint32]1); $bw.Write([uint32]1); $bw.Write([uint32]1); $bw.Write([byte]9)
$bw.Write([uint32]4); $bw.Write([uint32]0); $bw.Write([uint32]2); $bw.Write([byte[]]@(7,8))
$bw.Flush()
[byte[]]$recipe=$ms.ToArray()
$bw.Dispose(); $ms.Dispose()
$built=New-NativeJournalFromRecipe -Stock $stock -Recipe $recipe
$reconstructed=Read-NativeJournal $built.Compressed
if ($reconstructed.Edits[0].Before[0] -ne 2) { throw 'Original bytes not recovered from stock' }
$forward=Invoke-NativeJournal -Source $stock -Journal $reconstructed
[void](Invoke-NativeJournal -Source $forward -Journal $reconstructed -Reverse)
Assert-Refused { New-NativeJournalFromRecipe -Stock ([byte[]]@(0,2,3,4)) -Recipe $recipe }
Assert-Refused { New-NativeJournalFromRecipe -Stock $stock -Recipe ([byte[]]($recipe+0)) }
Assert-Refused { New-NativeJournalFromRecipe -Stock $stock -Recipe ([byte[]]$recipe[0..($recipe.Length-2)]) }
Write-Host 'Forward recipe reconstruction and rejection tests passed.'
