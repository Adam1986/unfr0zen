# Local generation of the exact reviewed 6.4-8 native image.
# PowerShell 5.1/7, no external patch executable or interpreter.
. (Join-Path $PSScriptRoot 'native-journal.ps1')
$LocalNativeProfile = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'native-profile.json') -Raw | ConvertFrom-Json

function Assert-Local([bool]$Ok,[string]$Message) { if (!$Ok) { throw $Message } }
function Get-LocalU16([byte[]]$B,[int]$O) { return [long][BitConverter]::ToUInt16($B,$O) }
function Get-LocalU32([byte[]]$B,[int]$O) { return [long][BitConverter]::ToUInt32($B,$O) }
function Set-LocalU32([byte[]]$B,[int]$O,[long]$V) {
    [Array]::Copy([BitConverter]::GetBytes([uint32]($V -band 4294967295L)),0,$B,$O,4)
}
function Get-LocalAlign([long]$N,[long]$A) {
    $A=[Math]::Max(1L,$A)
    Assert-Local ($A -le 65536 -and ($A -band ($A-1)) -eq 0) 'Unsupported alignment'
    return (($N+$A-1) -band (-$A))
}
function Get-LocalString([byte[]]$B,[int]$O,[int]$Limit) {
    Assert-Local ($O -ge 0 -and $O -lt $Limit -and $Limit -le $B.Length) 'Invalid ELF string offset'
    $end=$O
    while ($end -lt $Limit -and $B[$end] -ne 0) { $end++ }
    Assert-Local ($end -lt $Limit) 'Unterminated ELF string'
    return [Text.Encoding]::ASCII.GetString($B,$O,$end-$O)
}
function Get-LocalSections([byte[]]$Object) {
    Assert-Local ($Object.Length -ge 52 -and (Get-LocalU32 $Object 0) -eq 1179403647 -and
        $Object[4] -eq 1 -and $Object[5] -eq 1 -and $Object[6] -eq 1 -and
        (Get-LocalU16 $Object 16) -eq 1 -and (Get-LocalU16 $Object 18) -eq 40) 'Expected ARM ELF32 relocatable object'
    $off=Get-LocalU32 $Object 32; $stride=Get-LocalU16 $Object 46
    $count=Get-LocalU16 $Object 48; $names=Get-LocalU16 $Object 50
    Assert-Local ($stride -eq 40 -and $names -gt 0 -and $names -lt $count -and $off+$stride*$count -le $Object.Length) 'Invalid section table'
    $sections=New-Object 'System.Collections.Generic.List[object]'
    for ($i=0;$i -lt $count;$i++) {
        $at=$off+$i*$stride
        $s=[pscustomobject]@{
            NameOffset=Get-LocalU32 $Object $at; Name=''
            Kind=Get-LocalU32 $Object ($at+4); Flags=Get-LocalU32 $Object ($at+8)
            Offset=Get-LocalU32 $Object ($at+16); Size=Get-LocalU32 $Object ($at+20)
            Link=Get-LocalU32 $Object ($at+24); Info=Get-LocalU32 $Object ($at+28)
            Align=Get-LocalU32 $Object ($at+32)
        }
        Assert-Local ($s.Kind -eq 8 -or $s.Offset+$s.Size -le $Object.Length) 'Section exceeds object'
        $sections.Add($s)
    }
    $strings=$sections[$names]
    Assert-Local ($strings.Kind -ne 8) 'Invalid section name strings'
    foreach ($s in $sections) { $s.Name=Get-LocalString $Object ($strings.Offset+$s.NameOffset) ($strings.Offset+$strings.Size) }
    return ,$sections
}
function Get-LocalLinked([byte[]]$Object,[long]$Address) {
    $sections=Get-LocalSections $Object
    $offsets=@{}; $stream=New-Object IO.MemoryStream
    try {
        foreach ($prefix in @('.text','.rodata')) {
            $indices=@(for ($i=0;$i -lt $sections.Count;$i++) {
                if ($sections[$i].Name.StartsWith($prefix,[StringComparison]::Ordinal)) { $i }
            })
            $groupAlign=1L
            foreach ($i in $indices) { $groupAlign=[Math]::Max($groupAlign,[long]$sections[$i].Align) }
            $stream.SetLength((Get-LocalAlign $stream.Length $groupAlign)); $stream.Position=$stream.Length
            foreach ($i in $indices) {
                $s=$sections[$i]
                Assert-Local ($s.Kind -eq 1 -and ($s.Flags -band 1) -eq 0 -and $s.Size -le 1048576) 'Unsupported payload section'
                $stream.SetLength((Get-LocalAlign $stream.Length $s.Align)); $stream.Position=$stream.Length
                $offsets[[int]$i]=$stream.Position
                $stream.Write($Object,[int]$s.Offset,[int]$s.Size)
            }
        }
        for ($i=0;$i -lt $sections.Count;$i++) {
            $s=$sections[$i]
            Assert-Local (!($s.Size -gt 0 -and ($s.Flags -band 2) -ne 0 -and !$offsets.ContainsKey($i) -and
                !$s.Name.StartsWith('.ARM.exidx') -and !$s.Name.StartsWith('.ARM.extab'))) 'Unsupported allocated section'
        }
        [byte[]]$out=$stream.ToArray()
    } finally { $stream.Dispose() }
    Assert-Local ($out.Length -gt 0 -and $Address+$out.Length -lt 4294967296L) 'Invalid payload address range'
    $si=-1
    for ($i=0;$i -lt $sections.Count;$i++) { if ($sections[$i].Name -ceq '.symtab') { $si=$i; break } }
    Assert-Local ($si -ge 0) 'No payload symbol table'
    $table=$sections[$si]
    Assert-Local ($table.Link -lt $sections.Count -and $table.Size%16 -eq 0) 'Invalid symbol table'
    $strings=$sections[$table.Link]
    $values=New-Object 'System.Collections.Generic.List[object]'
    $symbols=@{}
    for ($o=$table.Offset;$o -lt $table.Offset+$table.Size;$o+=16) {
        $name=Get-LocalString $Object ($strings.Offset+(Get-LocalU32 $Object $o)) ($strings.Offset+$strings.Size)
        $value=Get-LocalU32 $Object ($o+4); $section=[int](Get-LocalU16 $Object ($o+14))
        if ($section -eq 0) {
            if ($name -eq '') { $value=0L }
            else {
                $prop=$LocalNativeProfile.externals.PSObject.Properties[$name]
                Assert-Local ($null -ne $prop) "Unresolved symbol $name"
                $value=[long]$prop.Value
            }
        } elseif ($section -eq 65521) { }
        elseif ($offsets.ContainsKey($section)) {
            Assert-Local ($value -le $sections[$section].Size) 'Symbol outside its section'
            $value+=$Address+$offsets[$section]
        } else { $values.Add($null); continue }
        $values.Add($value)
        if ($name -ne '' -and !$name.StartsWith('.L',[StringComparison]::Ordinal)) { $symbols[$name]=$value }
    }
    foreach ($s in $sections) {
        if ($s.Kind -notin @(4,9) -or !$offsets.ContainsKey([int]$s.Info)) { continue }
        Assert-Local ($s.Kind -eq 9 -and $s.Link -eq $si -and $s.Size%8 -eq 0) 'Unsupported relocation table'
        for ($o=$s.Offset;$o -lt $s.Offset+$s.Size;$o+=8) {
            $relative=Get-LocalU32 $Object $o; $info=Get-LocalU32 $Object ($o+4)
            $index=$info -shr 8
            Assert-Local ($relative+4 -le $sections[$s.Info].Size -and $index -lt $values.Count) 'Relocation exceeds section'
            $sym=$values[$index]
            Assert-Local ($null -ne $sym) 'Discarded relocation symbol'
            $at=$offsets[[int]$s.Info]+$relative; $old=Get-LocalU32 $out $at; $place=$Address+$at
            $kind=$info -band 255
            switch ($kind) {
                2 { $value=$sym+$old }
                3 { $value=$sym+$old-$place }
                {$_ -in @(28,29)} {
                    Assert-Local (($old -band 234881024) -eq 167772160 -and ($sym -band 3) -eq 0) 'Unsupported branch relocation'
                    $add=($old -band 16777215)*4
                    if ($add -ge 33554432) { $add-=67108864 }
                    $delta=$sym+$add-$place
                    Assert-Local (($delta -band 3) -eq 0 -and $delta -ge -33554432 -and $delta -lt 33554432) 'Branch relocation out of range'
                    $value=($old -band 4278190080L) -bor (($delta -shr 2) -band 16777215)
                }
                default { throw "Unsupported ARM relocation $kind" }
            }
            Set-LocalU32 $out $at $value
        }
    }
    Assert-Local ($symbols.ContainsKey('custom_factory') -and $symbols['custom_factory'] -ge $Address -and
        $symbols['custom_factory'] -lt $Address+$out.Length) 'Factory outside payload'
    return [pscustomobject]@{Payload=$out;Symbols=$symbols}
}
function Test-LocalObjects([byte[]]$Normal,[byte[]]$Managed) {
    foreach ($prefix in @('normal','managed')) {
        $obj=if ($prefix -eq 'normal') { ,$Normal } else { ,$Managed }
        Assert-Local ((Get-NativeSha256 $obj) -ceq $LocalNativeProfile.PSObject.Properties[$prefix+'_object'].Value) "Unreviewed $prefix object"
        $linked=Get-LocalLinked $obj $LocalNativeProfile.payload_address
        Assert-Local ((Get-NativeSha256 $linked.Payload) -ceq $LocalNativeProfile.PSObject.Properties[$prefix+'_payload'].Value) "Linked $prefix payload mismatch"
    }
}
function Get-LocalOffset([object]$Loads,[long]$Address) {
    $hits=@(foreach ($h in $Loads) {
        if ($h[2] -le $Address -and $Address -lt $h[2]+$h[4]) { $h[1]+$Address-$h[2] }
    })
    Assert-Local ($hits.Count -eq 1) 'Invalid stock virtual address'
    return $hits[0]
}
function Set-LocalBranch([byte[]]$Output,[object]$Loads,[long]$At,[long]$Target,[long]$Opcode) {
    $delta=$Target-$At-8
    Assert-Local (($delta -band 3) -eq 0 -and $delta -ge -33554432 -and $delta -lt 33554432) 'Stock branch out of range'
    Set-LocalU32 $Output (Get-LocalOffset $Loads $At) ($Opcode -bor (($delta -shr 2) -band 16777215))
}
function Build-LocalNative([byte[]]$Stock,[byte[]]$Object,[switch]$Normal) {
    $p=$LocalNativeProfile
    Assert-Local ((Get-NativeSha256 $Stock) -ceq $p.stock) 'Unsupported stock firmware'
    $prefix=if ($Normal) {'normal'} else {'managed'}
    Assert-Local ((Get-NativeSha256 $Object) -ceq $p.PSObject.Properties[$prefix+'_object'].Value) 'Unreviewed native object'
    Assert-Local ((Get-LocalU32 $Stock 0) -eq 1179403647 -and $Stock[4] -eq 1 -and $Stock[5] -eq 1 -and
        $Stock[6] -eq 1 -and (Get-LocalU16 $Stock 18) -eq 40) 'Invalid stock ELF'
    $phoff=Get-LocalU32 $Stock 28; $stride=Get-LocalU16 $Stock 42; $count=Get-LocalU16 $Stock 44
    Assert-Local ($stride -eq 32 -and $count -gt 0 -and $phoff+$stride*$count -le $Stock.Length) 'Invalid program headers'
    $headers=New-Object 'System.Collections.Generic.List[object]'
    $loads=New-Object 'System.Collections.Generic.List[object]'
    $end=0L; $notes=0
    for ($i=0;$i -lt $count;$i++) {
        [long[]]$h=@(for ($j=0;$j -lt 8;$j++) { Get-LocalU32 $Stock ($phoff+$i*$stride+$j*4) })
        if ($h[0] -eq 1) { $loads.Add($h); $end=[Math]::Max($end,[long]($h[2]+$h[5])) }
        if ($h[0] -eq 4) { $notes++ } else { $headers.Add($h) }
    }
    Assert-Local ($notes -eq 1 -and $loads.Count -gt 0) 'Unexpected stock program headers'
    $address=Get-LocalAlign $end 65536; $offset=Get-LocalAlign $Stock.Length 65536
    Assert-Local ($address -eq $p.payload_address) 'Unexpected payload address'
    $linked=Get-LocalLinked $Object $address
    Assert-Local ((Get-NativeSha256 $linked.Payload) -ceq $p.PSObject.Properties[$prefix+'_payload'].Value) 'Linked payload mismatch'
    $symbols=$linked.Symbols
    [byte[]]$out=New-Object byte[] ($offset+$linked.Payload.Length)
    [Array]::Copy($Stock,$out,$Stock.Length)
    foreach ($at in $p.factories) { Set-LocalBranch $out $loads $at $symbols['custom_factory'] 3925868544L }
    Set-LocalBranch $out $loads $p.menu_call $symbols['custom_menu_lookup'] 3942645760L
    foreach ($prop in $p.commit_slots.PSObject.Properties) {
        Set-LocalU32 $out (Get-LocalOffset $loads $prop.Value) $symbols['custom_'+$prop.Name+'_commit']
    }
    Set-LocalBranch $out $loads $p.swap_call $symbols['custom_swap'] 3942645760L
    $at=Get-LocalOffset $loads $p.menu_address
    $hosts=@('account','update','proinfoscreen','templock')
    $seen=@{}; $retained=New-Object 'System.Collections.Generic.List[long]'
    for ($i=0;$i -lt $p.menu_count;$i++) {
        $ptr=Get-LocalU32 $Stock ($at+4*$i)
        $name=Get-LocalString $Stock (Get-LocalOffset $loads $ptr) $Stock.Length
        if ($i -eq 0 -or $i -eq $p.menu_count-1) { Assert-Local ($name -ceq 'temperature') 'Invalid menu sentinel' }
        if ($hosts -ccontains $name) {
            Assert-Local (!$seen.ContainsKey($name)) 'Duplicate menu host'
            $seen[$name]=$true
        } else { $retained.Add($ptr) }
    }
    Assert-Local ($seen.Count -eq $hosts.Count) 'Missing menu hosts'
    for ($i=0;$i -lt $p.menu_count;$i++) {
        Set-LocalU32 $out ($at+$i*4) $retained[[Math]::Min($i,$retained.Count-1)]
    }
    $bound=Get-LocalOffset $loads $p.menu_bound
    Set-LocalU32 $out $bound (((Get-LocalU32 $Stock $bound) -band 4294963200L) -bor ($retained.Count*4))
    # ASCII conversion retains offsets; only the reviewed public URL is changed.
    $old='http://clients3.google.com/generate_204'+[char]0
    $new='http://cp.cloudflare.com/generate_204'+[char]0+[char]0+[char]0
    $ascii=[Text.Encoding]::ASCII.GetString($Stock)
    $at=$ascii.IndexOf($old,[StringComparison]::Ordinal)
    Assert-Local ($at -ge 0 -and $at -eq $ascii.LastIndexOf($old,[StringComparison]::Ordinal) -and
        $ascii.IndexOf($new,[StringComparison]::Ordinal) -eq -1 -and $old.Length -eq $new.Length) 'Unexpected internet check URL'
    [Array]::Copy([Text.Encoding]::ASCII.GetBytes($new),0,$out,$at,$new.Length)
    [Array]::Copy($linked.Payload,0,$out,$offset,$linked.Payload.Length)
    $headers.Add([long[]]@(1,$offset,$address,$address,$linked.Payload.Length,$linked.Payload.Length,5,65536))
    for ($i=0;$i -lt $headers.Count;$i++) {
        for ($j=0;$j -lt 8;$j++) { Set-LocalU32 $out ($phoff+$i*$stride+$j*4) $headers[$i][$j] }
    }
    $expected=if ($Normal) {$p.installed} else {$p.managed}
    Assert-Local ((Get-NativeSha256 $out) -ceq $expected) 'Generated native image checksum mismatch'
    return ,$out
}
function New-LocalRawJournal([byte[]]$Stock,[byte[]]$Output) {
    Assert-Local ($Output.Length -ge $Stock.Length) 'Invalid journal input lengths'
    $stream=New-Object IO.MemoryStream
    $writer=New-Object IO.BinaryWriter($stream)
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        $writer.Write([Text.Encoding]::ASCII.GetBytes('UFP1'))
        $writer.Write([uint32]$Stock.Length); $writer.Write([uint32]$Output.Length)
        $writer.Write($sha.ComputeHash($Stock)); $writer.Write($sha.ComputeHash($Output))
        $writer.Write([uint32]0)
        $pos=0; $count=0
        while ($pos -lt $Stock.Length) {
            if ($Stock[$pos] -eq $Output[$pos]) { $pos++; continue }
            $start=$pos
            while ($pos -lt $Stock.Length -and $Stock[$pos] -ne $Output[$pos]) { $pos++ }
            $length=$pos-$start
            $writer.Write([uint32]$start); $writer.Write([uint32]$length); $writer.Write([uint32]$length)
            $writer.Write($Stock,$start,$length); $writer.Write($Output,$start,$length)
            $count++
        }
        $writer.Write([uint32]$Stock.Length); $writer.Write([uint32]0)
        $writer.Write([uint32]($Output.Length-$Stock.Length))
        $writer.Write($Output,$Stock.Length,$Output.Length-$Stock.Length)
        $count++; $writer.Flush(); $stream.Position=76; $writer.Write([uint32]$count); $writer.Flush()
        return ,$stream.ToArray()
    } finally { $sha.Dispose(); $writer.Dispose(); $stream.Dispose() }
}
function Compress-LocalJournal([byte[]]$Raw) {
    $stream=New-Object IO.MemoryStream
    try {
        $gzip=New-Object IO.Compression.GZipStream($stream,[IO.Compression.CompressionMode]::Compress,$true)
        try { $gzip.Write($Raw,0,$Raw.Length) } finally { $gzip.Dispose() }
        return ,$stream.ToArray()
    } finally { $stream.Dispose() }
}
