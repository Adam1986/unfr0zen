# UFP1 journal reader, compatible with Windows PowerShell 5.1 and PowerShell 7.
# All operations are on local byte arrays. No executable code is loaded.
function Get-NativeSha256([byte[]]$Bytes) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($hash.ComputeHash($Bytes)).Replace('-','').ToLowerInvariant() }
    finally { $hash.Dispose() }
}
function Read-NativeJournal([byte[]]$Compressed) {
    if ($Compressed.Length -gt 1048576) { throw 'Compressed journal exceeds limit' }
    $inputStream = New-Object IO.MemoryStream(,$Compressed)
    $rawStream = New-Object IO.MemoryStream
    try {
        $gzip = New-Object IO.Compression.GZipStream($inputStream,[IO.Compression.CompressionMode]::Decompress)
        try {
            $buffer = New-Object byte[] 8192
            while (($n = $gzip.Read($buffer,0,$buffer.Length)) -gt 0) {
                if ($rawStream.Length + $n -gt 1048576) { throw 'Expanded journal exceeds limit' }
                $rawStream.Write($buffer,0,$n)
            }
        } finally { $gzip.Dispose() }
        $rawStream.Position = 0
        $reader = New-Object IO.BinaryReader($rawStream)
        try {
            if ([Text.Encoding]::ASCII.GetString($reader.ReadBytes(4)) -cne 'UFP1') { throw 'Invalid UFP1 magic' }
            [long]$stockLen = $reader.ReadUInt32()
            [long]$outputLen = $reader.ReadUInt32()
            if ($stockLen -lt 1 -or $outputLen -lt $stockLen -or $outputLen -gt 33554432) { throw 'Invalid image lengths' }
            $stockHashBytes = $reader.ReadBytes(32)
            $outputHashBytes = $reader.ReadBytes(32)
            if ($stockHashBytes.Length -ne 32 -or $outputHashBytes.Length -ne 32) { throw 'Truncated hashes' }
            $stockHash = [BitConverter]::ToString($stockHashBytes).Replace('-','').ToLowerInvariant()
            $outputHash = [BitConverter]::ToString($outputHashBytes).Replace('-','').ToLowerInvariant()
            [long]$count = $reader.ReadUInt32()
            if ($count -lt 1 -or $count -gt [Math]::Floor(($rawStream.Length - $rawStream.Position)/12)) { throw 'Invalid edit count' }
            $edits = New-Object 'System.Collections.Generic.List[object]'
            [long]$end = 0
            for ($i=0; $i -lt $count; $i++) {
                [long]$offset = $reader.ReadUInt32()
                [long]$beforeLen = $reader.ReadUInt32()
                [long]$afterLen = $reader.ReadUInt32()
                if ($offset -lt $end -or $offset + $beforeLen -gt $stockLen -or $offset + $afterLen -gt $outputLen -or
                    $beforeLen + $afterLen -gt $rawStream.Length - $rawStream.Position) { throw 'Invalid or overlapping edit bounds' }
                if ($i -eq $count-1) {
                    if ($offset -ne $stockLen -or $beforeLen -ne 0 -or $afterLen -ne $outputLen-$stockLen) { throw 'Invalid final append edit' }
                } elseif ($offset -ge $stockLen -or $beforeLen -eq 0 -or $beforeLen -ne $afterLen) {
                    throw 'Invalid in-place edit'
                }
                $before = $reader.ReadBytes([int]$beforeLen)
                $after = $reader.ReadBytes([int]$afterLen)
                if ($before.Length -ne $beforeLen -or $after.Length -ne $afterLen) { throw 'Truncated edit' }
                $edits.Add([pscustomobject]@{Offset=[int]$offset;Before=$before;After=$after})
                $end = $offset + $beforeLen
            }
            if ($rawStream.Position -ne $rawStream.Length) { throw 'Trailing journal data' }
            return [pscustomobject]@{StockLength=[int]$stockLen;OutputLength=[int]$outputLen;StockHash=$stockHash;OutputHash=$outputHash;Edits=$edits}
        } finally { $reader.Dispose() }
    } finally { $rawStream.Dispose(); $inputStream.Dispose() }
}
function Invoke-NativeJournal {
    param([byte[]]$Source,[object]$Journal,[switch]$Reverse)
    if ($Reverse) {
        $sourceLen=$Journal.OutputLength; $sourceHash=$Journal.OutputHash
        $resultLen=$Journal.StockLength; $resultHash=$Journal.StockHash
    } else {
        $sourceLen=$Journal.StockLength; $sourceHash=$Journal.StockHash
        $resultLen=$Journal.OutputLength; $resultHash=$Journal.OutputHash
    }
    if ($Source.Length -ne $sourceLen -or (Get-NativeSha256 $Source) -cne $sourceHash) { throw 'Source native image hash or length mismatch' }
    [byte[]]$result = New-Object byte[] $resultLen
    [Array]::Copy($Source,0,$result,0,[Math]::Min($sourceLen,$resultLen))
    foreach ($edit in $Journal.Edits) {
        if ($Reverse) { $expected=$edit.After; $replacement=$edit.Before }
        else { $expected=$edit.Before; $replacement=$edit.After }
        for ($i=0; $i -lt $expected.Length; $i++) {
            if ($Source[$edit.Offset+$i] -ne $expected[$i]) { throw 'Original edit bytes do not match' }
        }
        if ($replacement.Length -gt 0) { [Array]::Copy($replacement,0,$result,$edit.Offset,$replacement.Length) }
    }
    if ((Get-NativeSha256 $result) -cne $resultHash) { throw 'Result native image hash mismatch' }
    return ,$result
}
