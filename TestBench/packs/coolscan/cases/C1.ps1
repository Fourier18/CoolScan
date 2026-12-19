# C1 - Report verdicts: a clean run, a heat stop and a detection each produce the matching report.
$plan = Get-CoolScanPlan
Start-CoolSim -Cpu 55 -Drive 45
$results = @()

Start-Step clean
$keys = Find-QuickFileStages $plan 2
$r = Start-CoolScanRun -Tag 'clean' -Only $keys -Limit 90 -Feed $SimFeed
$c = Wait-RunExit $r 300; $v = Get-ReportVerdict $r.Report
$ok1 = $c -eq 0 -and $v -eq 'CLEAN'
$results += , @('Clean run', 'CLEAN', "$v (exit $c)", $(if ($ok1) { 'match' } else { 'MISMATCH' }))
Complete-Step clean ($(if ($ok1) { 'passed' } else { 'failed' })) "Report: $v"

Start-Step heat
$st = Find-Stage $plan 40 600
$r = Start-CoolScanRun -Tag 'heat' -Only @($st.Key) -Limit 90 -Feed $SimFeed
[void](Wait-RunLog $r ('START ' + [regex]::Escape($st.Key)) 90)
Wait-Bench 4; Set-Sim @{ 'Drive Temperature' = 95 }
$c = Wait-RunExit $r 180; $v = Get-ReportVerdict $r.Report
Set-Sim @{ 'Drive Temperature' = 45 }
$ok2 = $c -eq 3 -and $v -eq 'INCOMPLETE - stopped by the heat guard'
$results += , @('Heat-stopped run', 'INCOMPLETE - stopped by the heat guard', "$v (exit $c)", $(if ($ok2) { 'match' } else { 'MISMATCH' }))
Complete-Step heat ($(if ($ok2) { 'passed' } else { 'failed' })) "Report: $v"

Start-Step detect
$p = (Get-PlantSet | Where-Object { $_.Id -eq 'root' })
try {
  Remove-Plants; New-Plants @($p); Wait-Bench 6
  if (-not (Test-PlantExists $p)) { $ok3 = $null; $v = 'real-time protection removed the test file on write'; $c = '-' }
  else {
    Wait-Bench 6  # let the cool-down margin clear after the heat run
    $r = Start-CoolScanRun -Tag 'detect' -Only @($p.Path) -Limit 90 -Feed $SimFeed
    $c = Wait-RunExit $r 300; $v = Get-ReportVerdict $r.Report
    $ok3 = $c -eq 2 -and $v -eq 'REVIEW NEEDED'
  }
} finally { Remove-Plants }
$results += , @('Run over a test file', 'REVIEW NEEDED', "$v (exit $c)", $(if ($ok3) { 'match' } elseif ($ok3 -eq $null) { 'not testable' } else { 'MISMATCH' }))
Complete-Step detect ($(if ($ok3) { 'passed' } elseif ($ok3 -eq $null) { 'inconclusive' } else { 'failed' })) "Report: $v"

Start-Step verdict
Add-Evidence verdict 'Reports' table (New-Table @('Run', 'Expected', 'Report said', 'Result') $results)
if ($ok1 -and $ok2 -and $ok3) { Set-Verdict passed 'All three reports lead with the verdict that matches what happened.'; Complete-Step verdict passed }
elseif ($ok1 -and $ok2 -and $ok3 -eq $null) { Set-Verdict inconclusive 'Clean and heat reports are right; the detection run could not be tested because real-time protection removed the test file first.'; Complete-Step verdict inconclusive }
else { Set-Verdict failed 'At least one report names the wrong verdict. See the table.'; Complete-Step verdict failed }
