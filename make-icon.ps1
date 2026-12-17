# Generates src\CoolScan.ico (16/24/32/48/64/128/256 px, PNG-compressed frames).
# Design: cool-blue rounded tile, white magnifying glass (scan) with a thermometer inside it (heat guard).
Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'
$out = Join-Path $PSScriptRoot 'src\CoolScan.ico'

function New-Frame([int]$s) {
  $bmp = New-Object System.Drawing.Bitmap $s, $s, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'; $g.Clear([System.Drawing.Color]::Transparent)
  $u = $s / 256.0

  # tile
  $r = 52 * $u; $d = 2 * $r; $m = 6 * $u; $w = $s - 2 * $m
  $path = New-Object System.Drawing.Drawing2D.GraphicsPath
  $path.AddArc($m, $m, $d, $d, 180, 90); $path.AddArc($m + $w - $d, $m, $d, $d, 270, 90)
  $path.AddArc($m + $w - $d, $m + $w - $d, $d, $d, 0, 90); $path.AddArc($m, $m + $w - $d, $d, $d, 90, 90)
  $path.CloseFigure()
  $rect = New-Object System.Drawing.RectangleF 0, 0, $s, $s
  $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush $rect, ([System.Drawing.Color]::FromArgb(255, 34, 197, 230)), ([System.Drawing.Color]::FromArgb(255, 20, 70, 170)), 60
  $g.FillPath($grad, $path)

  # magnifier ring + handle
  $white = [System.Drawing.Color]::White
  $pen = New-Object System.Drawing.Pen $white, (20 * $u)
  $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
  $g.DrawEllipse($pen, 46 * $u, 40 * $u, 120 * $u, 120 * $u)
  $g.DrawLine($pen, 152 * $u, 146 * $u, 205 * $u, 199 * $u)

  # thermometer inside the lens
  $tube = New-Object System.Drawing.Pen $white, (16 * $u)
  $tube.StartCap = 'Round'; $tube.EndCap = 'Round'
  $g.DrawLine($tube, 106 * $u, 72 * $u, 106 * $u, 112 * $u)
  $g.FillEllipse((New-Object System.Drawing.SolidBrush $white), 90 * $u, 100 * $u, 32 * $u, 32 * $u)
  $g.Dispose(); return $bmp
}

$sizes = 16, 24, 32, 48, 64, 128, 256
$pngs = foreach ($s in $sizes) {
  $b = New-Frame $s; $ms = New-Object System.IO.MemoryStream
  $b.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png); $b.Dispose(); ,$ms.ToArray()
}

$fs = [System.IO.File]::Create($out); $bw = New-Object System.IO.BinaryWriter $fs
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
  $s = $sizes[$i]; $wh = if ($s -ge 256) { 0 } else { $s }
  $bw.Write([byte]$wh); $bw.Write([byte]$wh); $bw.Write([byte]0); $bw.Write([byte]0)
  $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$pngs[$i].Length); $bw.Write([uint32]$offset)
  $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $bw.Write($p) }
$bw.Close(); $fs.Close()
Write-Host "Wrote $out"
