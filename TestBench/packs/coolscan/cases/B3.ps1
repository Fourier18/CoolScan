# B3 - CPU limit sits exactly at 101 C: 100 never cancels, 101.5 does.
$plan = Get-CoolScanPlan
Start-Step sim
Start-CoolSim -Cpu 60 -Drive 45
Complete-Step sim passed 'Simulated feed up, cool, so the scan can start.'

Start-Step run
$st = Find-Stage $plan 60 900
$run = Start-CoolScanRun -Tag 'run' -Only @($st.Key) -Limit 90 -Feed $SimFeed
if (-not (Wait-RunLog $run ('START ' + [regex]::Escape($st.Key)) 90)) { Add-Evidence run 'CoolScan log' lines (Get-LogExcerpt $run); throw 'the scan step never started' }
Complete-Step run passed ("Scanning " + $st.Key)

Start-Step hold '25 s at 100 C...'
Set-Sim @{ 'Core 0' = 100 }
Wait-Bench 25
$hotEarly = @(Get-RunLog $run | Where-Object { $_ -match '\bHOT: ' })
$stillRunning = -not $run.Proc.HasExited
Add-Evidence hold 'At 100 C' kv ([ordered]@{ 'HOT lines' = $hotEarly.Count; 'Scan still running' = $stillRunning })
$holdOk = $hotEarly.Count -eq 0 -and $stillRunning
Complete-Step hold ($(if ($holdOk) { 'passed' } else { 'failed' })) ($(if ($holdOk) { '100 C for 25 s: no cancel.' } else { 'Cancelled at 100 C.' }))

Start-Step rise
$tHeat = Get-Date
Set-Sim @{ 'Core 0' = 101.5 }
Complete-Step rise passed 'Core 0 at 101.5 C.'

Start-Step observe
$hot = Wait-RunLog $run '\bHOT: ' 60
$code = Wait-RunExit $run 120
Add-Evidence observe 'Guard response' kv ([ordered]@{ 'HOT line' = $(if ($hot) { $hot.Substring(20) } else { 'none' }); 'Exit code' = "$code ($($ExitMeaning[$code]))" })
Add-Evidence observe 'CoolScan log' lines (Get-LogExcerpt $run)
$riseOk = $hot -and $hot -match 'Core 0' -and $code -eq 3
Complete-Step observe ($(if ($riseOk) { 'passed' } else { 'failed' })) ($(if ($riseOk) { 'Cancelled on Core 0.' } else { 'No cancel at 101.5 C.' }))

Start-Step verdict
if ($holdOk -and $riseOk) { Set-Verdict passed 'The CPU limit is exactly 101 C: 100 C ran on for 25 s without a cancel, 101.5 C cancelled the scan.'; Complete-Step verdict passed }
else { Set-Verdict failed ($(if (-not $holdOk) { 'The scan was cancelled at 100 C, below the 101 C CPU limit.' } else { 'The scan was not cancelled at 101.5 C.' })); Complete-Step verdict failed }
