# Sensor simulator: publishes fake temperatures in HWiNFO's shared-memory layout under its OWN name,
# so heat tests never touch the real HWiNFO. Reads the wanted temperatures from a small JSON control file.
# Layout used (same offsets CoolScan reads): signature @0, poll time @12, reading section offset/size/count @32/36/40;
# each reading: type @+0 (1 = temperature), label @+140 (128 bytes), value (double) @+284; element size 316.
param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Control)

$mmf = [IO.MemoryMappedFiles.MemoryMappedFile]::CreateNew($Name, 1MB)
$v = $mmf.CreateViewAccessor()
$readOff = [uint32]4096; $el = [uint32]316
$v.Write([long]0, [uint32]0x53695748); $v.Write([long]4, [uint32]2); $v.Write([long]8, [uint32]0)
$v.Write([long]20, [uint32]1024); $v.Write([long]24, [uint32]0); $v.Write([long]28, [uint32]0)
$v.Write([long]32, $readOff); $v.Write([long]36, $el); $v.Write([long]40, [uint32]0)
$enc = [Text.Encoding]::Default
try {
  while ($true) {
    if (-not (Test-Path $Control)) { break }
    $c = $null
    try { $c = Get-Content $Control -Raw -ErrorAction Stop | ConvertFrom-Json } catch { Start-Sleep -Milliseconds 200; continue }
    if ($c.stop) { break }
    $i = 0
    foreach ($p in $c.temps.PSObject.Properties) {
      $b = [long]$readOff + [long]$i * $el
      $v.Write($b, [uint32]1); $v.Write($b + 4, [uint32]0); $v.Write($b + 8, [uint32]$i)
      $buf = New-Object byte[] 128; $lb = $enc.GetBytes([string]$p.Name); [Array]::Copy($lb, $buf, [Math]::Min(127, $lb.Length))
      $v.WriteArray($b + 12, $buf, 0, 128); $v.WriteArray($b + 140, $buf, 0, 128)
      $unit = New-Object byte[] 16; $u = $enc.GetBytes('C'); [Array]::Copy($u, $unit, 1); $v.WriteArray($b + 268, $unit, 0, 16)
      $v.Write($b + 284, [double]$p.Value)
      $i++
    }
    $v.Write([long]40, [uint32]$i)
    $v.Write([long]12, [long][DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
    Start-Sleep -Milliseconds 500
  }
} finally { $v.Dispose(); $mmf.Dispose() }
