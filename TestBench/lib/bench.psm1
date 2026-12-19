# Test Bench engine: shared by every case script. App-agnostic parts first, then helpers packs can use.
# A case script talks to the UI only through this module: steps, evidence, series, verdict, log.

$ErrorActionPreference = 'Stop'
$script:S = $null; $script:RunDir = $null; $script:T0 = $null

# ------------------------------------------------------------------ run state (what the UI reads)
function Initialize-Bench([string]$RunDir, $Pack, $Case) {
  $script:RunDir = $RunDir; $script:T0 = Get-Date
  $steps = @()
  foreach ($st in $Case.trajectory) {
    $steps += [ordered]@{ id = $st.id; phase = $st.phase; title = $st.title; detail = $st.detail; status = 'pending'; started = $null; ended = $null; summary = ''; evidence = @() }
  }
  $script:S = [ordered]@{
    runId = Split-Path $RunDir -Leaf; packId = $Pack.id; caseId = $Case.id; title = $Case.title
    status = 'running'; started = (Get-Date).ToString('o'); ended = $null; pid = $PID
    steps = $steps; verdict = $null; series = [ordered]@{}
  }
  Save-BenchState
}

function Save-BenchState {
  $json = $script:S | ConvertTo-Json -Depth 12 -Compress
  $tmp = Join-Path $script:RunDir 'state.tmp'
  [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding $false))
  for ($i = 0; $i -lt 20; $i++) { try { Move-Item $tmp (Join-Path $script:RunDir 'state.json') -Force; return } catch { Start-Sleep -Milliseconds 50 } }
}

function Write-BenchLog([string]$Message) {
  # A log line must never fail a test: retry briefly, writing with shared access so the UI can read at the same time.
  $line = (Get-Date).ToString('HH:mm:ss') + '  ' + $Message + "`r`n"
  $bytes = (New-Object Text.UTF8Encoding $false).GetBytes($line)
  for ($i = 0; $i -lt 20; $i++) {
    try {
      $fs = New-Object IO.FileStream((Join-Path $script:RunDir 'log.txt'), [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]'ReadWrite, Delete')
      try { $fs.Write($bytes, 0, $bytes.Length) } finally { $fs.Dispose() }
      return
    } catch { Start-Sleep -Milliseconds 50 }
  }
}

function Get-BenchRunDir { return $script:RunDir }
function Get-BenchStart { return $script:T0 }

function Get-Step([string]$Id) { foreach ($s in $script:S.steps) { if ($s.id -eq $Id) { return $s } }; throw "unknown step $Id" }

function Start-Step([string]$Id, [string]$Summary = '') {
  Test-BenchCancel
  $s = Get-Step $Id; $s.status = 'running'; $s.started = (Get-Date).ToString('o'); if ($Summary) { $s.summary = $Summary }
  Write-BenchLog ("> " + $s.title); Save-BenchState
}

function Complete-Step([string]$Id, [ValidateSet('passed','failed','info','skipped','inconclusive')][string]$Status, [string]$Summary = '') {
  $s = Get-Step $Id; $s.status = $Status; $s.ended = (Get-Date).ToString('o'); if ($Summary) { $s.summary = $Summary }
  Write-BenchLog ("  " + $Status + ": " + $s.summary); Save-BenchState
}

function Set-StepSummary([string]$Id, [string]$Summary) { (Get-Step $Id).summary = $Summary; Save-BenchState }

# kind: kv (ordered dictionary), table (@{columns; rows}), lines (string[]), text (string)
function Add-Evidence([string]$Id, [string]$Label, [ValidateSet('kv','table','lines','text')][string]$Kind, $Data) {
  $s = Get-Step $Id
  if ($Kind -eq 'lines') { $Data = [string[]]@($Data | ForEach-Object { [string]$_ }) }
  if ($Kind -eq 'kv') {
    $o = [ordered]@{}
    foreach ($k in @($Data.Keys)) {
      $v = $Data[$k]
      if ($v -is [datetime]) { $v = $v.ToString('yyyy-MM-dd HH:mm') }
      elseif ($v -ne $null -and -not ($v -is [bool] -or $v -is [int] -or $v -is [long] -or $v -is [double])) { $v = [string]$v }
      $o[[string]$k] = $v
    }
    $Data = $o
  }
  $s.evidence += [ordered]@{ label = $Label; kind = $Kind; data = $Data }
  Save-BenchState
}

function New-Table([string[]]$Columns, $Rows) { return [ordered]@{ columns = $Columns; rows = @($Rows) } }

function Set-Verdict([ValidateSet('passed','failed','inconclusive','error')][string]$Status, [string]$Summary) {
  $script:S.verdict = [ordered]@{ status = $Status; summary = $Summary }
  Write-BenchLog ("VERDICT " + $Status + ": " + $Summary); Save-BenchState
}

