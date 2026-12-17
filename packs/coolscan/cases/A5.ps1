# A5 - Known differences from a Full scan, checked against Windows' own records. Read-only.
Start-Step status
$st = Get-MpComputerStatus; $pf = Get-MpPreference
Add-Evidence status "Defender's scan record" kv ([ordered]@{ 'Last full scan finished' = $st.FullScanEndTime; 'Days since full scan' = $st.FullScanAge; 'Last quick scan finished' = $st.QuickScanEndTime })
Complete-Step status passed ("Windows' last full scan: " + $(if ($st.FullScanEndTime) { $st.FullScanEndTime.ToString('yyyy-MM-dd') } else { 'never' }) + '.')

Start-Step pass
$passStart = $null
if (Test-Path $CoolScanLog) {
  $l = Get-Content $CoolScanLog | Where-Object { $_ -match 'Started a new full pass' } | Select-Object -Last 1
  if ($l) { $passStart = [datetime]::ParseExact($l.Substring(0, 19), 'yyyy-MM-dd HH:mm:ss', $null) }
}
Complete-Step pass ($(if ($passStart) { 'passed' } else { 'inconclusive' })) ($(if ($passStart) { 'Current or last pass began ' + $passStart.ToString('yyyy-MM-dd HH:mm') + '.' } else { 'No CoolScan pass in the log.' }))

Start-Step diff
$rows = @(); $bad = 0
function Row($what, $expect, $actual, $ok) { $script:rows += , @($what, $expect, $actual, $(if ($ok) { 'as expected' } else { 'UNEXPECTED' })); if (-not $ok) { $script:bad++ } }
if ($passStart) {
  $fullBefore = (-not $st.FullScanEndTime) -or ($st.FullScanEndTime -lt $passStart)
  Row "Windows' 'last full scan' date" 'does not move: CoolScan runs custom scans' ($(if ($st.FullScanEndTime) { $st.FullScanEndTime.ToString('yyyy-MM-dd') } else { 'never' })) $fullBefore
  $ev = @(Get-DefenderEvents -Since $passStart -Ids 1000)
  $custom = @($ev | Where-Object { $_.Params -eq 'Custom Scan' }).Count; $quick = @($ev | Where-Object { $_.Params -eq 'Quick Scan' }).Count; $fullN = @($ev | Where-Object { $_.Params -eq 'Full Scan' }).Count
  Row 'Scan type in Defender events' 'Custom Scan per step, one Quick Scan first' "$custom custom, $quick quick, $fullN full" ($custom -gt 0)
}
$ex = @(); foreach ($x in @($pf.ExclusionPath) + @($pf.ExclusionExtension) + @($pf.ExclusionProcess)) { if ($x) { $ex += [string]$x } }
$exPaths = @(foreach ($x in @($pf.ExclusionPath)) { if ($x) { [string]$x } })
$dead = @($exPaths | Where-Object { -not (Test-Path -LiteralPath $_) })
Row 'Defender exclusions' 'honoured by both, so both skip the same things' ("$($ex.Count) " + $(if ($ex.Count -eq 1) { 'exclusion' } else { 'exclusions' })) $true
Row 'Archives (zip etc.)' 'scanned by both' ($(if ($pf.DisableArchiveScanning) { 'off' } else { 'on' })) (-not $pf.DisableArchiveScanning)
Row 'Removable drives' 'Full scan skips them when this is off; CoolScan scans fixed drives only' ($(if ($pf.DisableRemovableDriveScanning) { 'off (same as CoolScan)' } else { 'ON: Full scan includes them, CoolScan does not' })) ([bool]$pf.DisableRemovableDriveScanning)
Row 'Mapped network drives' 'Full scan skips them when this is off; CoolScan never scans them' ($(if ($pf.DisableScanningMappedNetworkDrivesForFullScan) { 'off (same as CoolScan)' } else { 'ON: Full scan includes them, CoolScan does not' })) ([bool]$pf.DisableScanningMappedNetworkDrivesForFullScan)
Add-Evidence diff 'Each expected difference' table (New-Table @('What', 'Expected', 'On this PC', 'Result') $rows)
if ($ex.Count) { Add-Evidence diff 'Exclusions (honoured by both scans)' lines ($ex | ForEach-Object { if ($dead -contains $_) { $_ + '   <- no such path: this exclusion excludes nothing' } else { $_ } }) }
if ($dead.Count) { Add-Evidence diff 'Note: exclusions that point at nothing' text ("$($dead.Count) exclusion path(s) do not exist on this PC, often two paths pasted into one entry. They do not change what either scan covers, but whatever they were meant to exclude is being scanned. Fix them in: " + (@('Windows Security', 'Virus & threat protection', 'Manage settings', 'Exclusions') -join (' ' + [char]0x2192 + ' ')) + '.') }
Complete-Step diff ($(if ($bad -eq 0) { 'passed' } else { 'failed' })) ($(if ($bad -eq 0) { 'Every difference is the expected one.' } else { "$bad unexpected." }))

Start-Step verdict
if ($bad -eq 0) { Set-Verdict passed "CoolScan differs from a Full scan only in the expected ways: Windows does not record it as a Full scan, and it covers fixed drives only, which matches this PC's Full scan settings."; Complete-Step verdict passed }
else { Set-Verdict failed "$bad difference(s) are not the expected ones. See the table."; Complete-Step verdict failed }
