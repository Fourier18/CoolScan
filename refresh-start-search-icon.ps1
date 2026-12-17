# Deletes Start search's own cached icon for CoolScan (Microsoft.Windows.Search\LocalState\AppIconCache\<dpi>\C__..._CoolScan_exe).
# That cache is separate from the Explorer icon cache and is only written once per app; a first install without an icon freezes the generic one.
$log = Join-Path $PSScriptRoot 'refresh-start-search-result.txt'
$out = New-Object System.Collections.ArrayList
try {
  Stop-Process -Name SearchApp -Force -ErrorAction SilentlyContinue
  Start-Sleep 2
  $root = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.Windows.Search_cw5n1h2txyewy\LocalState\AppIconCache'
  Get-ChildItem $root -Recurse -File -Force -ErrorAction SilentlyContinue | ? { $_.Name -like '*CoolScan*' } | % {
    $p = $_.FullName
    try { Remove-Item $p -Force -ErrorAction Stop; [void]$out.Add("deleted $p") } catch { [void]$out.Add("FAILED $p : $($_.Exception.Message)") }
  }
  if ($out.Count -eq 0) { [void]$out.Add('no CoolScan entries found') }
} catch { [void]$out.Add("ERROR: $($_.Exception.Message)") }
$out | Set-Content $log -Encoding UTF8