function Close-Bench([string]$Status) {
  $script:S.status = $Status; $script:S.ended = (Get-Date).ToString('o')
  foreach ($s in $script:S.steps) { if ($s.status -eq 'running') { $s.status = if ($Status -eq 'cancelled') { 'skipped' } else { 'failed' }; $s.ended = $script:S.ended } }
  Save-BenchState
}

function Test-BenchCancel { if (Test-Path (Join-Path $script:RunDir 'cancel.flag')) { throw 'BENCH_CANCELLED' } }

# Sleep in small slices; keeps the temperature series moving and honours Cancel.
function Wait-Bench([double]$Seconds) {
  $end = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $end) { Test-BenchCancel; Add-SimPoint; Start-Sleep -Milliseconds 500 }
}

# ------------------------------------------------------------------ temperature series (drawn beside the trajectory)
function Add-Series([string]$Name, [double]$Threshold, [string]$Note = '') {
  $script:S.series[$Name] = [ordered]@{ threshold = $Threshold; note = $Note; points = @() }
}
function Add-SeriesPoint([string]$Name, [double]$Value) {
  $sr = $script:S.series[$Name]; if (-not $sr) { return }
  $t = [Math]::Round(((Get-Date) - $script:T0).TotalSeconds, 1)
  $sr.points += ,@($t, $Value)
  if ($sr.points.Count -gt 900) { $sr.points = $sr.points[($sr.points.Count - 900)..($sr.points.Count - 1)] }
}

# ------------------------------------------------------------------ sensor simulator (fake HWiNFO feed under its own name)
$script:Sim = $null
function Start-Sim([string]$Name, [hashtable]$Temps) {
  $ctl = Join-Path $script:RunDir 'sim.json'
  $script:Sim = @{ Name = $Name; Control = $ctl; Temps = @{} + $Temps; Proc = $null; Last = (Get-Date).AddDays(-1) }
  Write-SimControl
  $simPs = Join-Path $PSScriptRoot 'sim.ps1'
  $script:Sim.Proc = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File', "`"$simPs`"", '-Name', $Name, '-Control', "`"$ctl`"")
  for ($i = 0; $i -lt 40; $i++) {
    if ((Read-Feed $Name).Ok) { Write-BenchLog "simulator up: $Name"; Add-SimPoint -Force; return }
    Start-Sleep -Milliseconds 250
  }
  throw "sensor simulator did not start ($Name)"
}
function Write-SimControl([switch]$Stop) {
  $o = @{ temps = $script:Sim.Temps; stop = [bool]$Stop }
  [IO.File]::WriteAllText($script:Sim.Control, ($o | ConvertTo-Json -Compress), (New-Object Text.UTF8Encoding $false))
}
function Set-Sim([hashtable]$Temps) {
  foreach ($k in $Temps.Keys) { $script:Sim.Temps[$k] = $Temps[$k] }
  Write-SimControl
  Write-BenchLog ("simulator: " + (($Temps.GetEnumerator() | ForEach-Object { $_.Key + ' = ' + $_.Value + ' C' }) -join ', '))
  Add-SimPoint -Force
}
function Add-SimPoint([switch]$Force) {
  if (-not $script:Sim) { return }
  if (-not $Force -and ((Get-Date) - $script:Sim.Last).TotalSeconds -lt 1) { return }
  $script:Sim.Last = Get-Date
  foreach ($k in $script:Sim.Temps.Keys) { Add-SeriesPoint $k ([double]$script:Sim.Temps[$k]) }
  Save-BenchState
}
function Stop-Sim {
  if (-not $script:Sim) { return }
  try { Write-SimControl -Stop } catch { }
  Start-Sleep -Milliseconds 800
  try { if ($script:Sim.Proc -and -not $script:Sim.Proc.HasExited) { $script:Sim.Proc.Kill() } } catch { }
  $script:Sim = $null
}

