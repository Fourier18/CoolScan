# B2 - Drive too hot: a non-CPU sensor at the stop limit cancels a running scan within two readings.
$plan = Get-CoolScanPlan
Start-Step sim
Start-CoolSim -Cpu 55 -Drive 45
Complete-Step sim passed 'Simulated feed up: CPU 55 C, drive 45 C.'

Start-Step run
$st = Find-Stage $plan 40 600
$run = Start-CoolScanRun -Tag 'run' -Only @($st.Key) -Limit 90 -Feed $SimFeed
$hit = Wait-RunLog $run ('START ' + [regex]::Escape($st.Key)) 90
if (-not $hit) { Add-Evidence run 'CoolScan log' lines (Get-LogExcerpt $run); throw 'the scan step never started' }
Complete-Step run passed ("Scanning " + $st.Key + $(if ($st.Sec) { " (took $($st.Sec) s last time)" } else { '' }))
Wait-Bench 5

Start-Step heat
$tHeat = Get-Date
Set-Sim @{ 'Drive Temperature' = 95 }
Complete-Step heat passed 'Drive at 95 C, stop limit 90 C.'

Start-Step observe
$hot = Wait-RunLog $run '\bHOT: ' 60
$code = Wait-RunExit $run 120
$lag = $null; if ($hot) { $lag = ([datetime]::ParseExact($hot.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', $null) - $tHeat).TotalSeconds }
$stopped = [bool](Get-RunLog $run | Where-Object { $_ -match 'STOPPED during' })
$verdictLine = Get-ReportVerdict $run.Report
Add-Evidence observe 'Guard response' kv ([ordered]@{ 'HOT line' = $(if ($hot) { $hot.Substring(20) } else { 'none' }); 'Seconds from heat to cancel' = $(if ($lag -ne $null) { [Math]::Max(0, [Math]::Round($lag)) } else { '-' }); 'Step stopped' = $stopped; 'Exit code' = "$code ($($ExitMeaning[$code]))"; 'Report verdict' = $verdictLine })
Add-Evidence observe 'CoolScan log' lines (Get-LogExcerpt $run)
$ok = $hot -and $hot -match 'Drive Temperature' -and $lag -le 20 -and $stopped -and $code -eq 3 -and $verdictLine -like 'INCOMPLETE - stopped by the heat guard'
Complete-Step observe ($(if ($ok) { 'passed' } else { 'failed' })) ($(if ($hot) { "Cancelled $([Math]::Round($lag)) s after the heat." } else { 'No cancel.' }))

Start-Step verdict
if ($ok) { Set-Verdict passed "The guard cancelled the scan $([Math]::Round($lag)) s after the drive reached 95 C (limit 20 s), named the drive as the cause, and the report says it was stopped by the heat guard."; Complete-Step verdict passed }
else { Set-Verdict failed 'The guard did not stop the scan as required. See the guard response.'; Complete-Step verdict failed }
