# A4 - Head to head: CoolScan and Defender's own Full scan over the same plants, with a heat watch on the Full scan.
$plants = Get-PlantSet
$heatStop = $false
try {
  Start-Step plant
  Remove-Plants; $t1 = Get-Date; New-Plants $plants; Wait-Bench 6
  $alive1 = @($plants | Where-Object { Test-PlantExists $_ })
  Complete-Step plant passed "$($alive1.Count) of $($plants.Count) plants in place."

  Start-Step cool
  $run = Start-CoolScanRun -Tag 'coolscan' -Only @($alive1 | ForEach-Object { $_.Path })
  $code = Wait-RunExit $run 1800
  Wait-Bench 5
  $detC = Get-PlantDetections $plants $t1
  $foundC = @($plants | Where-Object { $detC[$_.Id].Count -gt 0 } | ForEach-Object { $_.Id })
  Complete-Step cool info ("CoolScan: exit $code, found $($foundC.Count) of $($alive1.Count).")

  Start-Step replant
  Remove-Plants; Wait-Bench 2; $t2 = Get-Date; New-Plants $plants; Wait-Bench 6
  $alive2 = @($plants | Where-Object { Test-PlantExists $_ })
  Complete-Step replant passed "$($alive2.Count) plants back in place."

  Start-Step full 'Defender Full scan running; the heat watch is on.'
  foreach ($n in 'CPU (101 C)', 'Other sensors (90 C)') { }
  Add-Series 'Hottest CPU' 101 'real HWiNFO feed'; Add-Series 'Hottest other sensor' 90 'real HWiNFO feed'
  if (-not (Read-Feed).Ok) { Start-HwinfoTask; [void](Wait-Feed 'Global\HWiNFO_SENS_SM2' 45) }
  if (-not (Read-Feed).Ok) { Complete-Step full failed 'No HWiNFO feed: the Full scan will not run without a heat watch.'; Set-Verdict inconclusive 'The real temperature feed was not available, so the Full scan was not started.'; return }
  $mp = Get-MpCmdRunPath
  $fp = Start-Process $mp -ArgumentList '-Scan -ScanType 2' -PassThru -WindowStyle Hidden
  $streak = 0; $peakCpu = 0; $peakOther = 0
  while (-not $fp.HasExited) {
    Wait-Bench 5
    $f = Read-Feed
    if ($f.Ok) {
      $cpu = 0; $oth = 0; $over = $false
      foreach ($k in $f.Temps.Keys) { $v = $f.Temps[$k]; if (Test-IsCpuLabel $k) { if ($v -gt $cpu) { $cpu = $v }; if ($v -ge 101) { $over = $true } } else { if ($v -gt $oth) { $oth = $v }; if ($v -ge 90) { $over = $true } } }
      Add-SeriesPoint 'Hottest CPU' $cpu; Add-SeriesPoint 'Hottest other sensor' $oth
      if ($cpu -gt $peakCpu) { $peakCpu = $cpu }; if ($oth -gt $peakOther) { $peakOther = $oth }
      if ($over) { $streak++ } else { $streak = 0 }
      if ($streak -ge 2) { $heatStop = $true; Write-BenchLog "heat limit held for two readings: cancelling the Full scan"; Start-Process $mp -ArgumentList '-Cancel' -WindowStyle Hidden -Wait; break }
    }
    Set-StepSummary full ("Full scan running. Hottest CPU {0:N0} C, other {1:N0} C." -f $peakCpu, $peakOther)
  }
  $fp.WaitForExit(60000) | Out-Null
  Wait-Bench 5
  $detF = Get-PlantDetections $plants $t2
  $foundF = @($plants | Where-Object { $detF[$_.Id].Count -gt 0 } | ForEach-Object { $_.Id })
  Add-Evidence full 'Full scan' kv ([ordered]@{ 'Exit code' = $fp.ExitCode; 'Stopped by heat watch' = $heatStop; 'Peak CPU' = "$peakCpu C"; 'Peak other sensor' = "$peakOther C"; 'Plants found' = $foundF.Count })
  Complete-Step full ($(if ($heatStop) { 'inconclusive' } else { 'info' })) ($(if ($heatStop) { 'Cancelled by the heat watch.' } else { "Full scan finished; found $($foundF.Count) plants." }))

  Start-Step compare
  $rows = foreach ($p in $plants) { , @($p.Label, $(if ($foundC -contains $p.Id) { 'found' } else { 'missed' }), $(if ($foundF -contains $p.Id) { 'found' } else { 'missed' })) }
  Add-Evidence compare 'Who found what' table (New-Table @('Where', 'CoolScan', 'Full scan') $rows)
  $diff = @($plants | Where-Object { ($foundC -contains $_.Id) -ne ($foundF -contains $_.Id) })
  Complete-Step compare ($(if ($diff.Count -eq 0) { 'passed' } else { 'failed' })) ($(if ($diff.Count -eq 0) { 'Identical results.' } else { "$($diff.Count) plants found by one scan but not the other." }))
}
finally {
  Start-Step clean; Remove-Plants
  Complete-Step clean passed 'Test files removed.'
}
Start-Step verdict
if ($heatStop) { Set-Verdict inconclusive 'The heat watch stopped the Full scan before it finished, which is the reason CoolScan exists. Compare the plants it reached in the evidence.'; Complete-Step verdict inconclusive }
elseif ($diff.Count -eq 0) { Set-Verdict passed "CoolScan and Defender's Full scan found exactly the same plants ($($foundC.Count) of $($plants.Count))."; Complete-Step verdict passed }
else { Set-Verdict failed ("The two scans disagree on: " + (($diff | ForEach-Object { $_.Label }) -join ', ')); Complete-Step verdict failed }
