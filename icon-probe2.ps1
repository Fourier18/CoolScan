Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class PI {
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern uint PrivateExtractIcons(string f, int idx, int cx, int cy, IntPtr[] h, uint[] ids, uint n, uint fl);
  [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr LoadLibraryEx(string f, IntPtr h, uint fl);
  public delegate bool EnumNameProc(IntPtr m, IntPtr type, IntPtr name, IntPtr p);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern bool EnumResourceNames(IntPtr m, IntPtr type, EnumNameProc cb, IntPtr p);
}
"@
$exe = Join-Path $env:LOCALAPPDATA 'Programs\CoolScan\CoolScan.exe'
foreach ($f in @($exe, 'C:\Windows\System32\notepad.exe')) {
  foreach ($s in 16,32,48,64,96,128,256) {
    $h = New-Object IntPtr[] 1; $ids = New-Object uint32[] 1
    $n = [PI]::PrivateExtractIcons($f, 0, $s, $s, $h, $ids, 1, 0)
    "$([IO.Path]::GetFileName($f)) $s : count=$n"
    if ($h[0] -ne [IntPtr]::Zero) { [void][PI]::DestroyIcon($h[0]) }
  }
}
# list resource groups in the exe
$m = [PI]::LoadLibraryEx($exe, [IntPtr]::Zero, 0x2)
$names = New-Object System.Collections.ArrayList
[void][PI]::EnumResourceNames($m, [IntPtr]14, { param($a,$b,$c,$d) [void]$names.Add($c.ToInt64()); $true }, [IntPtr]::Zero)
"RT_GROUP_ICON names: $($names -join ',')"
$names2 = New-Object System.Collections.ArrayList
[void][PI]::EnumResourceNames($m, [IntPtr]3, { param($a,$b,$c,$d) [void]$names2.Add($c.ToInt64()); $true }, [IntPtr]::Zero)
"RT_ICON count: $($names2.Count)"
