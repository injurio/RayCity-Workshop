# Car stats: Data\car\carinfo.jmd holds one <car>.xml per car (mass, engine, gears, grip, boost, steering ...).
#   -Mode export    every car's values -> cache\catalog\carstats.json (client carinfo.jmd, plus project packages'
#                   carinfo.jmd for our own new cars; all read only)
#   -Mode package   the edits saved by the page (out\carstats\<car>.json = {"values":{tag:value}}) -> a COPY of the
#                   client's carinfo.jmd -> out\package\carstats\Data\car\carinfo.jmd + FileInfo.0m
# Edits change only the text inside a tag; comments, layout and UTF-16 stay as they are. A car whose xml is not in the
# client's carinfo.jmd (a project car) gets its project xml added with the edits.
param([ValidateSet("export", "package")][string]$Mode = "export", [string[]]$Cars = @(), [string]$FileInfo = '')
. (Join-Path $PSScriptRoot "common.ps1")
if (-not $FileInfo) { $FileInfo = $ClientFileInfo }
$rel = "Data\car\carinfo.jmd"
$skip = @("dist", "height", "paint")   # camera offsets and default paints: nested lists, not edited here

function Get-Stats([string]$xml) {
    $v = [ordered]@{}
    $clean = $xml -replace '<!--[\s\S]*?-->', ''
    foreach ($m in [regex]::Matches($clean, '<(\w+)>([^<]*)</\1>')) {
        $k = $m.Groups[1].Value
        if ($skip -contains $k -or $v.Contains($k)) { continue }
        $v[$k] = ($m.Groups[2].Value -replace '\s+', ' ').Trim()
    }
    $v
}

# Replace the text of <tag>..</tag> (first one outside comments); a missing tag is added before </car>.
function Set-Stat([string]$xml, [string]$tag, [string]$value) {
    if ($tag -notmatch '^\w+$' -or $value -match '[<>&]') { throw "bad value for $tag" }
    $script:doneTag = $false
    $re = New-Object regex ('<!--[\s\S]*?-->|<' + $tag + '>([^<]*)</' + $tag + '>')
    $out = $re.Replace($xml, [Text.RegularExpressions.MatchEvaluator] {
        param($m)
        if ($m.Value.StartsWith('<!--') -or $script:doneTag) { return $m.Value }
        $script:doneTag = $true
        "<$tag>$value</$tag>"
    })
    if (-not $script:doneTag) {
        $i = $out.LastIndexOf('</car>')
        if ($i -lt 0) { throw "xml has no </car>" }
        $out = $out.Substring(0, $i) + "`t<$tag>$value</$tag>`r`n" + $out.Substring($i)
    }
    $script:doneTag = $false
    $out
}

# Project cars: <folder around the Workshop>\<project>\package\Data\car\carinfo.jmd (read only)
function Get-ProjectXml {
    $r = @{}
    foreach ($pj in Get-ChildItem $Projects -Directory) {
        $f = Join-Path $pj.FullName "package\Data\car\carinfo.jmd"
        if (-not (Test-Path $f)) { continue }
        $a = Open-Jmd $f
        foreach ($e in Get-AllEntries $a) {
            if ($e -notmatch '^([^/]+)\.xml$') { continue }
            $r[$Matches[1].ToLower()] = @{ project = $pj.Name; xml = (Get-XmlText (Get-EntryBytes $a $e)) }
        }
    }
    $r
}

$a = Open-Jmd $rel
$entries = @(Get-AllEntries $a | Where-Object { $_ -match '^[^/]+\.xml$' })

