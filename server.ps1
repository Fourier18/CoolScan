# Test Bench server: serves the UI and a small API on 127.0.0.1 only. Runs elevated (cases scan and change settings).
# Every pack in .\packs\<id>\pack.json is offered; nothing here knows about any particular app.
param([string]$DataDir = (Join-Path $env:LOCALAPPDATA 'TestBench'), [int]$IdleMinutes = 45)

$ErrorActionPreference = 'Stop'
$Root = $PSScriptRoot
$RunsDir = Join-Path $DataDir 'runs'
[void](New-Item -ItemType Directory -Force $RunsDir)
$utf8 = New-Object Text.UTF8Encoding $false
function Write-ServerLog($m) { Add-Content (Join-Path $DataDir 'server-log.txt') ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  ' + $m) -Encoding UTF8 }

# ---------------------------------------------------------------- listener on a free port, with a per-start token
$listener = $null; $port = 0
foreach ($try in (47800..47899 | Get-Random -Count 100)) {
  $l = New-Object Net.HttpListener; $l.Prefixes.Add("http://127.0.0.1:$try/")
  try { $l.Start(); $listener = $l; $port = $try; break } catch { $l.Close() }
}
if (-not $listener) { Write-ServerLog 'no free port in 47800-47899'; exit 1 }
$token = [Guid]::NewGuid().ToString('N')
[IO.File]::WriteAllText((Join-Path $DataDir 'server.json'), (@{ port = $port; token = $token; pid = $PID; started = (Get-Date).ToString('o') } | ConvertTo-Json -Compress), $utf8)
Write-ServerLog "listening on 127.0.0.1:$port (pid $PID)"

# Defender's status query takes seconds: a background thread refreshes it each minute so no request waits on it.
$DefBox = [hashtable]::Synchronized(@{})
$defPs = [powershell]::Create().AddScript({
  param($box)
  while ($true) {
    try { $m = Get-MpComputerStatus; $box.v = [ordered]@{ realtime = [bool]$m.RealTimeProtectionEnabled; antivirus = [bool]$m.AntivirusEnabled } } catch { }
    Start-Sleep 60
  }
}).AddArgument($DefBox)
[void]$defPs.BeginInvoke()

# ---------------------------------------------------------------- packs
function Get-Packs {
  $res = @()
  foreach ($d in (Get-ChildItem (Join-Path $Root 'packs') -Directory -ErrorAction SilentlyContinue)) {
    $pj = Join-Path $d.FullName 'pack.json'
    if (Test-Path $pj) { $p = Get-Content $pj -Raw -Encoding UTF8 | ConvertFrom-Json; $p | Add-Member -NotePropertyName dir -NotePropertyValue $d.FullName -Force; $res += $p }
  }
  return $res
}
function Find-Case($packs, $packId, $caseId) {
  foreach ($p in $packs) { if ($p.id -ne $packId) { continue }; foreach ($g in $p.groups) { foreach ($c in $g.cases) { if ($c.id -eq $caseId) { return @{ Pack = $p; Case = $c } } } } }
  return $null
}

# ---------------------------------------------------------------- runs
function Read-RunState($dir) {
  $f = Join-Path $dir 'state.json'
  for ($i = 0; $i -lt 10; $i++) { try {
      $fs = New-Object IO.FileStream($f, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
      try { $txt = (New-Object IO.StreamReader($fs, $utf8)).ReadToEnd() } finally { $fs.Dispose() }
      $x = $txt | ConvertFrom-Json; if ($x) { return $x }
    } catch { }
    Start-Sleep -Milliseconds 50 }
  return $null
}
# A run whose process vanished without closing its state is marked as an error, so the UI never shows a ghost "running".
function Repair-RunState($dir, $s) {
  if ($s -and $s.status -eq 'running') {
    $alive = $false; try { $pr = Get-Process -Id $s.pid -ErrorAction Stop; $alive = $pr.ProcessName -like 'powershell*' } catch { }
    if (-not $alive) {
      $s.status = 'error'; $s.ended = (Get-Date).ToString('o')
      if (-not $s.verdict) { $s.verdict = [pscustomobject]@{ status = 'error'; summary = 'The test process ended without finishing (closed or crashed).' } }
      [IO.File]::WriteAllText((Join-Path $dir 'state.json'), ($s | ConvertTo-Json -Depth 12 -Compress), $utf8)
    }
  }
  return $s
}
function Get-RunList {
  $out = @()
  foreach ($d in (Get-ChildItem $RunsDir -Directory | Sort-Object Name -Descending | Select-Object -First 200)) {
    $s = Repair-RunState $d.FullName (Read-RunState $d.FullName)
    if (-not $s) { continue }
    $out += [ordered]@{ runId = $s.runId; packId = $s.packId; caseId = $s.caseId; title = $s.title; status = $s.status; started = $s.started; ended = $s.ended; verdict = $s.verdict }
  }
  return , $out
}
function Get-ActiveRun { foreach ($r in (Get-RunList)) { if ($r.status -eq 'running') { return $r } }; return $null }

function Get-SystemStatus($packs) {
  $st = [ordered]@{ busy = $null; packs = [ordered]@{} }
  $a = Get-ActiveRun; if ($a) { $st.busy = $a.runId }
  foreach ($p in $packs) {
    $blockers = @()
    if ($p.guard -and $p.guard.processes) { foreach ($n in $p.guard.processes) { if (Get-Process -Name $n -ErrorAction SilentlyContinue) { $blockers += $n } } }
    # a test run of our own also shows up as the app's process; it is the bench's, not a blocker
    if ($a -and $a.packId -eq $p.id) { $blockers = @() }
    $st.packs[$p.id] = [ordered]@{ blocked = ($blockers.Count -gt 0); blockers = $blockers; message = $(if ($blockers.Count) { $p.guard.message } else { '' }) }
  }
  if ($DefBox.v) { $st.defender = $DefBox.v }
  return $st
}

function Start-Run($packs, $body) {
  $fc = Find-Case $packs $body.packId $body.caseId
  if (-not $fc) { return @{ code = 404; body = @{ error = 'That test is not in the pack.' } } }
  $active = Get-ActiveRun
  if ($active) { return @{ code = 409; body = @{ error = "Another test is running ($($active.caseId)). Wait for it or cancel it first." } } }
  if ($fc.Case.mutating) {
    $sys = Get-SystemStatus $packs
    if ($sys.packs[$fc.Pack.id].blocked) { return @{ code = 409; body = @{ error = $fc.Pack.guard.message } } }
  }
  $id = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + $fc.Case.id
  $dir = Join-Path $RunsDir $id; [void](New-Item -ItemType Directory -Force $dir)
  $rc = Join-Path $Root 'lib\run-case.ps1'
  $pr = Start-Process powershell.exe -WindowStyle Hidden -PassThru -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$rc`"", '-PackDir', "`"$($fc.Pack.dir)`"", '-CaseId', $fc.Case.id, '-RunDir', "`"$dir`"")
  # wait briefly for the run to write its first state so the UI never sees an empty run
  for ($i = 0; $i -lt 40 -and -not (Test-Path (Join-Path $dir 'state.json')); $i++) { Start-Sleep -Milliseconds 100 }
  if (-not (Test-Path (Join-Path $dir 'state.json'))) {
    [IO.File]::WriteAllText((Join-Path $dir 'state.json'), (@{ runId = $id; packId = $fc.Pack.id; caseId = $fc.Case.id; title = $fc.Case.title; status = 'running'; started = (Get-Date).ToString('o'); pid = $pr.Id; steps = @(); series = @{} } | ConvertTo-Json -Compress), $utf8)
  }
  Write-ServerLog "run $id started (pid $($pr.Id))"
  return @{ code = 201; body = @{ runId = $id } }
}

# ---------------------------------------------------------------- http
$mime = @{ '.html' = 'text/html; charset=utf-8'; '.css' = 'text/css; charset=utf-8'; '.js' = 'text/javascript; charset=utf-8'; '.svg' = 'image/svg+xml'; '.ico' = 'image/x-icon'; '.png' = 'image/png'; '.woff2' = 'font/woff2' }
function Send($ctx, [int]$code, $obj, [string]$type = 'application/json; charset=utf-8') {
  $r = $ctx.Response; $r.StatusCode = $code; $r.ContentType = $type
  $r.Headers['Cache-Control'] = 'no-store'; $r.Headers['X-Content-Type-Options'] = 'nosniff'
  if ($obj -is [byte[]]) { $b = $obj } elseif ($obj -is [string]) { $b = $utf8.GetBytes($obj) } else { $b = $utf8.GetBytes(($obj | ConvertTo-Json -Depth 14 -Compress)) }
  $r.ContentLength64 = $b.Length; $r.OutputStream.Write($b, 0, $b.Length); $r.OutputStream.Close()
}

$lastHit = Get-Date; $quit = $false
while (-not $quit) {
  $ar = $listener.BeginGetContext($null, $null)
  while (-not $ar.AsyncWaitHandle.WaitOne(30000)) {
    if (((Get-Date) - $lastHit).TotalMinutes -ge $IdleMinutes -and -not (Get-ActiveRun)) { Write-ServerLog 'idle; stopping'; $quit = $true; break }
  }
  if ($quit) { break }
  $ctx = $listener.EndGetContext($ar); $lastHit = Get-Date
  try {
    $req = $ctx.Request; $path = $req.Url.AbsolutePath
    if ($req.Url.Host -ne '127.0.0.1') { Send $ctx 403 @{ error = 'local only' }; continue }
    if ($path.StartsWith('/api/')) {
      if ($req.Headers['X-Bench-Token'] -ne $token) { Send $ctx 401 @{ error = 'Open the bench from its Start menu entry.' }; continue }
      $packs = Get-Packs
      $body = $null
      if ($req.HasEntityBody) { $sr = New-Object IO.StreamReader($req.InputStream, $utf8); $txt = $sr.ReadToEnd(); if ($txt) { $body = $txt | ConvertFrom-Json } }
      $m = $req.HttpMethod
      if ($m -eq 'GET' -and $path -eq '/api/packs') { Send $ctx 200 @{ packs = @($packs | Select-Object * -ExcludeProperty dir); status = (Get-SystemStatus $packs) } }
      elseif ($m -eq 'GET' -and $path -eq '/api/status') { Send $ctx 200 (Get-SystemStatus $packs) }
      elseif ($m -eq 'GET' -and $path -eq '/api/runs') { Send $ctx 200 @{ runs = (Get-RunList) } }
      elseif ($m -eq 'GET' -and $path -match '^/api/runs/([\w-]+)$') {
        $dir = Join-Path $RunsDir $matches[1]
        if (-not (Test-Path $dir)) { Send $ctx 404 @{ error = 'No such run.' }; continue }
        $s = Repair-RunState $dir (Read-RunState $dir)
        if (-not $s) { Send $ctx 503 @{ error = 'The run state is being written; try again.' }; continue }
        # plain .NET strings: Get-Content's strings carry provider objects that ConvertTo-Json walks forever
        $log = @(); $lf = Join-Path $dir 'log.txt'
        if (Test-Path $lf) {
          # share read/write: the running test appends to this file while we read it
          $fs = New-Object IO.FileStream($lf, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
          try { $all = (New-Object IO.StreamReader($fs, $utf8)).ReadToEnd() -split "`r?`n" } finally { $fs.Dispose() }
          $log = [string[]]($all | Where-Object { $_ -ne '' } | Select-Object -Last 400)
        }
        Send $ctx 200 @{ run = $s; log = $log }
      }
      elseif ($m -eq 'POST' -and $path -eq '/api/runs') { $res = Start-Run $packs $body; Send $ctx $res.code $res.body }
      elseif ($m -eq 'POST' -and $path -match '^/api/runs/([\w-]+)/cancel$') {
        $dir = Join-Path $RunsDir $matches[1]
        if (Test-Path $dir) { Set-Content (Join-Path $dir 'cancel.flag') 'cancel'; Send $ctx 202 @{ ok = $true } } else { Send $ctx 404 @{ error = 'No such run.' } }
      }
      elseif ($m -eq 'POST' -and $path -eq '/api/quit') { Send $ctx 200 @{ ok = $true }; $quit = $true }
      else { Send $ctx 404 @{ error = 'Unknown request.' } }
    }
    else {
      if ($path -eq '/') { $path = '/index.html' }
      $f = [IO.Path]::GetFullPath((Join-Path (Join-Path $Root 'ui') $path.TrimStart('/')))
      if (-not $f.StartsWith((Join-Path $Root 'ui'), [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path $f -PathType Leaf)) { Send $ctx 404 'Not found' 'text/plain'; continue }
      $ext = [IO.Path]::GetExtension($f).ToLowerInvariant()
      Send $ctx 200 ([IO.File]::ReadAllBytes($f)) ($(if ($mime[$ext]) { $mime[$ext] } else { 'application/octet-stream' }))
    }
  }
  catch {
    Write-ServerLog ("error on " + $ctx.Request.Url.AbsolutePath + ": " + $_.Exception.Message)
    try { Send $ctx 500 @{ error = $_.Exception.Message } } catch { }
  }
}
$listener.Stop(); $listener.Close()
Remove-Item (Join-Path $DataDir 'server.json') -ErrorAction SilentlyContinue
Write-ServerLog 'stopped'
