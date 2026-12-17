# A1 - Plan against the disk. Read-only.
Start-Step plan
$plan = Get-CoolScanPlan
$planTime = (Get-Item $plan.File).LastWriteTime
$roots = @($plan.Items | Where-Object { $_.Kind -eq 'rootfiles' } | ForEach-Object { $_.Path })
$keys = @($plan.Stages | Where-Object { $_.Key -notlike '`[*' } | ForEach-Object { $_.Key })
Add-Evidence plan 'Plan' kv ([ordered]@{ 'Parts' = $plan.Items.Count; 'Steps' = $plan.Stages.Count; 'Drives' = ($roots -join ', '); 'Top-level links' = $plan.Links.Count; 'Links inside folders (not followed)' = $plan.InnerLinks.Count })
if ($plan.Links.Count) { Add-Evidence plan 'How top-level links are handled' lines $plan.Links }
Complete-Step plan passed ("$($plan.Stages.Count) steps across $($plan.Items.Count) parts.")

Start-Step list 'Walking every folder...'
Add-Type -TypeDefinition @'
using System; using System.Collections.Generic; using System.IO;
public class CovResult {
  public long Files, Dirs, Covered, Uncovered, Multi, NewSinceUncovered, Unreadable, InnerLinks;
  public List<string> UncoveredSample = new List<string>(), MultiSample = new List<string>(), UnreadableSample = new List<string>(), NewSample = new List<string>();
  public Dictionary<string, long> UncoveredByTop = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
}
public static class Cov {
  static string Strip(string p) { return p.StartsWith(@"\\?\") ? p.Substring(4) : p; }
  public static CovResult Run(string[] roots, string[] stageKeys, DateTime planTime, int sample) {
    HashSet<string> keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    foreach (string k in stageKeys) keys.Add(k.TrimEnd('\\'));
    CovResult r = new CovResult();
    foreach (string root in roots) {
      Stack<string> st = new Stack<string>(); st.Push(@"\\?\" + root.TrimEnd('\\') + @"\");
      while (st.Count > 0) {
        string d = st.Pop(); r.Dirs++;
        List<FileSystemInfo> list = new List<FileSystemInfo>();
        try { foreach (FileSystemInfo fi in new DirectoryInfo(d).EnumerateFileSystemInfos()) list.Add(fi); }
        catch (Exception) { r.Unreadable++; if (r.UnreadableSample.Count < sample) r.UnreadableSample.Add(Strip(d)); continue; }
        foreach (FileSystemInfo fi in list) {
          if ((fi.Attributes & FileAttributes.Directory) != 0) {
            if ((fi.Attributes & FileAttributes.ReparsePoint) != 0) { r.InnerLinks++; continue; }
            st.Push(fi.FullName); continue;
          }
          r.Files++;
          string f = Strip(fi.FullName);
          int n = 0; string p = f;
          while (true) {
            if (keys.Contains(p)) n++;
            int i = p.LastIndexOf('\\'); if (i <= 2) break; p = p.Substring(0, i);
          }
          if (n == 1) r.Covered++;
          else if (n == 0) {
            bool fresh = false; try { fresh = fi.CreationTime > planTime || fi.LastWriteTime > planTime; } catch { }
            if (fresh) { r.NewSinceUncovered++; if (r.NewSample.Count < sample) r.NewSample.Add(f); continue; }
            r.Uncovered++; if (r.UncoveredSample.Count < sample) r.UncoveredSample.Add(f);
            int j = f.IndexOf('\\', 3); string top = j > 0 ? f.Substring(0, j) : f;
            long c; r.UncoveredByTop.TryGetValue(top, out c); r.UncoveredByTop[top] = c + 1;
          }
          else { r.Multi++; if (r.MultiSample.Count < sample) r.MultiSample.Add(f + "  (" + n + " steps)"); }
        }
      }
    }
    return r;
  }
}
'@
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = [Cov]::Run([string[]]$roots, [string[]]$keys, $planTime, 40)
Complete-Step list passed ("{0:N0} files in {1:N0} folders, listed in {2:N0} s." -f $r.Files, $r.Dirs, $sw.Elapsed.TotalSeconds)
Add-Evidence list 'Listing' kv ([ordered]@{ 'Files' = '{0:N0}' -f $r.Files; 'Folders' = '{0:N0}' -f $r.Dirs; 'Links inside folders (recorded, not followed)' = '{0:N0}' -f $r.InnerLinks; 'Folders unreadable even as admin' = $r.Unreadable })
if ($r.UnreadableSample.Count) { Add-Evidence list 'Folders the bench could not open (locked to the system or another program; Defender reads them with its own rights)' lines $r.UnreadableSample }

Start-Step match
Add-Evidence match 'Result' kv ([ordered]@{
  'In exactly one step' = '{0:N0}' -f $r.Covered
  'In no step' = '{0:N0}' -f $r.Uncovered
  'In two or more steps' = '{0:N0}' -f $r.Multi
  'New since the plan was made (not counted)' = '{0:N0}' -f $r.NewSinceUncovered
})
if ($r.Uncovered -gt 0) {
  $rows = @($r.UncoveredByTop.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { , @($_.Key, ('{0:N0}' -f $_.Value)) })
  Add-Evidence match 'Uncovered files by top folder' table (New-Table @('Folder', 'Files') $rows)
  Add-Evidence match 'Uncovered files (sample)' lines $r.UncoveredSample
}
if ($r.Multi -gt 0) { Add-Evidence match 'Files in more than one step (sample)' lines $r.MultiSample }
if ($r.NewSinceUncovered -gt 0) { Add-Evidence match 'Created or changed after the plan (sample)' lines $r.NewSample }
$ok = ($r.Uncovered -eq 0 -and $r.Multi -eq 0)
Complete-Step match ($(if ($ok) { 'passed' } else { 'failed' })) ("{0:N0} of {1:N0} files sit in exactly one step." -f $r.Covered, $r.Files)

Start-Step verdict
if ($ok) { Set-Verdict passed ("Every file on " + ($roots -join ', ') + " falls inside exactly one CoolScan step. " + $(if ($r.Unreadable) { "$($r.Unreadable) folders were locked against the bench (system or another program); Defender scans those with its own rights." } else { '' })) }
else { Set-Verdict failed ("{0:N0} files are outside every step and {1:N0} are inside more than one. See the evidence for where." -f $r.Uncovered, $r.Multi) }
Complete-Step verdict ($(if ($ok) { 'passed' } else { 'failed' }))