if ($Mode -eq "export") {
    $rows = @()
    $have = @{}
    foreach ($e in $entries) {
        $n = $e -replace '\.xml$', ''
        $have[$n.ToLower()] = 1
        $v = Get-Stats (Get-XmlText (Get-EntryBytes $a $e))
        $rows += '{"name":' + (ConvertTo-JsonString $n) + ',"project":"","values":' + ($v | ConvertTo-Json -Compress) + '}'
    }
    $proj = Get-ProjectXml
    foreach ($k in $proj.Keys) {
        if ($have.ContainsKey($k)) { continue }   # the client already has it: the client's values win
        $v = Get-Stats $proj[$k].xml
        $rows += '{"name":' + (ConvertTo-JsonString $k) + ',"project":' + (ConvertTo-JsonString $proj[$k].project) + ',"values":' + ($v | ConvertTo-Json -Compress) + '}'
    }
    $out = Join-Path $Workshop "cache\catalog"
    [IO.Directory]::CreateDirectory($out) | Out-Null
    Write-Utf8 "$out\carstats.json" ("[" + ($rows -join ",") + "]")
    "carstats: $($rows.Count) cars"
    return
}

# ---- package
$Cars = @($Cars | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if (-not $Cars.Count) { throw "no cars chosen" }
$pkg = Join-Path $Workshop "out\package\carstats"
if (Test-Path $pkg) { Remove-Item -Recurse -Force $pkg }
[IO.Directory]::CreateDirectory((Join-Path $pkg "Data\car")) | Out-Null
$log = New-Object Collections.Generic.List[string]
function Log($s) { $log.Add($s); $s }
$proj = $null
$expect = @{}
foreach ($car in $Cars) {
    if ($car -notmatch '^[\w\-]+$') { throw "bad car name $car" }
    $ef = Join-Path $Workshop "out\carstats\$car.json"
    if (-not (Test-Path $ef)) { throw "no saved stats for $car" }
    $edit = Get-Content $ef -Raw -Encoding UTF8 | ConvertFrom-Json
    $entry = Find-Entry $a "$car.xml"
    if ($entry) { $xml = Get-XmlText ($a.GetFileData($entry)) }
    else {
        if ($null -eq $proj) { $proj = Get-ProjectXml }
        $p = $proj[$car.ToLower()]
        if (-not $p) { throw "$car has no carinfo xml in the client or a project package" }
        $xml = $p.xml
        Log "$car.xml: not in the client's carinfo.jmd, added from project $($p.project)"
    }
    $before = Get-Stats $xml
    foreach ($pr in $edit.values.PSObject.Properties) {
        $xml = Set-Stat $xml $pr.Name ([string]$pr.Value)
        Log ("{0}: {1} {2} -> {3}" -f $car, $pr.Name, $before[$pr.Name], $pr.Value)
    }
    if ($entry) { $a.ReplaceFile($entry, (Get-Utf16Bytes $xml)) } else { [void]$a.AddFile([uint32]::MaxValue, "$car.xml", (Get-Utf16Bytes $xml)) }
    $expect[$car] = $edit.values
}
$out = Join-Path $pkg $rel
$a.SaveAs($out)

# ---- read-back: every edited value is there, every other value and every other car unchanged
$b = Open-Jmd $out
$o = Open-Jmd $rel
$all0 = Get-AllEntries $o; $all1 = Get-AllEntries $b
foreach ($p in $all0) { if ($all1 -notcontains $p) { throw "read-back: $p went missing" } }
foreach ($e in $all0) {
    $car = $e -replace '\.xml$', ''
    $x0 = Get-EntryBytes $o $e; $x1 = Get-EntryBytes $b $e
    if (-not $expect.ContainsKey($car)) {
        if (-not [Linq.Enumerable]::SequenceEqual([byte[]]$x0, [byte[]]$x1)) { throw "read-back: $e changed" }
    }
}
foreach ($car in $expect.Keys) {
    $v = Get-Stats (Get-XmlText (Get-EntryBytes $b "$car.xml"))
    foreach ($pr in $expect[$car].PSObject.Properties) { if ($v[$pr.Name] -ne ([string]$pr.Value -replace '\s+', ' ').Trim()) { throw "read-back: $car $($pr.Name) is '$($v[$pr.Name])'" } }
}
Log "check: $($all0.Count) -> $($all1.Count) entries, edited values read back, all other cars byte-identical"
foreach ($s in (Update-FileInfo $FileInfo (Join-Path $pkg "FileInfo.0m") $pkg @($rel))) { Log $s }
[IO.File]::WriteAllLines((Join-Path $pkg "package_log.txt"), $log)
"PACKAGE OK $pkg"
