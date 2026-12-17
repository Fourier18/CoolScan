# Runs one test case in its own process. Generic: the pack supplies an optional helpers.ps1 and one script per case.
param([Parameter(Mandatory)][string]$PackDir, [Parameter(Mandatory)][string]$CaseId, [Parameter(Mandatory)][string]$RunDir)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'bench.psm1') -Force -DisableNameChecking
$pack = Get-Content (Join-Path $PackDir 'pack.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$case = $null; foreach ($g in $pack.groups) { foreach ($c in $g.cases) { if ($c.id -eq $CaseId) { $case = $c } } }
if (-not $case) { throw "case $CaseId not in pack" }

Initialize-Bench -RunDir $RunDir -Pack $pack -Case $case
Write-BenchLog ("Run " + (Split-Path $RunDir -Leaf) + ": " + $case.id + " " + $case.title)
$final = 'finished'
try {
  $helpers = Join-Path $PackDir 'helpers.ps1'
  if (Test-Path $helpers) { . $helpers }
  . (Join-Path $PackDir ("cases\" + $case.id + ".ps1"))
}
catch {
  if ("$($_.Exception.Message)" -eq 'BENCH_CANCELLED') { $final = 'cancelled'; Write-BenchLog 'Cancelled.' }
  else {
    $final = 'error'
    Write-BenchLog ("ERROR: " + $_.Exception.Message)
    Write-BenchLog ($_.ScriptStackTrace)
    Set-Verdict error ("The test itself failed before reaching a verdict: " + $_.Exception.Message)
  }
}
finally {
  try { Stop-Sim } catch { }
  Close-Bench $final
}