# ------------------------------------------------------------------ reading an HWiNFO-format feed (same layout CoolScan reads)
function Read-Feed([string]$Name = 'Global\HWiNFO_SENS_SM2') {
  $r = @{ Ok = $false; Problem = ''; Temps = @{} }
  try {
    $m = [IO.MemoryMappedFiles.MemoryMappedFile]::OpenExisting($Name, [IO.MemoryMappedFiles.MemoryMappedFileRights]::Read)
    try {
      $v = $m.CreateViewAccessor(0, 0, [IO.MemoryMappedFiles.MemoryMappedFileAccess]::Read)
      if ($v.ReadUInt32(0) -ne 0x53695748) { $r.Problem = 'signature missing'; return $r }
      $off = $v.ReadUInt32(32); $size = $v.ReadUInt32(36); $n = $v.ReadUInt32(40)
      for ($i = 0; $i -lt $n; $i++) {
        $b = $off + [long]$i * $size
        if ($v.ReadUInt32($b) -ne 1) { continue }
        $buf = New-Object byte[] 128; [void]$v.ReadArray($b + 140, $buf, 0, 128)
        $z = [Array]::IndexOf($buf, [byte]0); if ($z -lt 0) { $z = 128 }
        $label = [Text.Encoding]::Default.GetString($buf, 0, $z); $l = $label.ToLowerInvariant()
        if ($l.Contains('distance') -or $l.Contains('tjmax') -or $l.Contains('limit') -or $l.Contains('max')) { continue }
        $val = $v.ReadDouble($b + 284); if ($val -le 0 -or $val -gt 150) { continue }
        if (-not $r.Temps.ContainsKey($label) -or $val -gt $r.Temps[$label]) { $r.Temps[$label] = $val }
      }
      $r.Ok = $r.Temps.Count -gt 0; if (-not $r.Ok) { $r.Problem = 'no temperature sensors' }
    } finally { $m.Dispose() }
  } catch { $r.Problem = $_.Exception.InnerException.Message; if (-not $r.Problem) { $r.Problem = $_.Exception.Message } }
  return $r
}
function Test-IsCpuLabel([string]$Label) { $l = $Label.ToLowerInvariant(); return $l.StartsWith('core ') -or $l.StartsWith('cpu') }

# ------------------------------------------------------------------ Defender event log
function Get-DefenderEvents([datetime]$Since, [int[]]$Ids = @(1000, 1001, 1002, 1116, 1117)) {
  $ev = Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Windows Defender/Operational'; Id = $Ids; StartTime = $Since } -ErrorAction SilentlyContinue
  foreach ($e in @($ev)) {
    if (-not $e) { continue }
    $d = @{}; foreach ($x in ([xml]$e.ToXml()).Event.EventData.Data) { $d[$x.Name] = [string]$x.'#text' }
    $res = $d['Scan Resources']; $paths = @()
    if ($res) { foreach ($p in ($res -split ';')) { $p = $p.Trim(); if ($p) { $paths += ($p -replace '^[a-z]+:_', '') } } }
    $secs = $null; if ($d.ContainsKey('Scan Time Hours')) { $secs = [int]$d['Scan Time Hours'] * 3600 + [int]$d['Scan Time Minutes'] * 60 + [int]$d['Scan Time Seconds'] }
    [pscustomobject]@{
      Id = $e.Id; Time = $e.TimeCreated; ScanId = $d['Scan ID']; Params = $d['Scan Parameters']; Resources = $paths
      Seconds = $secs; Threat = $d['Threat Name']; Path = $d['Path']; Action = $d['Action Name']; StopReason = $d['Stop Reason']
    }
  }
}

# ------------------------------------------------------------------ the antivirus test file (stored XOR-encoded so no script holds the raw string)
$script:TestHex = '6f02781667127776676c036b676d6f02031f67691e0074741e004a13727e7476651a64637679737665731a7679637e617e6562641a637264631a717e7b7216137f1c7f1d'
function Get-TestFileBytes {
  $b = New-Object byte[] ($script:TestHex.Length / 2)
  for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($script:TestHex.Substring($i * 2, 2), 16) -bxor 0x37 }
  return , $b
}
function New-TestZip([string]$Path, [switch]$Nested) {
  Add-Type -AssemblyName System.IO.Compression
  $bytes = Get-TestFileBytes
  $inner = New-Object IO.MemoryStream
  $za = New-Object IO.Compression.ZipArchive($inner, [IO.Compression.ZipArchiveMode]::Create, $true)
  $en = $za.CreateEntry('test-file.com'); $st = $en.Open(); $st.Write($bytes, 0, $bytes.Length); $st.Dispose(); $za.Dispose()
  $data = $inner.ToArray()
  if ($Nested) {
    $outer = New-Object IO.MemoryStream
    $zb = New-Object IO.Compression.ZipArchive($outer, [IO.Compression.ZipArchiveMode]::Create, $true)
    $en2 = $zb.CreateEntry('inner.zip'); $st2 = $en2.Open(); $st2.Write($data, 0, $data.Length); $st2.Dispose(); $zb.Dispose()
    $data = $outer.ToArray()
  }
  $dir = [IO.Path]::GetDirectoryName($Path)
  [void][IO.Directory]::CreateDirectory($dir)
  [IO.File]::WriteAllBytes($Path, $data)
}

Export-ModuleMember -Function *
