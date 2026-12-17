# CoolScan-specific helpers, dot-sourced before each case. Keep this file ASCII: Windows PowerShell 5.1 reads it as ANSI.

$CoolScanExe = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\CoolScan.exe'
$CoolScanLog = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\coolscan-log.txt'
$SimFeed = 'Global\CoolScanTestBench_SM2'
$HwinfoIni = 'C:\Program Files\HWiNFO64\HWiNFO64.INI'

function Get-MpCmdRunPath {
  $plat = 'C:\ProgramData\Microsoft\Windows Defender\Platform'
  foreach ($d in (Get-ChildItem $plat -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)) {
    $p = Join-Path $d.FullName 'MpCmdRun.exe'; if (Test-Path $p) { return $p }
  }
  return 'C:\Program Files\Windows Defender\MpCmdRun.exe'
}

function Assert-CoolScanInstalled { if (-not (Test-Path $CoolScanExe)) { throw "CoolScan is not installed at $CoolScanExe" } }

# ---------------------------------------------------------------- the plan
function Get-CoolScanPlan([string]$Tag = 'plan') {
  Assert-CoolScanInstalled
  $out = Join-Path (Get-BenchRunDir) "$Tag.tsv"
  $p = Start-Process $CoolScanExe -PassThru -ArgumentList @('/plan', "`"$out`"", '/log', "`"$(Join-Path (Get-BenchRunDir) "$Tag-log.txt")`"")
  if (-not $p.WaitForExit(600000)) { try { $p.Kill() } catch { }; throw 'CoolScan /plan did not finish in 10 minutes' }
  if ($p.ExitCode -ne 0 -or -not (Test-Path $out)) { throw "CoolScan /plan failed (exit $($p.ExitCode))" }
  $items = @(); $stages = @(); $links = @(); $inner = @()
  foreach ($ln in [IO.File]::ReadAllLines($out)) {
    $f = $ln.TrimStart([char]0xFEFF) -split "`t"
    switch ($f[0]) {
      'ITEM' { $items += [pscustomobject]@{ Kind = $f[1]; Key = $f[2]; Path = $f[3] } }
      'STAGE' { $stages += [pscustomobject]@{ ItemKey = $f[1]; Key = $f[2]; Args = $f[3] } }
      'LINK' { $links += $f[1] }
      'INNERLINK' { $inner += $f[1] }
    }
  }
  return [pscustomobject]@{ File = $out; Items = $items; Stages = $stages; Links = $links; InnerLinks = $inner }
}

# ---------------------------------------------------------------- test runs (own state, log and report; the real pass is never touched)
function Start-CoolScanRun([string]$Tag, [string[]]$Only, [int]$Limit = 90, [string]$Feed = $null, [string]$State = $null) {
  Assert-CoolScanInstalled
  $dir = Join-Path (Get-BenchRunDir) $Tag; [void](New-Item -ItemType Directory -Force $dir)
  $onlyFile = Join-Path $dir 'only.txt'
  [IO.File]::WriteAllLines($onlyFile, $Only, (New-Object Text.UTF8Encoding $false))
  if (-not $State) { $State = Join-Path $dir 'state.txt' }
  $log = Join-Path $dir 'coolscan-log.txt'; $report = Join-Path $dir 'report.txt'
  $a = @('/run', '/only', "`"$onlyFile`"", '/state', "`"$State`"", '/log', "`"$log`"", '/report', "`"$report`"", '/limit', "$Limit")
  if ($Feed) { $a += @('/feed', $Feed) }
  Write-BenchLog ("CoolScan " + ($a -join ' '))
  $p = Start-Process $CoolScanExe -PassThru -ArgumentList $a
  return [pscustomobject]@{ Tag = $Tag; Proc = $p; Log = $log; Report = $report; State = $State; Dir = $dir; Started = Get-Date }
}

function Get-RunLog($Run) { if (Test-Path $Run.Log) { return @(Get-Content $Run.Log -ErrorAction SilentlyContinue) } else { return @() } }

# Wait until a log line matches, the process ends, or the timeout passes. Returns the line or $null.
function Wait-RunLog($Run, [string]$Pattern, [double]$TimeoutSec) {
  $end = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $end) {
    $hit = Get-RunLog $Run | Where-Object { $_ -match $Pattern } | Select-Object -First 1
    if ($hit) { return $hit }
    if ($Run.Proc.HasExited) { return $null }
    Wait-Bench 1
  }
  return $null
}

function Wait-RunExit($Run, [double]$TimeoutSec) {
  $end = (Get-Date).AddSeconds($TimeoutSec)
  while (-not $Run.Proc.HasExited) {
    if ((Get-Date) -gt $end) { Stop-CoolScanRun $Run; throw "CoolScan test run '$($Run.Tag)' did not finish within $TimeoutSec s" }
    try { Wait-Bench 1 } catch { Stop-CoolScanRun $Run; throw }
  }
  $Run.Proc.WaitForExit(); return $Run.Proc.ExitCode
}

function Stop-CoolScanRun($Run) {
  try { if (-not $Run.Proc.HasExited) { $Run.Proc.Kill() } } catch { }
  try { Start-Process (Get-MpCmdRunPath) -ArgumentList '-Cancel' -WindowStyle Hidden -Wait } catch { }
}

function Get-ReportVerdict([string]$Path) {
  if (-not (Test-Path $Path)) { return $null }
  $t = Get-Content $Path -Raw
  foreach ($v in 'INCOMPLETE - stopped by the heat guard', 'INCOMPLETE - stopped by you', 'REVIEW NEEDED', 'FINISHED WITH ERRORS', 'CLEAN') { if ($t.Contains($v)) { return $v } }
  return '(no verdict line found)'
}

$ExitMeaning = @{ 0 = 'finished clean'; 1 = 'finished with errors'; 2 = 'detections'; 3 = 'stopped by the heat guard'; 4 = 'stopped'; 5 = 'no temperature feed' }

# ---------------------------------------------------------------- choosing steps by how long Defender took on them before
function Get-StageDurations([int]$Days = 30) {
  $since = (Get-Date).AddDays(-$Days); $start = @{}; $dur = @{}
  foreach ($e in (Get-DefenderEvents -Since $since -Ids 1000, 1001)) {
    if ($e.Id -eq 1000 -and $e.Params -eq 'Custom Scan' -and $e.Resources.Count -eq 1) { $start[$e.ScanId] = $e.Resources[0] }
    elseif ($e.Id -eq 1001 -and $start.ContainsKey($e.ScanId) -and $e.Seconds -ne $null) { $dur[$start[$e.ScanId]] = $e.Seconds }
  }
  return $dur
}
function Find-Stage($Plan, [int]$MinSec, [int]$MaxSec, [string[]]$Exclude = @()) {
  $dur = Get-StageDurations
  $cands = foreach ($s in $Plan.Stages) {
    if ($s.Key -like '`[*' -or $Exclude -contains $s.Key) { continue }
    if ($dur.ContainsKey($s.Key) -and $dur[$s.Key] -ge $MinSec -and $dur[$s.Key] -le $MaxSec -and (Test-Path -LiteralPath $s.Key -PathType Container)) { [pscustomobject]@{ Key = $s.Key; Sec = $dur[$s.Key] } }
  }
  $pick = $cands | Sort-Object Sec | Select-Object -First 1
  if ($pick) { return $pick }
  return [pscustomobject]@{ Key = 'C:\Windows\WinSxS'; Sec = $null }
}
# Steps right before / after a given step, in the order CoolScan runs them.
function Get-NeighbourStages($Plan, [string]$Key, [int]$Before, [int]$After) {
  $keys = @($Plan.Stages | Where-Object { $_.Key -notlike '`[*' } | ForEach-Object { $_.Key })
  $i = [Array]::IndexOf($keys, $Key)
  if ($i -lt 0) { return [pscustomobject]@{ Before = @(); After = @() } }
  $b = @(); if ($Before -gt 0 -and $i -gt 0) { $b = @($keys[([Math]::Max(0, $i - $Before))..($i - 1)]) }
  $a = @(); if ($After -gt 0 -and $i -lt $keys.Count - 1) { $a = @($keys[($i + 1)..([Math]::Min($keys.Count - 1, $i + $After))]) }
  return [pscustomobject]@{ Before = $b; After = $a }
}
function Get-StepTimes($Run) {
  $res = [ordered]@{}
  foreach ($l in (Get-RunLog $Run)) {
    if ($l.Length -lt 21) { continue }; $t = [datetime]::ParseExact($l.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', $null); $m = $l.Substring(20)
    if ($m -match '^START (.+)$') { $res[$matches[1]] = [ordered]@{ Start = $t; End = $null; Result = 'running' } }
    elseif ($m -match '^DONE  (.+?) \(MpCmdRun exit') { if ($res.Contains($matches[1])) { $res[$matches[1]].End = $t; $res[$matches[1]].Result = 'done' } }
    elseif ($m -match '^STOPPED during (.+)$') { if ($res.Contains($matches[1])) { $res[$matches[1]].End = $t; $res[$matches[1]].Result = 'stopped' } }
  }
  return $res
}
function Get-LogExcerpt($Run) { return @(Get-RunLog $Run | Where-Object { $_ -match 'START|DONE|STOPPED|HOT|cooling|guard|Repair|restored|feed|chain|steps to run|test run finished|DETECTION' }) }

function Find-QuickFileStages($Plan, [int]$Count) {
  $root = $Plan.Stages | Where-Object { $_.ItemKey -like '*`[files directly in the root`]' -and $_.Key -notmatch 'pagefile|hiberfil|swapfile' -and (Test-Path -LiteralPath $_.Key -PathType Leaf) }
  return @($root | Select-Object -First $Count | ForEach-Object { $_.Key })
}

# ---------------------------------------------------------------- planted test files
function Get-PlantSet {
  $uni = 'C:\ProgramData\TB-seed\unicode-' + [char]0x00FC + 'n' + [char]0x00EF + 'c' + [char]0x00F8 + 'd' + [char]0x00E9 + '-' + [char]0x65E5 + [char]0x672C + '\seed.zip'
  $long = 'C:\ProgramData\TB-seed\long'
  foreach ($i in 1..6) { $long += '\' + ('deep-folder-' + $i + '-').PadRight(44, 'x') }
  $long += '\seed.zip'
  return @(
    [pscustomobject]@{ Id = 'root';     Label = 'Directly in C:\';             Path = 'C:\TB-seed-root.zip' }
    [pscustomobject]@{ Id = 'users';    Label = 'Deep in Users';               Path = 'C:\Users\Public\TB-seed\level1\level2\level3\seed.zip' }
    [pscustomobject]@{ Id = 'progdata'; Label = 'ProgramData';                 Path = 'C:\ProgramData\TB-seed\seed.zip' }
    [pscustomobject]@{ Id = 'progfile'; Label = 'Program Files';               Path = 'C:\Program Files\TB-seed\seed.zip' }
    [pscustomobject]@{ Id = 'windows';  Label = 'Windows folder';              Path = 'C:\Windows\Temp\TB-seed\seed.zip' }
    [pscustomobject]@{ Id = 'hidden';   Label = 'Hidden system folder';        Path = 'C:\ProgramData\TB-seed-hidden\seed.zip' }
    [pscustomobject]@{ Id = 'unicode';  Label = 'Unicode folder name';         Path = $uni }
    [pscustomobject]@{ Id = 'long';     Label = 'Path over 260 characters';    Path = $long }
    [pscustomobject]@{ Id = 'nested';   Label = 'Zip inside a zip';            Path = 'C:\ProgramData\TB-seed\nested.zip' }
    [pscustomobject]@{ Id = 'junction'; Label = 'Folder behind a junction';    Path = 'C:\TB-linktarget\seed.zip' }
  )
}
function LP([string]$p) { if ($p.Length -ge 240) { return '\\?\' + $p } else { return $p } }

function New-Plants($Plants) {
  foreach ($p in $Plants) {
    New-TestZip -Path (LP $p.Path) -Nested:($p.Id -eq 'nested')
    if ($p.Id -eq 'hidden') { $d = Get-Item -LiteralPath 'C:\ProgramData\TB-seed-hidden' -Force; $d.Attributes = $d.Attributes -bor [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System }
    if ($p.Id -eq 'junction' -and -not (Test-Path 'C:\TB-link')) { cmd /c mklink /J "C:\TB-link" "C:\TB-linktarget" | Out-Null }
  }
}
function Test-PlantExists($p) { return [IO.File]::Exists((LP $p.Path)) }

function Remove-Plants {
  if (Test-Path 'C:\TB-link') { cmd /c rmdir "C:\TB-link" | Out-Null }   # junction first: never recurse through it
  foreach ($d in 'C:\Users\Public\TB-seed', 'C:\ProgramData\TB-seed', 'C:\Program Files\TB-seed', 'C:\Windows\Temp\TB-seed', 'C:\ProgramData\TB-seed-hidden', 'C:\TB-linktarget') {
    if (Test-Path -LiteralPath $d) { cmd /c rmdir /s /q "\\?\$d" | Out-Null }
  }
  if (Test-Path 'C:\TB-seed-root.zip') { Remove-Item 'C:\TB-seed-root.zip' -Force -ErrorAction SilentlyContinue }
}

# Which plants did Defender detect since a time? Matches event 1116 paths against each plant.
function Get-PlantDetections($Plants, [datetime]$Since) {
  $ev = @(Get-DefenderEvents -Since $Since -Ids 1116, 1117)
  $res = @{}
  foreach ($p in $Plants) {
    $hits = @($ev | Where-Object { $_.Id -eq 1116 -and $_.Path -and ($_.Path.ToLowerInvariant().Replace('\\?\', '')).Contains($p.Path.ToLowerInvariant()) })
    $acts = @($ev | Where-Object { $_.Id -eq 1117 -and $_.Path -and ($_.Path.ToLowerInvariant().Replace('\\?\', '')).Contains($p.Path.ToLowerInvariant()) })
    $res[$p.Id] = [pscustomobject]@{ Count = $hits.Count; Threat = ($hits | Select-Object -First 1).Threat; Action = ($acts | Select-Object -First 1).Action; First = ($hits | Select-Object -First 1).Time }
  }
  return $res
}

# ---------------------------------------------------------------- simulated sensors with CoolScan's limits drawn on the chart
function Start-CoolSim([double]$Cpu, [double]$Drive, [double]$Other = 50) {
  $t = [ordered]@{ 'Core 0' = $Cpu; 'Drive Temperature' = $Drive; 'GPU Temperature' = $Other }
  foreach ($k in $t.Keys) { Add-Series $k ($(if (Test-IsCpuLabel $k) { 101 } else { 90 })) 'simulated' }
  Start-Sim $SimFeed ([hashtable]$t)
}

# ---------------------------------------------------------------- HWiNFO
function Start-HwinfoTask { schtasks /run /tn HWiNFO | Out-Null }
function Stop-Hwinfo { Get-Process HWiNFO64 -ErrorAction SilentlyContinue | ForEach-Object { $_.Kill(); [void]$_.WaitForExit(10000) } }
function Wait-Feed([string]$Name, [double]$TimeoutSec) {
  $end = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $end) { if ((Read-Feed $Name).Ok) { return $true }; Wait-Bench 1 }
  return (Read-Feed $Name).Ok
}
