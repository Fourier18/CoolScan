# A3 - Planted test files. Plants ten zips holding the standard harmless antivirus test file, runs CoolScan over them.
$plants = Get-PlantSet
try {
  Start-Step pre
  $st = Get-MpComputerStatus; $pf = Get-MpPreference
  $ready = [ordered]@{ 'Antivirus engine' = $st.AntivirusEnabled; 'Real-time protection' = $st.RealTimeProtectionEnabled; 'Archive scanning' = (-not $pf.DisableArchiveScanning); 'Signatures updated' = $st.AntivirusSignatureLastUpdated }
  Add-Evidence pre 'Defender' kv $ready
  if (-not ($st.AntivirusEnabled -and -not $pf.DisableArchiveScanning)) { Complete-Step pre failed 'Defender is not ready (see evidence).'; Set-Verdict inconclusive 'Defender is not in a state where this test means anything.'; return }
  Complete-Step pre passed 'Defender is on and scans archives.'

  Start-Step plant
  Remove-Plants
  $plantTime = Get-Date
  New-Plants $plants
  Wait-Bench 6
  $alive = @(); $rows = @()
  foreach ($p in $plants) {
    $ok = Test-PlantExists $p
    if ($ok) { $alive += $p }
    $rows += , @($p.Label, $p.Path, $(if ($ok) { 'in place' } else { 'removed at once by real-time protection' }))
  }
  Add-Evidence plant 'Plants' table (New-Table @('Where', 'Path', 'After 6 s') $rows)
  if ($alive.Count -eq 0) { Complete-Step plant inconclusive 'Real-time protection removed every plant as it was written.'; Set-Verdict inconclusive 'Real-time protection removed the test files before any scan could run, so this cannot test CoolScan. That is Defender working, not a CoolScan result.'; return }
  Complete-Step plant ($(if ($alive.Count -eq $plants.Count) { 'passed' } else { 'info' })) ("$($alive.Count) of $($plants.Count) plants in place.")

  Start-Step run
  $run = Start-CoolScanRun -Tag 'run' -Only @($alive | ForEach-Object { $_.Path })
  $code = Wait-RunExit $run 1800
  $runLog = Get-RunLog $run
  Add-Evidence run 'CoolScan test run' kv ([ordered]@{ 'Exit code' = "$code ($($ExitMeaning[$code]))"; 'Steps run' = @($runLog | Where-Object { $_ -match ' START ' }).Count; 'Report verdict' = (Get-ReportVerdict $run.Report) })
  Add-Evidence run 'CoolScan log' lines ($runLog | Where-Object { $_ -match 'START|DONE|STOPPED|DETECTION|chain|steps to run|link' })
  Complete-Step run ($(if ($code -eq 2) { 'passed' } else { 'info' })) ("CoolScan finished: " + $ExitMeaning[$code] + '.')

  Start-Step detect
  Wait-Bench 5
  $det = Get-PlantDetections $plants $plantTime
  $rows = @(); $found = 0; $missed = @()
  foreach ($p in $plants) {
    $d = $det[$p.Id]; $was = $alive -contains $p
    if ($d.Count -gt 0) { $found++ }
    elseif ($was) { $missed += $p.Label }
    $rows += , @($p.Label, $d.Count, $(if ($d.Threat) { $d.Threat } else { '-' }), $(if ($d.Action) { $d.Action } else { '-' }), $(if (-not $was) { 'removed on write' } elseif ($d.Count -gt 0) { 'found' } else { 'MISSED' }))
  }
  Add-Evidence detect 'Detections per plant (events 1116 / 1117)' table (New-Table @('Where', 'Detections', 'Threat', 'Action', 'Result') $rows)
  $j = $det['junction']
  $jOk = ($j.Count -eq 1)
  Complete-Step detect ($(if ($missed.Count -eq 0) { 'passed' } else { 'failed' })) ("$found of $($plants.Count) plants detected." + $(if ($missed) { ' Missed: ' + ($missed -join ', ') } else { '' }))
}
finally {
  Start-Step clean
  Remove-Plants
  $left = @($plants | Where-Object { Test-PlantExists $_ })
  Complete-Step clean ($(if ($left.Count -eq 0) { 'passed' } else { 'failed' })) ($(if ($left.Count -eq 0) { 'All test files and folders removed.' } else { "$($left.Count) plants could not be removed: " + (($left | ForEach-Object { $_.Path }) -join '; ') }))
}

Start-Step verdict
if ($missed.Count -eq 0 -and $jOk) { Set-Verdict passed "CoolScan found every test file it was given, including the zip inside a zip, the hidden system folder, the Unicode and over-260-character paths, and the junction target exactly once."; Complete-Step verdict passed }
elseif ($missed.Count -eq 0) { Set-Verdict failed ("Every plant was found, but the junction target was detected " + $j.Count + " times instead of once."); Complete-Step verdict failed }
else { Set-Verdict failed ("CoolScan missed: " + ($missed -join ', ') + '. Those are coverage gaps.'); Complete-Step verdict failed }
