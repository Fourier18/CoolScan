# Asks the shell for the CoolScan icon at the sizes Start/Search use, via IShellItemImageFactory. Writes PNGs + a report next to this script.
$out = Join-Path $PSScriptRoot 'probe'
New-Item -ItemType Directory -Force $out | Out-Null
$rep = New-Object System.Collections.ArrayList
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices; using System.Drawing;
public static class ShImg {
  [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr phbm); }
  [StructLayout(LayoutKind.Sequential)] struct SIZE { public int cx, cy; public SIZE(int x,int y){cx=x;cy=y;} }
  [DllImport("shell32.dll", CharSet=CharSet.Unicode)] static extern int SHCreateItemFromParsingName(string path, IntPtr pbc, ref Guid riid, out IShellItemImageFactory ppv);
  [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);
  public static string Get(string path, int sz, string png, int flags) {
    Guid g = new Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"); IShellItemImageFactory f;
    int hr = SHCreateItemFromParsingName(path, IntPtr.Zero, ref g, out f); if (hr != 0) return "create hr=0x" + hr.ToString("x");
    IntPtr bm; hr = f.GetImage(new SIZE(sz, sz), flags, out bm); if (hr != 0) return "getimage hr=0x" + hr.ToString("x");
    Bitmap b = Image.FromHbitmap(bm); b.Save(png); DeleteObject(bm); return "ok " + b.Width + "x" + b.Height;
  }
}
"@ -ReferencedAssemblies System.Drawing

$exe = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\CoolScan.exe'
$oll = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama app.exe'
$rep.Clear()
foreach ($t in @(@('coolscan',$exe),@('ollama',$oll))) { foreach ($s in 24,36,48,72,88,96,128,192,256) { foreach ($fl in 0x4,0x0) {
  $r = [ShImg]::Get(('shell:AppsFolder\' + $t[1]), $s, (Join-Path $out ("$($t[0])-$s-$fl.png")), $fl)
  $rep.Add("$($t[0]) appsfolder size=$s flags=$fl : $r") | Out-Null } } }
$rep | Set-Content (Join-Path $out 'probe3.txt') -Encoding UTF8
