# Generates src\TestBench.ico (16-256 px, PNG frames). Same mark as ui\icon.svg:
# deep indigo tile, a vertical trajectory with three stations, the last one a green check.
Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'
$out = Join-Path $PSScriptRoot 'src\TestBench.ico'
function C($hex) { return [System.Drawing.ColorTranslator]::FromHtml($hex) }

function New-Frame([int]$s) {
  $bmp = New-Object System.Drawing.Bitmap $s, $s, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.SmoothingMode = 'AntiAlias'; $g.Clear([System.Drawing.Color]::Transparent)
  $u = $s / 32.0
  $r = 7 * $u; $d = 2 * $r; $w = $s
  $p = New-Object System.Drawing.Drawing2D.GraphicsPath
  $p.AddArc(0, 0, $d, $d, 180, 90); $p.AddArc($w - $d, 0, $d, $d, 270, 90); $p.AddArc($w - $d, $w - $d, $d, $d, 0, 90); $p.AddArc(0, $w - $d, $d, $d, 90, 90); $p.CloseFigure()
  $g.FillPath((New-Object System.Drawing.SolidBrush (C '#2A2F8F')), $p)
  $rail = New-Object System.Drawing.Pen (C '#8C93F2'), (3 * $u); $rail.StartCap = 'Round'; $rail.EndCap = 'Round'
  $g.DrawLine($rail, 9 * $u, 7 * $u, 9 * $u, 25 * $u)
  $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
  $g.FillEllipse($white, (9 - 2.6) * $u, (8 - 2.6) * $u, 5.2 * $u, 5.2 * $u)
  $g.FillEllipse($white, (9 - 2.6) * $u, (16 - 2.6) * $u, 5.2 * $u, 5.2 * $u)
  $g.FillEllipse((New-Object System.Drawing.SolidBrush (C '#3FC48A')), (9 - 3.2) * $u, (24 - 3.2) * $u, 6.4 * $u, 6.4 * $u)
  $bar = New-Object System.Drawing.Pen (C '#C9CCF7'), (2.2 * $u); $bar.StartCap = 'Round'; $bar.EndCap = 'Round'
  $g.DrawLine($bar, 15 * $u, 16 * $u, 19 * $u, 16 * $u); $g.DrawLine($bar, 15 * $u, 8 * $u, 24 * $u, 8 * $u)
  $chk = New-Object System.Drawing.Pen (C '#3FC48A'), (2.6 * $u); $chk.StartCap = 'Round'; $chk.EndCap = 'Round'; $chk.LineJoin = 'Round'
  $g.DrawLines($chk, [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF (15.5 * $u), (24.2 * $u)), (New-Object System.Drawing.PointF (18.1 * $u), (26.6 * $u)), (New-Object System.Drawing.PointF (23.5 * $u), (20.8 * $u))))
  $g.Dispose(); return $bmp
}
$sizes = 16, 24, 32, 48, 64, 128, 256
$pngs = foreach ($s in $sizes) { $b = New-Frame $s; $ms = New-Object System.IO.MemoryStream; $b.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png); $b.Dispose(); , $ms.ToArray() }
[void](New-Item -ItemType Directory -Force (Split-Path $out))
$fs = [System.IO.File]::Create($out); $bw = New-Object System.IO.BinaryWriter $fs
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
  $s = $sizes[$i]; $wh = if ($s -ge 256) { 0 } else { $s }
  $bw.Write([byte]$wh); $bw.Write([byte]$wh); $bw.Write([byte]0); $bw.Write([byte]0)
  $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$pngs[$i].Length); $bw.Write([uint32]$offset); $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $bw.Write($p) }
$bw.Close(); $fs.Close()
Write-Host "Wrote $out"
