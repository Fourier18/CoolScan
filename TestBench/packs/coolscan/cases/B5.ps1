# B5 - Feed lost mid-run: HWiNFO is closed during a step; CoolScan must restore the feed before the next step.
$plan = Get-CoolScanPlan
Start-Step run
if (-not (Read-Feed).Ok) { Start-HwinfoTask; [void](Wait-Feed 'Global\HWiNFO_SENS_SM2' 45) }
if (-not (Read-Feed).Ok) { throw 'the real HWiNFO feed is not available to start from' }
$st = Find-Stage $plan 30 300
$after = (Get-NeighbourStages $plan $st.Key 0 2).After
$keys = @($st.Key) + $after
$run = Start-CoolScanRun -Tag 'run' -Only $keys -Limit 90
if (-not (Wait-RunLog $run ('START ' + [regex]::Escape($st.Key)) 600)) { Add-Evidence run 'CoolScan log' lines (Get-LogExcerpt $run); throw 'the long step never started' }
Complete-Step run passed ("Three steps on the real feed; first: " + $st.Key)

Start-Step kill
Wait-Bench 4
$tKill = Get-Date
Stop-Hwinfo
Complete-Step kill passed ('HWiNFO closed at ' + $tKill.ToString('HH:mm:ss') + '.')

Start-Step observe
$code = Wait-RunExit $run 1200
$lines = Get-RunLog $run
$times = Get-StepTimes $run
function LT($l) { [datetime]::ParseExact($l.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', $null) }
$offline = $lines | Where-Object { $_ -match 'temperature guard offline' -and (LT $_) -ge $tKill.AddSeconds(-2) } | Select-Object -First 1
$online = $lines | Where-Object { $_ -match 'temperature guard online' -and (LT $_) -ge $tKill } | Select-Object -First 1
$nextStart = $null; foreach ($k in $after) { if ($times.Contains($k)) { $nextStart = $times[$k].Start; break } }
$feedBeforeNext = $online -and $nextStart -and (LT $online) -le $nextStart
$doneN = @($times.Values | Where-Object { $_.Result -eq 'done' }).Count
Add-Evidence observe 'What happened' kv ([ordered]@{
  'Guard went offline' = $(if ($offline) { (LT $offline).ToString('HH:mm:ss') } else { 'not logged' })
  'Guard back online' = $(if ($online) { (LT $online).ToString('HH:mm:ss') } else { 'never' })
  'Next step started' = $(if ($nextStart) { $nextStart.ToString('HH:mm:ss') } else { 'never' })
  'Feed back before next step' = [bool]$feedBeforeNext
  'Steps finished' = "$doneN of $($keys.Count)"; 'Exit code' = "$code ($($ExitMeaning[$code]))"
})
Add-Evidence observe 'CoolScan log' lines (Get-LogExcerpt $run)
$ok = $offline -and $feedBeforeNext -and $doneN -eq $keys.Count
Complete-Step observe ($(if ($ok) { 'passed' } else { 'failed' })) ($(if ($ok) { 'Feed restored before the next step.' } else { 'See what happened.' }))

Start-Step verdict
if (-not (Read-Feed).Ok) { Start-HwinfoTask; Write-BenchLog 'HWiNFO restarted by the bench afterwards' }
if ($ok) { Set-Verdict passed 'CoolScan noticed the feed was gone, brought HWiNFO back before the next step, and finished all steps with the guard online.'; Complete-Step verdict passed }
elseif ($nextStart -and -not $feedBeforeNext) { Set-Verdict failed 'CoolScan started the next step without the temperature feed: it scanned unguarded.'; Complete-Step verdict failed }
else { Set-Verdict failed 'The feed was not restored, or the run did not finish. See what happened.'; Complete-Step verdict failed }
