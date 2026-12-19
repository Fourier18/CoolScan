# B6 - Resume after a heat stop: the second run skips finished steps and redoes only the stopped one and the rest.
$plan = Get-CoolScanPlan
$long = Find-Stage $plan 40 600
$nb = Get-NeighbourStages $plan $long.Key 1 1
if ($nb.Before.Count -lt 1 -or $nb.After.Count -lt 1) { throw 'need a step on each side of the long step' }
$s1 = $nb.Before[0]; $s2 = $long.Key; $s3 = $nb.After[0]; $keys = @($s1, $s2, $s3)
$state = Join-Path (Get-BenchRunDir) 'shared-state.txt'

Start-Step run1
Start-CoolSim -Cpu 60 -Drive 45
$r1 = Start-CoolScanRun -Tag 'run1' -Only $keys -Limit 90 -Feed $SimFeed -State $state
if (-not (Wait-RunLog $r1 ('START ' + [regex]::Escape($s2)) 900)) { Add-Evidence run1 'CoolScan log' lines (Get-LogExcerpt $r1); throw 'step two never started' }
Wait-Bench 5
Set-Sim @{ 'Drive Temperature' = 95 }
$c1 = Wait-RunExit $r1 180
Add-Evidence run1 'First run' lines (Get-LogExcerpt $r1)
Complete-Step run1 ($(if ($c1 -eq 3) { 'passed' } else { 'failed' })) "Exit $c1 ($($ExitMeaning[$c1]))."

Start-Step state
$recorded = @(); if (Test-Path $state) { $recorded = @(Get-Content $state | Select-Object -Skip 1) }
$has = { param($k) [bool]($recorded | Where-Object { $_ -ieq $k }) }
Add-Evidence state 'Recorded as done' kv ([ordered]@{ 'Step 1' = (& $has $s1); 'Step 2 (stopped)' = (& $has $s2); 'Step 3 (never reached)' = (& $has $s3) })
$stateOk = (& $has $s1) -and -not (& $has $s2) -and -not (& $has $s3)
Complete-Step state ($(if ($stateOk) { 'passed' } else { 'failed' })) ($(if ($stateOk) { 'Only step 1 recorded.' } else { 'Recorded state is wrong.' }))

Start-Step run2
Set-Sim @{ 'Drive Temperature' = 45 }
Wait-Bench 6
$r2 = Start-CoolScanRun -Tag 'run2' -Only $keys -Limit 90 -Feed $SimFeed -State $state
$c2 = Wait-RunExit $r2 1800
Complete-Step run2 ($(if ($c2 -eq 0) { 'passed' } else { 'failed' })) "Exit $c2 ($($ExitMeaning[$c2]))."

Start-Step observe
$t2 = Get-StepTimes $r2
$rows = foreach ($k in $keys) { , @($k, $(if ($t2.Contains($k)) { $t2[$k].Result } else { 'skipped (already done)' })) }
Add-Evidence observe 'Second run' table (New-Table @('Step', 'Second run') $rows)
Add-Evidence observe 'CoolScan log' lines (Get-LogExcerpt $r2)
$resumeOk = (-not $t2.Contains($s1)) -and $t2.Contains($s2) -and $t2[$s2].Result -eq 'done' -and $t2.Contains($s3) -and $t2[$s3].Result -eq 'done'
Complete-Step observe ($(if ($resumeOk) { 'passed' } else { 'failed' })) ($(if ($resumeOk) { 'Picked up at step 2.' } else { 'Did not resume correctly.' }))

Start-Step verdict
if ($stateOk -and $resumeOk) { Set-Verdict passed 'After the heat stop, the second run skipped the finished step and scanned only the stopped step and the one after it.'; Complete-Step verdict passed }
else { Set-Verdict failed 'Resume did not behave as required. See the recorded state and the second run.'; Complete-Step verdict failed }
