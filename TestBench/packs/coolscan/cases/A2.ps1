# A2 - Execution trail: CoolScan's log for the latest pass, witnessed by Defender's own events. Read-only.
Start-Step pass
if (-not (Test-Path $CoolScanLog)) { throw "CoolScan's log not found at $CoolScanLog" }
$lines = Get-Content $CoolScanLog
$startIdx = -1
for ($i = $lines.Count - 1; $i -ge 0; $i--) { if ($lines[$i] -match 'Started a new full pass') { $startIdx = $i; break } }
if ($startIdx -lt 0) { Complete-Step pass inconclusive 'No full pass found in the log yet.'; Set-Verdict inconclusive 'CoolScan has not started a full pass, so there is nothing to check yet.'; return }
function T($l) { [datetime]::ParseExact($l.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', $null) }
$passStart = T $lines[$startIdx]
$steps = [ordered]@{}
for ($i = $startIdx; $i -lt $lines.Count; $i++) {
  $l = $lines[$i]; if ($l.Length -lt 21) { continue }
  $m = $l.Substring(20)
  if ($m -match '^START (.+)$') { $steps[$matches[1]] = [ordered]@{ Start = T $l; Done = $null; Code = $null; Stopped = $false } }
  elseif ($m -match '^DONE  (.+) \(MpCmdRun exit (-?\d+)') { if ($steps.Contains($matches[1])) { $steps[$matches[1]].Done = T $l; $steps[$matches[1]].Code = [int]$matches[2] } }
  elseif ($m -match '^STOPPED during (.+)$') { if ($steps.Contains($matches[1])) { $steps[$matches[1]].Stopped = $true } }
}
$doneN = @($steps.Values | Where-Object { $_.Done }).Count
Add-Evidence pass 'Pass in the log' kv ([ordered]@{ 'Pass started' = $passStart.ToString('yyyy-MM-dd HH:mm:ss'); 'Steps started' = $steps.Count; 'Steps finished' = $doneN; 'Running now' = @($steps.Values | Where-Object { -not $_.Done -and -not $_.Stopped }).Count })
Complete-Step pass passed ("Pass from " + $passStart.ToString('MMM d HH:mm') + ": $doneN steps finished so far.")

Start-Step events
$ev = @(Get-DefenderEvents -Since $passStart.AddMinutes(-1) -Ids 1000, 1001, 1002)
$byScan = @{}
foreach ($e in $ev) { if (-not $byScan.ContainsKey($e.ScanId)) { $byScan[$e.ScanId] = @{ Start = $null; End = $null } }; if ($e.Id -eq 1000) { $byScan[$e.ScanId].Start = $e } else { $byScan[$e.ScanId].End = $e } }
$starts = @($ev | Where-Object { $_.Id -eq 1000 })
Add-Evidence events "Defender's record since the pass began" kv ([ordered]@{ 'Scans started (1000)' = $starts.Count; 'Finished (1001)' = @($ev | Where-Object { $_.Id -eq 1001 }).Count; 'Stopped early (1002)' = @($ev | Where-Object { $_.Id -eq 1002 }).Count })
Complete-Step events passed ("$($starts.Count) scan starts in Defender's log.")

Start-Step join
$plan = Get-CoolScanPlan
$planKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
foreach ($s in $plan.Stages) { [void]$planKeys.Add($(if ($s.Key -eq '[quick scan]') { 'Quick scan (processes, memory, startup, registry)' } else { $s.Key })) }
$confirmed = 0; $problems = @(); $notInPlan = @(); $used = @{}
foreach ($k in $steps.Keys) {
  $st = $steps[$k]; if (-not $st.Done) { continue }
  if (-not $planKeys.Contains($k)) { $notInPlan += $k }
  $isQuick = $k -like 'Quick scan*'
  $cand = $starts | Where-Object { -not $used.ContainsKey($_.ScanId) -and $_.Time -ge $st.Start.AddSeconds(-5) -and $_.Time -le $st.Done.AddSeconds(5) -and ($(if ($isQuick) { $_.Params -eq 'Quick Scan' } else { $_.Resources -contains $k })) } | Select-Object -First 1
  if (-not $cand) { $problems += , @($k, 'no start event from Defender'); continue }
  $used[$cand.ScanId] = 1
  $end = $byScan[$cand.ScanId].End
  if (-not $end) { $problems += , @($k, 'started, but no finish event') }
  elseif ($end.Id -eq 1002) { $problems += , @($k, 'Defender says stopped early: ' + $end.StopReason) }
  else { $confirmed++ }
}
$progress = '{0} of {1} planned steps' -f @($steps.Keys | Where-Object { $steps[$_].Done -and $planKeys.Contains($_) }).Count, $planKeys.Count
Add-Evidence join 'Join' kv ([ordered]@{ 'Finished steps confirmed by Defender' = "$confirmed of $doneN"; 'Problems' = $problems.Count; 'Progress through the full plan' = $progress })
if ($problems.Count) { Add-Evidence join 'Steps Defender does not confirm' table (New-Table @('Step', 'What Defender recorded') $problems) }
if ($notInPlan.Count) { Add-Evidence join 'Finished steps that are not in the current plan (the disk changed since the pass began)' lines $notInPlan }
$probKeys = @{}; foreach ($pr in $problems) { $probKeys[$pr[0]] = 1 }
$recent = @($steps.Keys | Where-Object { $steps[$_].Done } | Select-Object -Last 12 | ForEach-Object { , @($_, $steps[$_].Done.ToString('HH:mm:ss'), $(if ($probKeys.ContainsKey($_)) { 'not confirmed' } else { 'confirmed' })) })
Add-Evidence join 'Most recent steps' table (New-Table @('Step', 'Finished', 'Defender') $recent)
Complete-Step join ($(if ($problems.Count -eq 0) { 'passed' } else { 'failed' })) "$confirmed of $doneN finished steps confirmed; $progress."

Start-Step verdict
if ($doneN -eq 0) { Set-Verdict inconclusive 'No step has finished yet in this pass.' ; Complete-Step verdict inconclusive; return }
if ($problems.Count -eq 0) { Set-Verdict passed ("Defender's own log confirms every one of the $doneN steps CoolScan finished in this pass ($progress so far).") ; Complete-Step verdict passed }
else { Set-Verdict failed ("$($problems.Count) of $doneN finished steps are not confirmed by Defender's log. See which in the evidence.") ; Complete-Step verdict failed }
