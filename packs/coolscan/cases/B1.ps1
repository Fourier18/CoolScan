# B1 - Feed self-repair: break HWiNFO's feed the way the free build does after 12 hours, then let CoolScan fix it.
$enc = [Text.Encoding]::Default
$backup = Join-Path (Get-BenchRunDir) 'HWiNFO64.INI.before-test'

Start-Step break
if (-not (Test-Path $HwinfoIni)) { throw "HWiNFO settings not found at $HwinfoIni" }
Copy-Item $HwinfoIni $backup -Force
Stop-Hwinfo
$ini = [IO.File]::ReadAllText($HwinfoIni, $enc)
$ini = [regex]::Replace($ini, '(?im)^SensorsSM=.*$', 'SensorsSM=0')
[IO.File]::WriteAllText($HwinfoIni, $ini, $enc)
Start-HwinfoTask
Wait-Bench 12
$running = [bool](Get-Process HWiNFO64 -ErrorAction SilentlyContinue)
$feed = Read-Feed
Add-Evidence break 'Broken state' kv ([ordered]@{ 'HWiNFO running' = $running; 'Sensor feed present' = $feed.Ok; 'Feed problem' = $feed.Problem; 'SensorsSM in settings' = (Select-String -Path $HwinfoIni -Pattern '^SensorsSM=' | Select-Object -First 1).Line })
if ($feed.Ok -or -not $running) {
  Complete-Step break inconclusive 'Could not reproduce the broken state.'
  Copy-Item $backup $HwinfoIni -Force; Stop-Hwinfo; Start-HwinfoTask
  Set-Verdict inconclusive 'HWiNFO could not be put into the running-without-feed state, so there was nothing to repair.'; return
}
Complete-Step break passed 'HWiNFO running, feed off: the 12-hour state.'

Start-Step check
$log = Join-Path (Get-BenchRunDir) 'coolscan-log.txt'
$t0 = Get-Date
$p = Start-Process $CoolScanExe -PassThru -ArgumentList @('/feedcheck', '/log', "`"$log`"")
while (-not $p.HasExited) { Wait-Bench 1; if (((Get-Date) - $t0).TotalSeconds -gt 150) { $p.Kill(); break } }
$secs = [Math]::Round(((Get-Date) - $t0).TotalSeconds)
$lines = @(); if (Test-Path $log) { $lines = @(Get-Content $log) }
Add-Evidence check 'CoolScan log' lines $lines
Complete-Step check ($(if ($p.ExitCode -eq 0) { 'passed' } else { 'failed' })) "Feed check exit $($p.ExitCode) after $secs s."

Start-Step observe
$feed = Read-Feed
$sm = (Select-String -Path $HwinfoIni -Pattern '^SensorsSM=' | Select-Object -First 1).Line
$seen = [ordered]@{
  'Noticed the feed was off' = [bool]($lines -match 'sensor feed is off')
  'Closed and restarted HWiNFO' = [bool]($lines -match 'Repairing')
  'Switched Shared Memory on' = [bool]($lines -match 'Set SensorsSM=1')
  'Feed restored' = [bool]($lines -match 'feed restored')
}
Add-Evidence observe 'After the check' kv ([ordered]@{ 'Feed present now' = $feed.Ok; 'Sensors read' = $feed.Temps.Count; 'SensorsSM in settings' = $sm; 'Clicks needed' = 0 })
Add-Evidence observe 'Repair steps in the log' kv $seen
$ok = $feed.Ok -and $sm -eq 'SensorsSM=1' -and ($seen.Values -notcontains $false)
Complete-Step observe ($(if ($ok) { 'passed' } else { 'failed' })) ($(if ($ok) { "Feed back with $($feed.Temps.Count) sensors." } else { 'Repair incomplete.' }))

Start-Step verdict
if ($ok) { Set-Verdict passed "CoolScan found HWiNFO running without its feed, switched Shared Memory Support back on and had the feed up in $secs s, with no clicks."; Complete-Step verdict passed }
else {
  if (-not (Read-Feed).Ok) { Copy-Item $backup $HwinfoIni -Force; Stop-Hwinfo; Start-HwinfoTask; Write-BenchLog 'restored HWiNFO settings from the backup' }
  Set-Verdict failed 'CoolScan did not restore the feed by itself. The bench put HWiNFO back as it was.'; Complete-Step verdict failed
}
