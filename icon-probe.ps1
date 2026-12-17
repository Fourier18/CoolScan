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
$lnk = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\CoolScan.lnk'
$exe = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\CoolScan.exe'
foreach ($t in @(@('lnk',$lnk),@('exe',$exe))) { foreach ($s in 16,32,48,256) {
  # flags: 0x4 = ICONONLY
  $rep.Add("$($t[0]) $s : " + [ShImg]::Get($t[1], $s, (Join-Path $out "$($t[0])-$s.png"), 0x4)) | Out-Null } }
$rep | Set-Content (Join-Path $out 'probe.txt') -Encoding UTF8
# controls + alternate flags
foreach ($p in 'C:\Windows\System32\notepad.exe', 'C:\Windows\System32\calc.exe') { $rep.Add("control $p 48 : " + [ShImg]::Get($p, 48, (Join-Path $out 'control.png'), 0x4)) | Out-Null }
foreach ($f in 0x0, 0x4, 0x20) { $rep.Add("exe 48 flags=$f : " + [ShImg]::Get($exe, 48, (Join-Path $out "exe-f$f.png"), $f)) | Out-Null }
$rep | Set-Content (Join-Path $out 'probe.txt') -Encoding UTF8
# the Start menu enumerates the AppsFolder namespace; ask it for the same entry
$apps = 'shell:AppsFolder\' + $exe
$rep.Add("appsfolder 48 : " + [ShImg]::Get($apps, 48, (Join-Path $out 'appsfolder-48.png'), 0x4)) | Out-Null
$rep.Add("appsfolder 256 : " + [ShImg]::Get($apps, 256, (Join-Path $out 'appsfolder-256.png'), 0x4)) | Out-Null
$rep | Set-Content (Join-Path $out 'probe.txt') -Encoding UTF8
