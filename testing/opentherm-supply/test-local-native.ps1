param([Parameter(Mandatory=$true)][string]$Normal,[Parameter(Mandatory=$true)][string]$Managed,[string]$PrivateStock)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'local-native.ps1')
$n=[IO.File]::ReadAllBytes((Resolve-Path $Normal))
$m=[IO.File]::ReadAllBytes((Resolve-Path $Managed))
Test-LocalObjects $n $m
$bad=[byte[]]$m.Clone(); $bad[0]=0
$refused=$false
try { Test-LocalObjects $n $bad } catch { $refused=$true }
Assert-Local $refused 'Tampered object accepted'
$refused=$false
try { [void](Build-LocalNative ([byte[]]@(1,2,3)) $m) } catch { $refused=$true }
Assert-Local $refused 'Unsupported stock accepted'
$stock=[Text.Encoding]::ASCII.GetBytes('abcd')
$output=[Text.Encoding]::ASCII.GetBytes('aXcd!!')
$raw=New-LocalRawJournal $stock $output
$journal=Read-NativeJournal (Compress-LocalJournal $raw)
Assert-Local ((Get-NativeSha256 (Invoke-NativeJournal $stock $journal)) -ceq (Get-NativeSha256 $output)) 'Synthetic forward roundtrip failed'
Assert-Local ((Get-NativeSha256 (Invoke-NativeJournal $output $journal -Reverse)) -ceq (Get-NativeSha256 $stock)) 'Synthetic reverse roundtrip failed'
if ($PrivateStock) {
    $stock=[IO.File]::ReadAllBytes((Resolve-Path $PrivateStock))
    [void](Build-LocalNative $stock $n -Normal)
    $candidate=Build-LocalNative $stock $m
    $raw=New-LocalRawJournal $stock $candidate
    Assert-Local ((Get-NativeSha256 $raw) -ceq $LocalNativeProfile.raw_journal) 'Private fixture journal mismatch'
}
Write-Host 'Native object and journal gates passed.'
