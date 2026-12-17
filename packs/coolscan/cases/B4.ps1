# B4 - Cool-down wait: within 10 C of the limit CoolScan waits between steps, then carries on once cool.
$plan = Get-CoolScanPlan
Start-Step sim
Start-CoolSim -Cpu 60 -Drive 85
Complete-Step sim passed 'Drive at 85 C: inside the 10 C margin below the 90 C stop.'

Start-Step run
$keys = Find-QuickFileStages $plan 2
if ($keys.Count -lt 2) { throw 'could not find two quick file steps in the plan' }
$run = Start-CoolScanRun -Tag 'run' -Only $keys -Limit 90 -Feed $SimFeed
Complete-Step run passed ("Two steps: " + ($keys -join ', '))

Start-Step wait '20 s warm...'
$cool = Wait-RunLog $run 'cooling before' 30
Wait-Bench 20
$early = @(Get-RunLog $run | Where-Object { $_ -match ' START ' })
Add-Evidence wait 'While warm' kv ([ordered]@{ 'Cooling line' = $(if ($cool) { $cool.Substring(20) } else { 'none' }); 'Steps started' = $early.Count })
$waitOk = $cool -and $early.Count -eq 0
Complete-Step wait ($(if ($waitOk) { 'passed' } else { 'failed' })) ($(if ($waitOk) { 'Waited, no step started.' } else { 'Did not wait.' }))

Start-Step drop
Set-Sim @{ 'Drive Temperature' = 60 }
Complete-Step drop passed 'Drive at 60 C.'

Start-Step observe
$code = Wait-RunExit $run 300
$times = Get-StepTimes $run
$rows = @($times.Keys | ForEach-Object { , @($_, $times[$_].Start.ToString('HH:mm:ss'), $times[$_].Result) })
Add-Evidence observe 'Steps' table (New-Table @('Step', 'Started', 'Result') $rows)
Add-Evidence observe 'CoolScan log' lines (Get-LogExcerpt $run)
$doneN = @($times.Values | Where-Object { $_.Result -eq 'done' }).Count
$goOk = $doneN -eq 2 -and $code -eq 0
Complete-Step observe ($(if ($goOk) { 'passed' } else { 'failed' })) "$doneN of 2 steps finished; exit $code."

Start-Step verdict
if ($waitOk -and $goOk) { Set-Verdict passed 'CoolScan held the next step while the drive sat at 85 C and ran both steps once it cooled to 60 C.'; Complete-Step verdict passed }
else { Set-Verdict failed ($(if (-not $waitOk) { 'CoolScan started a step while inside the cool-down margin.' } else { 'CoolScan did not carry on after cooling.' })); Complete-Step verdict failed }
