// CoolScan - heat-guarded, folder-by-folder Microsoft Defender custom scans.
// Built for ONE machine (see README). C# 5 / .NET Framework 4, compiled with the
// csc.exe that ships with Windows - no SDK required.
//
// Method (the whole app is these four ideas stitched together):
//   1. Scan one folder at a time with Defender's own MpCmdRun.exe (custom scan, normal actions: Defender quarantines what it finds, like a Full scan).
//   2. Read live temperatures from HWiNFO's shared-memory interface.
//   3. If any sensor holds at/above the limit, cancel the scan and stop the chain.
//   4. Tell the user with a Windows notification when the chain ends, whatever the reason.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.MemoryMappedFiles;
using System.Media;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("CoolScan")]
[assembly: AssemblyDescription("Heat-guarded piecemeal Microsoft Defender scans")]
[assembly: AssemblyVersion("1.0.0.0")]

namespace CoolScan
{
    // ---------------------------------------------------------------- HWiNFO reader
    static class Hwinfo
    {
        public static string MapName = "Global\\HWiNFO_SENS_SM2"; // /feed <name> points this at the test bench's sensor simulator
        const uint Signature = 0x53695748; // "HWiS"

        public class Reading
        {
            public bool Ok;
            public string Problem = "";
            public double MaxC;
            public string MaxLabel = "";
            public int Sensors;
            public double WorstOver = double.MinValue; // how far the worst sensor is above its own cutoff
            public double WorstC; public string WorstLabel = "";
            public Dictionary<string, double> Temps = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase); // every heat sensor this reading
        }

        public static bool IsCpu(string label)
        {
            string l = label.ToLowerInvariant();
            return l.StartsWith("core ") || l.StartsWith("cpu");
        }

        // CPU cores/package stop at 101 C (the chip throttles itself at ~100, so this only fires if that fails);
        // every other temperature sensor (drive, chipset, GPU) stops at the user-set limit (default 90).
        public const double CpuLimit = 101;
        public static Reading Read(double otherLimit)
        {
            Reading r = new Reading();
            try
            {
                using (MemoryMappedFile mmf = MemoryMappedFile.OpenExisting(MapName, MemoryMappedFileRights.Read))
                using (MemoryMappedViewAccessor v = mmf.CreateViewAccessor(0, 0, MemoryMappedFileAccess.Read))
                {
                    if (v.ReadUInt32(0) != Signature) { r.Problem = "HWiNFO sensors not active"; return r; }
                    long polled = v.ReadInt64(12);
                    double age = (DateTime.UtcNow - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds - polled;
                    if (age > 60) { r.Problem = "HWiNFO data is stale"; return r; }
                    uint off = v.ReadUInt32(32), size = v.ReadUInt32(36), count = v.ReadUInt32(40);
                    for (uint i = 0; i < count; i++)
                    {
                        long b = off + (long)i * size;
                        if (v.ReadUInt32(b) != 1) continue; // 1 = temperature
                        byte[] lbl = new byte[128];
                        v.ReadArray(b + 140, lbl, 0, 128);
                        int n = Array.IndexOf(lbl, (byte)0); if (n < 0) n = 128;
                        string label = Encoding.Default.GetString(lbl, 0, n);
                        string l = label.ToLowerInvariant();
                        // skip "distance to TjMax", limits and thresholds - they are not heat
                        if (l.Contains("distance") || l.Contains("tjmax") || l.Contains("limit") || l.Contains("max")) continue;
                        double val = v.ReadDouble(b + 284);
                        if (val <= 0 || val > 150) continue;
                        r.Sensors++;
                        if (val > r.MaxC) { r.MaxC = val; r.MaxLabel = label; }
                        bool cpu = IsCpu(label);
                        double prev; if (!r.Temps.TryGetValue(label, out prev) || val > prev) r.Temps[label] = val;
                        double over = val - (cpu ? CpuLimit : otherLimit);
                        if (over > r.WorstOver) { r.WorstOver = over; r.WorstC = val; r.WorstLabel = label; }
                    }
                    if (r.Sensors == 0) { r.Problem = "no temperature sensors found"; return r; }
                    r.Ok = true;
                }
            }
            catch (FileNotFoundException) { r.Problem = "HWiNFO shared memory not found"; }
            catch (Exception e) { r.Problem = e.Message; }
            return r;
        }
    }

    // ---------------------------------------------------------------- what a scan run records
    class FolderResult
    {
        public string Path; public DateTime Start, End; public int Code = -99; public string Outcome = "not run";
        public double PeakC; public string PeakLabel = ""; public int CooledSec; public string Output = "";
        public string Group = ""; // the list item this stage belongs to
    }
    // One entry in the stage list. Kind: "quick" | "rootfiles" | "dir".
    class Item
    {
        public string Kind, Path, Text;
        public string Key { get { return Kind == "quick" ? "[quick scan]" : Kind == "rootfiles" ? Path + "[files directly in the root]" : Path; } }
        public override string ToString() { return Text; }
    }
    // One Defender invocation.
    class Stage { public string Key, Label, Args, Group, ItemKey; }
    class Det { public string Name = ""; public int Severity; public int Status; public string Files = ""; }
    class ChainStats
    {
        public DateTime Started, Ended; public double Limit; public bool Guard, Heat, User;
        public string TripLabel = ""; public double TripC;
        public List<FolderResult> Folders = new List<FolderResult>();
        public List<string> NotTicked = new List<string>();
        public FolderResult Current;
        public Dictionary<string, double> Peaks = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase);
        public int Samples, OfflineSamples, Hot95Samples, CoolTotalSec;
        public bool PassComplete; public int ItemsTotal, ItemsDone; public DateTime PassStarted;
        public List<string> Links = new List<string>(); // top-level links and where they were handled
    }

    // ---------------------------------------------------------------- the interpretive report
    static class ReportBuilder
    {
        static string Dur(TimeSpan t)
        {
            if (t.TotalSeconds < 60) return ((int)t.TotalSeconds) + "s";
            if (t.TotalMinutes < 60) return ((int)t.TotalMinutes) + "m " + t.Seconds + "s";
            return ((int)t.TotalHours) + "h " + t.Minutes + "m";
        }
        static string Sev(int s) { switch (s) { case 1: return "Low"; case 2: return "Moderate"; case 4: return "High"; case 5: return "Severe"; default: return "Unrated"; } }
        static string Status(int s)
        {
            switch (s)
            {
                case 1: return "detected, still in place (Defender took no action yet)";
                case 2: return "cleaned"; case 3: return "quarantined"; case 4: return "removed"; case 5: return "allowed";
                case 102: return "quarantine failed"; case 103: return "removal failed"; case 104: return "allow failed";
                default: return "status code " + s;
            }
        }
        static string Short(string p, int w) { return p.Length <= w ? p.PadRight(w) : p.Substring(0, w - 1) + "~"; }

        public static string Build(ChainStats s, List<Det> dets, bool detFailed)
        {
            StringBuilder b = new StringBuilder();
            TimeSpan total = s.Ended - s.Started;
            int clean = 0, withThreats = 0, errors = 0, stopped = 0, notRun = 0, skippedByDefender = 0;
            foreach (FolderResult f in s.Folders)
            {
                if (f.Outcome == "clean") clean++;
                else if (f.Outcome == "skipped by Defender") { clean++; skippedByDefender++; }
                else if (f.Outcome == "threats reported") withThreats++;
                else if (f.Outcome.StartsWith("error")) errors++;
                else if (f.Outcome.StartsWith("stopped")) stopped++;
                else notRun++;
            }
            int completed = clean + withThreats;

            // headline verdict
            string verdict, meaning;
            if (s.Heat)
            {
                verdict = "INCOMPLETE - stopped by the heat guard";
                meaning = "The scan was cancelled because " + s.TripLabel + " held " + s.TripC.ToString("0.#") + " C. That is the guard doing its job; "
                        + "nothing was damaged. Folders that finished are recorded as done; the rest will be ticked again next time.";
            }
            else if (s.User)
            {
                verdict = "INCOMPLETE - stopped by you";
                meaning = "You cancelled the run. Folders that finished are recorded as done; the rest will be ticked again next time.";
            }
            else if (dets.Count > 0 || withThreats > 0)
            {
                verdict = "REVIEW NEEDED - Defender flagged something";
                meaning = "Defender reported " + (dets.Count > 0 ? dets.Count + " item(s)" : "threats") + ". Defender handles threats the way it does in a Full scan (quarantine or removal); the DETECTIONS section says what it did with each. "
                        + "A detection is not proof of infection - see the DETECTIONS section for how to judge each one.";
            }
            else if (errors > 0)
            {
                verdict = "FINISHED WITH ERRORS";
                meaning = errors + " folder(s) could not be scanned (see the table). No threats were reported in the ones that did scan.";
            }
            else
            {
                verdict = s.PassComplete ? "CLEAN - full pass complete" : "CLEAN so far - pass not finished";
                meaning = "Defender reported nothing in any step it ran. That means nothing matched its current signatures and behaviour rules - "
                        + "it is a good result, not an absolute guarantee.";
            }

            b.AppendLine("COOLSCAN REPORT");
            b.AppendLine("Run: " + s.Started.ToString("yyyy-MM-dd HH:mm") + " to " + s.Ended.ToString("yyyy-MM-dd HH:mm") + "  (" + Dur(total) + ")");
            b.AppendLine();
            b.AppendLine("RESULT:  " + verdict);
            b.AppendLine(meaning);
            b.AppendLine();
            if (s.PassComplete)
                b.AppendLine("FULL PASS: COMPLETE - all " + s.ItemsTotal + " parts of the pass (quick scan, drive-root files, every folder) have now been covered"
                    + " (pass started " + s.PassStarted.ToString("yyyy-MM-dd HH:mm") + "). The next run starts a fresh full pass.");
            else
                b.AppendLine("FULL PASS: IN PROGRESS - " + s.ItemsDone + " of " + s.ItemsTotal + " parts done (pass started " + s.PassStarted.ToString("yyyy-MM-dd HH:mm")
                    + "). Run again to continue; only the unfinished parts are ticked.");
            b.AppendLine();

            // coverage
            b.AppendLine("WHAT WAS SCANNED");
            b.AppendLine(completed + " of " + s.Folders.Count + " scan steps finished this run"
                + (stopped + notRun > 0 ? "; " + (stopped + notRun) + " did not finish" : "") + (errors > 0 ? "; " + errors + " errored" : "")
                + (skippedByDefender > 0 ? "; " + skippedByDefender + " were skipped by Defender itself (locked system files such as pagefile.sys)" : "") + ".");
            b.AppendLine("Big folders are split into smaller steps so a heat stop only loses a small piece. The table groups the steps by part:");
            b.AppendLine();
            b.AppendLine("  " + "Part".PadRight(38) + "Steps".PadRight(7) + "Took".PadRight(10) + "Cooled".PadRight(9) + "Peak".PadRight(8) + "Result");
            List<string> order = new List<string>(); Dictionary<string, List<FolderResult>> groups = new Dictionary<string, List<FolderResult>>();
            foreach (FolderResult f in s.Folders)
            {
                string g = f.Group.Length > 0 ? f.Group : f.Path;
                if (!groups.ContainsKey(g)) { groups[g] = new List<FolderResult>(); order.Add(g); }
                groups[g].Add(f);
            }
            foreach (string g in order)
            {
                List<FolderResult> fs = groups[g];
                TimeSpan took = TimeSpan.Zero; int cooled = 0; double peak = 0; int ok = 0, th = 0, er = 0, un = 0;
                foreach (FolderResult f in fs)
                {
                    if (f.End > f.Start) took += f.End - f.Start;
                    cooled += f.CooledSec; if (f.PeakC > peak) peak = f.PeakC;
                    if (f.Outcome == "clean" || f.Outcome == "skipped by Defender") ok++;
                    else if (f.Outcome == "threats reported") th++;
                    else if (f.Outcome.StartsWith("error")) er++;
                    else un++;
                }
                string res = th > 0 ? "threats reported (" + th + " step" + (th > 1 ? "s" : "") + ")" : er > 0 ? "errors (" + er + ")" : un > 0 ? "unfinished (" + ok + " of " + fs.Count + " steps done)" : "clean";
                b.AppendLine("  " + Short(g, 37) + " " + fs.Count.ToString().PadRight(7) + (took > TimeSpan.Zero ? Dur(took) : "-").PadRight(10)
                    + (cooled > 0 ? Dur(TimeSpan.FromSeconds(cooled)) : "-").PadRight(9) + (peak > 0 ? peak.ToString("0") + " C" : "-").PadRight(8) + res);
            }
            b.AppendLine();
            if (s.NotTicked.Count > 0)
                b.AppendLine("Not part of this run: " + s.NotTicked.Count + " part(s) already finished earlier in this same pass, or unticked by you.");
            if (s.Links.Count > 0)
            {
                b.AppendLine("Folder links (Defender follows these, so scanning them directly would scan their target twice):");
                for (int i = 0; i < s.Links.Count && i < 12; i++) b.AppendLine("  " + s.Links[i]);
                if (s.Links.Count > 12) b.AppendLine("  ... and " + (s.Links.Count - 12) + " more (standard Windows compatibility links and similar)");
            }
            b.AppendLine();
            b.AppendLine("COVERAGE vs a Defender Full scan");
            b.AppendLine("  Same as Full: a quick scan first (running processes, memory, startup items, registry), then every file on every fixed drive, system folders");
            b.AppendLine("  and the Recycle Bin included, plus the files sitting directly in each drive's root. Archives are scanned per your Defender settings. Your exclusions apply, as in a Full scan.");
            b.AppendLine("  A boot-sector check runs with the first root file. Every step uses Defender's normal actions, so a threat is quarantined or removed exactly as in a Full scan.");
            b.AppendLine("  Same limits as Full on this PC: removable drives, mapped network drives and email scanning are turned off in your Defender settings, so neither");
            b.AppendLine("  scan covers them. Files Windows keeps locked (pagefile.sys, hiberfil.sys, swapfile.sys) cannot be read by any scanner and show as skipped.");
            b.AppendLine("  Difference from Full: the work is cut into many small steps with cool-down pauses between them, so one pass takes much longer.");
            b.AppendLine();

            // detections
            b.AppendLine("DETECTIONS");
            if (withThreats > 0)
            {
                b.AppendLine("Defender's exit code 2 means \"malware found, or an error during the scan\". Defender also records each find in its history (listed below); the console text is copied here for each flagged step:");
                
                foreach (FolderResult f in s.Folders)
                {
                    if (f.Outcome != "threats reported") continue;
                    b.AppendLine("  --- " + f.Path);
                    string[] lines = f.Output.Length == 0 ? new string[] { "(no console output was captured)" } : f.Output.Replace("\r", "").Split('\n');
                    for (int i = 0; i < lines.Length && i < 60; i++) b.AppendLine("      " + lines[i]);
                    if (lines.Length > 60) b.AppendLine("      ... (" + (lines.Length - 60) + " more lines; the full text is in coolscan-log.txt)");
                }
                b.AppendLine();
            }
            if (detFailed) b.AppendLine("Could not read Defender's detection history (the query failed). Check Windows Security > Virus & threat protection > Protection history.");
            else if (dets.Count == 0 && withThreats == 0) b.AppendLine("None reported by Defender during this run.");
            else if (dets.Count == 0) b.AppendLine("Defender's history has no matching entries - use the console output above.");
            else
            {
                foreach (Det d in dets)
                {
                    b.AppendLine("  * " + (d.Name.Length > 0 ? d.Name : "(unnamed threat)") + "  [" + Sev(d.Severity) + "]  " + Status(d.Status));
                    foreach (string f in d.Files.Split(new char[] { ';' }, StringSplitOptions.RemoveEmptyEntries)) b.AppendLine("      " + f.Trim());
                }
                b.AppendLine();
                b.AppendLine("How to judge these:");
                b.AppendLine("  - Look the threat name up (Windows Security > Protection history shows Defender's own description and recommended action).");
                b.AppendLine("  - Severe/High in a download, temp or cracked-software folder: treat as real. Low/Moderate in a development, game-mod or tool folder: often a false positive or a");
                b.AppendLine("    'potentially unwanted' tool - check the file's origin before deleting anything.");
                b.AppendLine("  - Never delete files inside C:\\Windows or Program Files on the strength of a name alone.");
                b.AppendLine("  - Defender's history can also include items caught by real-time protection while the scan ran, not only by this scan.");
            }
            b.AppendLine();

            // heat
            b.AppendLine("HEAT");
            if (s.Samples == 0 && s.OfflineSamples == 0 && !s.Guard) b.AppendLine("The temperature guard was OFF for this run, so no temperature data was recorded and nothing was protecting the machine.");
            else
            {
                double pc = 0, po = 0; string lc = "", lo = "";
                foreach (KeyValuePair<string, double> kv in s.Peaks)
                {
                    if (Hwinfo.IsCpu(kv.Key)) { if (kv.Value > pc) { pc = kv.Value; lc = kv.Key; } }
                    else if (kv.Value > po) { po = kv.Value; lo = kv.Key; }
                }
                if (pc > 0)
                {
                    b.AppendLine("CPU peak: " + pc.ToString("0.#") + " C (" + lc + ").  Stop limit " + Hwinfo.CpuLimit + " C, headroom " + (Hwinfo.CpuLimit - pc).ToString("0.#") + " C.");
                    if (pc >= 97) b.AppendLine("  Meaning: the CPU reached the region where Intel mobile chips slow themselves down (about 100 C). That is the chip protecting itself, not damage. It means the scan");
                    if (pc >= 97) b.AppendLine("  pushed the CPU about as hard as it goes. It is normal for a thin-cooled laptop but is the reason scans here run slowly.");
                    else if (pc >= 85) b.AppendLine("  Meaning: warm but well inside safe range.");
                    else b.AppendLine("  Meaning: the scan was easy on the CPU.");
                }
                if (po > 0)
                {
                    b.AppendLine("Hottest other sensor: " + po.ToString("0.#") + " C (" + lo + ").  Stop limit " + s.Limit + " C, headroom " + (s.Limit - po).ToString("0.#") + " C.");
                    if (po >= s.Limit - 5) b.AppendLine("  Meaning: close to the limit. Drives and the chipset are not rated like a CPU, so this is the sensor worth watching.");
                    else b.AppendLine("  Meaning: comfortably under the limit.");
                }
                if (s.Hot95Samples > 0)
                    b.AppendLine("CPU readings at or above 95 C: " + s.Hot95Samples + " (about " + Dur(TimeSpan.FromSeconds(s.Hot95Samples * 5)) + " in total).");
                if (s.Guard && s.OfflineSamples > 0)
                    b.AppendLine("WARNING: " + s.OfflineSamples + " reading(s) (about " + Dur(TimeSpan.FromSeconds(s.OfflineSamples * 5)) + ") had no temperature data - HWiNFO's feed dropped, so the guard was blind for that time.");
                if (!s.Guard)
                    b.AppendLine("The guard was OFF - the temperatures above are what happened, not what was being limited.");
                if (s.CoolTotalSec > 0)
                {
                    double pct = total.TotalSeconds > 0 ? 100.0 * s.CoolTotalSec / total.TotalSeconds : 0;
                    b.AppendLine("Cooling waits: " + Dur(TimeSpan.FromSeconds(s.CoolTotalSec)) + " (" + pct.ToString("0") + "% of the run) spent waiting for the hottest sensor to fall below " + (s.Limit - 10) + " C between folders.");
                    if (pct >= 25) b.AppendLine("  Meaning: much of the run was spent waiting, not scanning. The wait target follows the hottest sensor, CPU included, which settles slowly after a heavy folder.");
                }
            }
            b.AppendLine();

            // next
            b.AppendLine("WHAT TO DO NEXT");
            if (s.Heat) b.AppendLine("  - Let the machine cool, then run again: only the unfinished folders are ticked. If it trips again on the same sensor, check the vents/fan before raising the limit.");
            else if (s.User) b.AppendLine("  - Run again whenever you like: only the unfinished folders are ticked.");
            else if (dets.Count > 0 || withThreats > 0) b.AppendLine("  - Review each detection above before touching any file. Nothing has been changed.");
            else if (errors > 0) b.AppendLine("  - Errored folders were not recorded as done and will be ticked on the next run. Check the log (coolscan-log.txt) for the reason.");
            else if (s.PassComplete) b.AppendLine("  - Nothing needed. The next run starts a fresh full pass of everything.");
            else b.AppendLine("  - Run again to finish the pass: only the unfinished parts are ticked.");
            b.AppendLine();
            b.AppendLine("Report generated by CoolScan. Full timestamped log: coolscan-log.txt (next to the program).");
            return b.ToString();
        }
    }

    class ReportForm : Form
    {
        public ReportForm(string text, string folder)
        {
            Text = "CoolScan report"; Width = 980; Height = 720; StartPosition = FormStartPosition.CenterScreen;
            Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            TextBox tb = new TextBox { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false, Font = new Font("Consolas", 9.5f), Dock = DockStyle.Fill, Text = text.Replace("\r\n", "\n").Replace("\n", "\r\n") };
            Panel bar = new Panel { Dock = DockStyle.Bottom, Height = 42 };
            Button copy = new Button { Text = "Copy", Left = 10, Top = 7, Width = 90 };
            Button open = new Button { Text = "Open reports folder", Left = 108, Top = 7, Width = 140 };
            Button close = new Button { Text = "Close", Left = 256, Top = 7, Width = 90 };
            copy.Click += delegate { Clipboard.SetText(text); };
            open.Click += delegate { try { Process.Start("explorer.exe", "\"" + folder + "\""); } catch { } };
            close.Click += delegate { Close(); };
            bar.Controls.AddRange(new Control[] { copy, open, close });
            Controls.Add(tb); Controls.Add(bar);
            Shown += delegate { tb.SelectionStart = 0; tb.SelectionLength = 0; };
        }
    }

    // ---------------------------------------------------------------- main window
    class MainForm : Form
    {
        static readonly string AppDir = AppDomain.CurrentDomain.BaseDirectory;
        static string LogFile { get { return Opt.Log ?? Path.Combine(AppDir, "coolscan-log.txt"); } }      // /log <file>   (test runs keep their own log)
        static string StateFile { get { return Opt.State ?? Path.Combine(AppDir, "coolscan-state.txt"); } } // /state <file> (test runs never touch the real pass)
        const string HwinfoExe = @"C:\Program Files\HWiNFO64\HWiNFO64.EXE";
        const int CooldownMargin = 10; // wait for temps to fall this far below the limit between folders

        CheckedListBox list = new CheckedListBox();
        NumericUpDown limitBox = new NumericUpDown();
        CheckBox noGuard = new CheckBox();
        static readonly string ReportDir = Path.Combine(AppDir, "reports");
        Button startBtn = new Button(), stopBtn = new Button(), hwBtn = new Button(), reportBtn = new Button();
        ChainStats stats; string lastReportPath = "";
        Label tempLbl = new Label(), statusLbl = new Label();
        TextBox logBox = new TextBox();
        NotifyIcon tray = new NotifyIcon();
        System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer();

        volatile bool stopRequested, heatTripped, running;
        volatile int hotStreak;
        double lastC; string lastLabel = ""; bool lastOk;
        Process scanProc;

        [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint f);
        const uint ES_CONTINUOUS = 0x80000000, ES_SYSTEM_REQUIRED = 0x1;

        public MainForm()
        {
            Text = "CoolScan - heat-guarded Defender scans";
            Width = 760; Height = 640; StartPosition = FormStartPosition.CenterScreen;
            Font = new Font("Segoe UI", 9f);

            Label h = headLbl; h.Left = 12; h.Top = 10; h.Width = 716; h.Text = "Loading...";
            list.Left = 12; list.Top = 32; list.Width = 716; list.Height = 190; list.CheckOnClick = true;
            Label l1 = new Label { Text = "Non-CPU stop (C):", Left = 12, Top = 234, Width = 100 };
            limitBox.Left = 112; limitBox.Top = 230; limitBox.Width = 55; limitBox.Minimum = 50; limitBox.Maximum = 110; limitBox.Value = 90;
            noGuard.Text = "Run WITHOUT the temperature guard"; noGuard.Left = 190; noGuard.Top = 232; noGuard.Width = 260;
            hwBtn.Text = "Open HWiNFO"; hwBtn.Left = 470; hwBtn.Top = 228; hwBtn.Width = 120; hwBtn.Click += delegate { EnsureHwinfo(true); };
            startBtn.Text = "Start scan"; startBtn.Left = 12; startBtn.Top = 266; startBtn.Width = 120; startBtn.Height = 30; startBtn.Click += delegate { Start(); };
            stopBtn.Text = "Stop"; stopBtn.Left = 140; stopBtn.Top = 266; stopBtn.Width = 90; stopBtn.Height = 30; stopBtn.Enabled = false;
            stopBtn.Click += delegate { stopRequested = true; Log("stop requested by user"); CancelDefender(); };
            reportBtn.Text = "Last report"; reportBtn.Left = 238; reportBtn.Top = 266; reportBtn.Width = 110; reportBtn.Height = 30; reportBtn.Enabled = false;
            reportBtn.Click += delegate { ShowReportFile(lastReportPath); };
            tempLbl.Left = 12; tempLbl.Top = 306; tempLbl.Width = 716; tempLbl.Text = "Temperature: -";
            statusLbl.Left = 12; statusLbl.Top = 328; statusLbl.Width = 716; statusLbl.Text = "Idle.";
            logBox.Left = 12; logBox.Top = 354; logBox.Width = 716; logBox.Height = 240; logBox.Multiline = true;
            logBox.ReadOnly = true; logBox.ScrollBars = ScrollBars.Vertical; logBox.Font = new Font("Consolas", 9f);
            Controls.AddRange(new Control[] { h, list, l1, limitBox, noGuard, hwBtn, startBtn, stopBtn, reportBtn, tempLbl, statusLbl, logBox });

            tray.Icon = Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); tray.Text = "CoolScan"; tray.Visible = true;

            poll.Interval = 5000; poll.Tick += delegate { Poll(); }; poll.Start();
            Shown += delegate
            {
                LoadState(); FillList(); FindLastReport();
                if (Opt.Run || Opt.FeedCheck) { StartTestMode(); return; }
                EnsureHwinfo(false); Poll();
            };
            FormClosing += delegate(object s, FormClosingEventArgs e)
            {
                if (running && MessageBox.Show("A scan chain is running. Stop it and exit?", "CoolScan", MessageBoxButtons.YesNo) == DialogResult.No) { e.Cancel = true; return; }
                stopRequested = true; CancelDefender(); tray.Visible = false;
            };
        }

        // ------------------------------------------------------------ helpers
        void Log(string m)
        {
            string line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + m;
            try { File.AppendAllText(LogFile, line + Environment.NewLine); } catch { }
            if (IsHandleCreated) BeginInvoke((MethodInvoker)delegate { logBox.AppendText(line + "\r\n"); });
        }
        void SetStatus(string s) { if (IsHandleCreated) BeginInvoke((MethodInvoker)delegate { statusLbl.Text = s; }); }

        // ------------------------------------------------------------ pass state
        // A "pass" is one complete sweep: quick scan + files in each drive root + every folder. The state file records which parts of
        // the CURRENT pass are done, so an interrupted pass can resume. When every part is done the pass is complete and the next run
        // starts a fresh one. Old-format state files (no header) are ignored: they only ever recorded four folders.
        HashSet<string> done = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool passOpen; DateTime passStart, lastComplete;
        const int PassMaxDays = 14;
        List<Item> allItems = new List<Item>();
        List<string> linkNotes = new List<string>();
        Label headLbl = new Label();

        void LoadState()
        {
            done.Clear(); passOpen = false; lastComplete = DateTime.MinValue;
            try
            {
                if (!File.Exists(StateFile)) return;
                string[] lines = File.ReadAllLines(StateFile);
                if (lines.Length == 0 || !lines[0].StartsWith("PASS|")) { Log("Old-format state file ignored (it only recorded four folders); the next run is a full pass."); return; }
                string[] h = lines[0].Split('|'); // PASS|start|open-or-complete|lastComplete
                DateTime.TryParse(h[1], out passStart);
                if (h.Length > 3) DateTime.TryParse(h[3], out lastComplete);
                bool open = h.Length > 2 && h[2] == "open";
                if (open && (DateTime.Now - passStart).TotalDays <= PassMaxDays)
                {
                    passOpen = true;
                    for (int i = 1; i < lines.Length; i++) if (lines[i].Length > 0) done.Add(lines[i]);
                }
                else if (open) Log("The unfinished pass from " + passStart.ToString("yyyy-MM-dd") + " is older than " + PassMaxDays + " days; starting a fresh full pass.");
            }
            catch { }
        }
        void SaveState()
        {
            lock (done)
            {
                List<string> lines = new List<string>();
                lines.Add("PASS|" + passStart.ToString("yyyy-MM-dd HH:mm") + "|" + (passOpen ? "open" : "complete") + "|" + (lastComplete == DateTime.MinValue ? "" : lastComplete.ToString("yyyy-MM-dd")));
                if (passOpen) lines.AddRange(done);
                try { File.WriteAllLines(StateFile, lines.ToArray()); } catch { }
            }
        }
        void MarkDone(string key) { lock (done) { done.Add(key); } SaveState(); }
        bool IsDone(string key) { lock (done) { return passOpen && done.Contains(key); } }

        // Where does a folder link point? (Defender FOLLOWS links, so scanning one directly would scan its target a second time.)
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern uint GetFinalPathNameByHandle(IntPtr h, StringBuilder buf, uint len, uint flags);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        static string LinkTarget(string path)
        {
            IntPtr h = CreateFile(path, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero); // 0x02000000 = open a directory
            if (h == new IntPtr(-1)) return "";
            try
            {
                StringBuilder sb = new StringBuilder(1024);
                uint n = GetFinalPathNameByHandle(h, sb, 1024, 0);
                if (n == 0 || n > 1024) return "";
                string s = sb.ToString(); if (s.StartsWith(@"\\?\")) s = s.Substring(4);
                return s;
            }
            finally { CloseHandle(h); }
        }

        void FillList()
        {
            list.Items.Clear(); allItems.Clear(); linkNotes.Clear();
            allItems.Add(new Item { Kind = "quick", Path = "", Text = "[Quick scan]  running processes, memory, startup items, registry  (Defender's normal actions apply)" });
            List<DirectoryInfo> links = new List<DirectoryInfo>();
            foreach (DriveInfo d in DriveInfo.GetDrives())
            {
                if (d.DriveType != DriveType.Fixed || !d.IsReady) continue;
                string root = d.RootDirectory.FullName;
                allItems.Add(new Item { Kind = "rootfiles", Path = root, Text = "[Files sitting directly in " + root + "]" });
                DirectoryInfo[] dirs;
                try { dirs = d.RootDirectory.GetDirectories(); } catch { continue; }
                Array.Sort(dirs, delegate(DirectoryInfo a, DirectoryInfo b) { return string.Compare(a.Name, b.Name, true); });
                foreach (DirectoryInfo di in dirs)
                {
                    if ((di.Attributes & FileAttributes.ReparsePoint) != 0) { links.Add(di); continue; }
                    allItems.Add(new Item { Kind = "dir", Path = di.FullName, Text = di.FullName }); // nothing is skipped: system folders and the Recycle Bin included
                }
            }
            foreach (DirectoryInfo lk in links)
            {
                string t = LinkTarget(lk.FullName);
                if (t.Length == 0) { linkNotes.Add(lk.FullName + " -> (target could not be read; not scanned)"); continue; }
                bool covered = false;
                foreach (Item it in allItems)
                {
                    if (it.Kind != "dir") continue;
                    if (t.Equals(it.Path, StringComparison.OrdinalIgnoreCase) || t.StartsWith(it.Path.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase)) { covered = true; break; }
                }
                if (covered) linkNotes.Add(lk.FullName + " -> " + t + "  (covered by the scan of that folder)");
                else if (Directory.Exists(t))
                {
                    allItems.Add(new Item { Kind = "dir", Path = t, Text = t + "  (target of link " + lk.Name + ")" });
                    linkNotes.Add(lk.FullName + " -> " + t + "  (scanned as its own part)");
                }
                else linkNotes.Add(lk.FullName + " -> " + t + "  (target not a folder; not scanned)");
            }
            int doneCount = 0;
            foreach (Item it in allItems) { bool d = IsDone(it.Key); if (d) doneCount++; list.Items.Add(it, !d); }
            headLbl.Text = passOpen
                ? "Resuming the full pass started " + passStart.ToString("yyyy-MM-dd HH:mm") + " - ticked = still to do (" + doneCount + " of " + allItems.Count + " parts done):"
                : "New full pass - everything is ticked." + (lastComplete == DateTime.MinValue ? "" : "  Last complete pass: " + lastComplete.ToString("yyyy-MM-dd") + ".");
            Log("Loaded " + allItems.Count + " parts (" + doneCount + " already done in this pass). Links: " + linkNotes.Count + ".");
        }

        // ------------------------------------------------------------ reports
        void FindLastReport()
        {
            try
            {
                if (!Directory.Exists(ReportDir)) return;
                string[] files = Directory.GetFiles(ReportDir, "coolscan-report-*.txt");
                if (files.Length == 0) return;
                Array.Sort(files);
                lastReportPath = files[files.Length - 1];
                reportBtn.Enabled = true;
            }
            catch { }
        }
        void ShowReportFile(string path)
        {
            try { new ReportForm(File.ReadAllText(path), ReportDir).Show(); }
            catch (Exception e) { MessageBox.Show("Could not open the report: " + e.Message, "CoolScan"); }
        }

        // ------------------------------------------------------------ test bench modes
        // /plan <file>: write every step of a full pass (one line each) and exit. Read-only.
        public void DumpPlan(string file)
        {
            stats = new ChainStats();
            FillList(); bootPending = true;
            List<string> lines = new List<string>();
            foreach (Item it in allItems)
            {
                lines.Add("ITEM\t" + it.Kind + "\t" + it.Key + "\t" + it.Path);
                foreach (Stage sg in BuildStages(it)) lines.Add("STAGE\t" + sg.ItemKey + "\t" + sg.Key + "\t" + sg.Args);
            }
            foreach (string l in linkNotes) lines.Add("LINK\t" + l);
            foreach (string l in stats.Links) lines.Add("INNERLINK\t" + l);
            File.WriteAllLines(file, lines.ToArray(), Encoding.UTF8);
        }

        // /run and /feedcheck: no questions asked; the result is the exit code (and /report).
        void StartTestMode()
        {
            if (Opt.Limit >= 50 && Opt.Limit <= 110) limitBox.Value = Opt.Limit;
            for (int i = 0; i < list.Items.Count; i++)
            {
                Item it = (Item)list.Items[i];
                list.SetItemChecked(i, it.Kind != "quick" || (Opt.Only != null && Opt.Only.Contains("[quick scan]")));
            }
            Thread t = new Thread(delegate()
            {
                if (Interlocked.Exchange(ref feedBusy, 1) == 0) { try { HwinfoFeedWorker(true); } finally { Interlocked.Exchange(ref feedBusy, 0); } }
                bool ok = Hwinfo.Read((double)90).Ok;
                if (Opt.FeedCheck) { Log("feed check: " + (ok ? "feed present" : "feed missing")); tray.Visible = false; Environment.Exit(ok ? 0 : 1); }
                if (!ok) { Log("test run: no temperature feed, not starting"); tray.Visible = false; Environment.Exit(5); }
                Invoke((MethodInvoker)delegate { Poll(); Start(); });
            }) { IsBackground = true };
            t.Start();
        }

        // ------------------------------------------------------------ HWiNFO
        const string HwinfoIni = @"C:\Program Files\HWiNFO64\HWiNFO64.INI";
        int feedBusy;                 // 1 while a start/repair is running, so two never overlap
        DateTime lastFeedRepair = DateTime.MinValue;

        // Pure text edit, kept separate so it can be tested on its own: make sure [Settings] has key=val.
        public static string EnsureIniValue(string text, string key, string val)
        {
            string nl = text.Contains("\r\n") ? "\r\n" : (text.Contains("\n") ? "\n" : "\r\n");
            List<string> lines = new List<string>(text.Replace("\r\n", "\n").Split('\n'));
            while (lines.Count > 0 && lines[lines.Count - 1].Length == 0) lines.RemoveAt(lines.Count - 1);
            int sec = -1, end = lines.Count;
            for (int i = 0; i < lines.Count; i++)
            {
                string t = lines[i].Trim();
                if (t.StartsWith("[") && t.EndsWith("]"))
                {
                    if (sec >= 0) { end = i; break; }
                    if (t.Equals("[Settings]", StringComparison.OrdinalIgnoreCase)) sec = i;
                }
            }
            if (sec < 0) { lines.Insert(0, "[Settings]"); sec = 0; end = lines.Count; }
            for (int i = sec + 1; i < end; i++)
            {
                string t = lines[i].TrimStart();
                if (t.StartsWith(key + "=", StringComparison.OrdinalIgnoreCase)) { lines[i] = key + "=" + val; return string.Join(nl, lines.ToArray()) + nl; }
            }
            lines.Insert(end, key + "=" + val);
            return string.Join(nl, lines.ToArray()) + nl;
        }

        // Start HWiNFO on demand through its existing elevated \HWiNFO scheduled task (no logon trigger, so it never
        // autostarts at boot). CoolScan is already admin, so this needs no extra prompt. Falls back to starting the exe.
        bool StartHwinfoProcess()
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo("schtasks.exe", "/run /tn HWiNFO") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
                Process p = Process.Start(psi);
                p.WaitForExit(10000);
                if (p.HasExited && p.ExitCode == 0) { Log("Started HWiNFO via its elevated task."); return true; }
                Process.Start(new ProcessStartInfo(HwinfoExe) { UseShellExecute = true, WorkingDirectory = Path.GetDirectoryName(HwinfoExe) });
                Log("HWiNFO task not available; started HWiNFO directly.");
                return true;
            }
            catch (Exception e) { Log("Could not start HWiNFO: " + e.Message); return false; }
        }

        bool WaitFeed(int seconds)
        {
            for (int i = 0; i < seconds; i++)
            {
                if (Hwinfo.Read((double)90).Ok) return true;
                Thread.Sleep(1000);
            }
            return Hwinfo.Read((double)90).Ok;
        }

        // The free HWiNFO build switches Shared Memory Support off after 12 hours of run time (manual, section 11), and
        // the setting is also lost when HWiNFO rewrites its INI. Without that feed the guard is blind. So: if the feed is
        // not there, close HWiNFO, write SensorsSM=1 into its INI, start it again, and wait for the feed. No clicks.
        void HwinfoFeedWorker(bool force)
        {
            if (Hwinfo.Read((double)90).Ok) { if (force) Log("HWiNFO is running and its sensor feed is on."); return; }
            if (Opt.Feed != null) { Log("test feed " + Opt.Feed + " is missing; not touching the real HWiNFO."); return; }
            if (!File.Exists(HwinfoExe)) { Log("HWiNFO not found at " + HwinfoExe); return; }
            bool running0 = Process.GetProcessesByName("HWiNFO64").Length > 0;
            if (!running0)
            {
                if (!StartHwinfoProcess()) return;
                if (WaitFeed(30)) { Log("HWiNFO sensor feed is on."); return; }
                Log("HWiNFO started but its sensor feed did not appear (Shared Memory Support is off).");
            }
            else Log("HWiNFO is running but its sensor feed is off (the free build turns Shared Memory Support off after 12 hours).");

            Log("Repairing: closing HWiNFO, switching Shared Memory Support on in its settings, starting it again.");
            try
            {
                foreach (Process p in Process.GetProcessesByName("HWiNFO64")) { try { p.Kill(); p.WaitForExit(10000); } catch (Exception e) { Log("Could not close HWiNFO: " + e.Message); } }
                Thread.Sleep(1500);
                string text = File.Exists(HwinfoIni) ? File.ReadAllText(HwinfoIni) : "";
                string bak = HwinfoIni + ".bak-coolscan";
                if (File.Exists(HwinfoIni) && !File.Exists(bak)) File.Copy(HwinfoIni, bak);
                File.WriteAllText(HwinfoIni, EnsureIniValue(EnsureIniValue(text, "SensorsSM", "1"), "OpenSensors", "1"));
                Log("Set SensorsSM=1 and OpenSensors=1 in " + HwinfoIni);
            }
            catch (Exception e) { Log("Could not update the HWiNFO settings file: " + e.Message); return; }
            if (!StartHwinfoProcess()) return;
            if (WaitFeed(45)) Log("HWiNFO sensor feed restored; the temperature guard is online.");
            else Log("Repair did not bring the sensor feed back. The guard stays offline; scans will not start unless the bypass box is ticked.");
        }

        void EnsureHwinfo(bool force)
        {
            if (Interlocked.Exchange(ref feedBusy, 1) == 1) { if (force) Log("HWiNFO check already in progress."); return; }
            Thread t = new Thread(delegate() { try { HwinfoFeedWorker(force); } finally { Interlocked.Exchange(ref feedBusy, 0); } }) { IsBackground = true };
            t.Start();
        }

        // Called from the scan chain between steps when the guard has gone blind (e.g. the 12-hour limit hit mid-run).
        void RepairFeedBetweenSteps()
        {
            if ((DateTime.Now - lastFeedRepair).TotalMinutes < 10) return;
            lastFeedRepair = DateTime.Now;
            if (Interlocked.Exchange(ref feedBusy, 1) == 1) return;
            try { HwinfoFeedWorker(false); Thread.Sleep(6000); } finally { Interlocked.Exchange(ref feedBusy, 0); }
        }

        void Poll()
        {
            Hwinfo.Reading r = Hwinfo.Read((double)limitBox.Value);
            if (r.Ok != lastOk) Log(r.Ok ? "temperature guard online: " + r.Sensors + " sensors, hottest " + r.MaxC.ToString("0.#") + " C (" + r.MaxLabel + ")"
                                         : "temperature guard offline: " + r.Problem);
            lastOk = r.Ok;
            if (r.Ok)
            {
                lastC = r.MaxC; lastLabel = r.MaxLabel;
                tempLbl.Text = "Hottest sensor: " + r.MaxC.ToString("0.#") + " C  (" + r.MaxLabel + ")   -   " + r.Sensors + " sensors read";
                if (running && !noGuard.Checked && r.WorstOver >= 0) hotStreak++; else hotStreak = 0;
                if (hotStreak >= 2 && running && !heatTripped)
                {
                    if (stats != null) { stats.TripLabel = r.WorstLabel; stats.TripC = r.WorstC; }
                    heatTripped = true;
                    Log("HOT: " + r.WorstLabel + " = " + r.WorstC.ToString("0.#") + " C for two readings; cancelling scan");
                    CancelDefender();
                }
            }
            else tempLbl.Text = "Temperature: unavailable (" + r.Problem + ")";

            // record this reading for the end-of-run report
            ChainStats st = stats;
            if (running && st != null)
            {
                lock (st)
                {
                    if (!r.Ok) st.OfflineSamples++;
                    else
                    {
                        st.Samples++;
                        bool cpuHot = false;
                        foreach (KeyValuePair<string, double> kv in r.Temps)
                        {
                            double old; if (!st.Peaks.TryGetValue(kv.Key, out old) || kv.Value > old) st.Peaks[kv.Key] = kv.Value;
                            if (st.Current != null && kv.Value > st.Current.PeakC) { st.Current.PeakC = kv.Value; st.Current.PeakLabel = kv.Key; }
                            if (Hwinfo.IsCpu(kv.Key) && kv.Value >= 95) cpuHot = true;
                        }
                        if (cpuHot) st.Hot95Samples++;
                    }
                }
            }
        }

        // ------------------------------------------------------------ scanning
        static string MpCmdRun()
        {
            string plat = @"C:\ProgramData\Microsoft\Windows Defender\Platform";
            try
            {
                string[] d = Directory.GetDirectories(plat);
                Array.Sort(d); Array.Reverse(d);
                foreach (string x in d) { string p = Path.Combine(x, "MpCmdRun.exe"); if (File.Exists(p)) return p; }
            }
            catch { }
            return @"C:\Program Files\Windows Defender\MpCmdRun.exe";
        }

        void CancelDefender()
        {
            try { if (scanProc != null && !scanProc.HasExited) scanProc.Kill(); } catch { }
            try { Process.Start(new ProcessStartInfo(MpCmdRun(), "-Cancel") { CreateNoWindow = true, UseShellExecute = false }); } catch { }
        }

        void Start()
        {
            List<Item> items = new List<Item>();
            foreach (object o in list.CheckedItems) items.Add((Item)o);
            if (items.Count == 0) { MessageBox.Show("Tick at least one part."); return; }
            if (!noGuard.Checked && !lastOk)
            {
                EnsureHwinfo(true);
                MessageBox.Show("There is no temperature reading yet, so CoolScan is switching HWiNFO's sensor feed on by itself (about 30-60 seconds; see the log below).\r\n\r\nClick Start scan again once the temperature line shows readings.", "CoolScan");
                return;
            }
            if (!passOpen) { lock (done) { done.Clear(); } passOpen = true; passStart = DateTime.Now; SaveState(); Log("Started a new full pass."); }
            stopRequested = false; heatTripped = false; hotStreak = 0; running = true;
            startBtn.Enabled = false; stopBtn.Enabled = true; list.Enabled = false; limitBox.Enabled = false; noGuard.Enabled = false;
            double limit = (double)limitBox.Value; bool guard = !noGuard.Checked;
            ChainStats st = new ChainStats { Started = DateTime.Now, Limit = limit, Guard = guard, PassStarted = passStart };
            for (int i = 0; i < list.Items.Count; i++) if (!list.GetItemChecked(i)) st.NotTicked.Add(list.Items[i].ToString());
            st.Links.AddRange(linkNotes);
            stats = st;
            List<Item> all = new List<Item>(allItems);
            Thread t = new Thread(delegate() { Chain(items, all, limit, guard); }) { IsBackground = true };
            t.Start();
        }

        // ------------------------------------------------------------ turning a ticked part into Defender calls
        const int SplitMaxLooseFiles = 300; // a folder with more loose files than this is scanned whole rather than file by file
        bool bootPending;

        Stage FileStage(string path, Item it, bool boot)
        {
            return new Stage { Key = path, Label = path, Group = it.Text, ItemKey = it.Key, Args = "-Scan -ScanType 3 -File \"" + path + "\"" + (boot ? " -BootSectorScan" : "") };
        }
        Stage DirStage(string path, Item it) { return FileStage(path, it, false); }

        List<Stage> BuildStages(Item it)
        {
            List<Stage> res = new List<Stage>();
            if (it.Kind == "quick")
            {
                // Same first step a Defender Full scan takes.
                res.Add(new Stage { Key = it.Key, Label = "Quick scan (processes, memory, startup, registry)", Group = it.Text, ItemKey = it.Key, Args = "-Scan -ScanType 1" });
                return res;
            }
            if (it.Kind == "rootfiles")
            {
                try
                {
                    foreach (FileInfo f in new DirectoryInfo(it.Path).GetFiles())
                    {
                        res.Add(FileStage(f.FullName, it, bootPending)); // the boot-sector check rides on the first root file
                        bootPending = false;
                    }
                }
                catch (Exception e) { Log("could not list files in " + it.Path + ": " + e.Message); }
                return res;
            }
            // folder: split ONE level down so a heat stop only throws away a small piece instead of e.g. all of C:\Windows
            // User profiles hold most of a PC's data (Downloads, AppData ...), so C:\Users is split three levels deep (user, then its top folders, then e.g. AppData's Local/Roaming); everything else one level.
            bool users = it.Path.EndsWith("\\Users", StringComparison.OrdinalIgnoreCase);
            Expand(it.Path, it, users ? 3 : 1, res);
            return res;
        }

        void Expand(string path, Item it, int depth, List<Stage> res)
        {
            DirectoryInfo di = new DirectoryInfo(path);
            DirectoryInfo[] subs = null; FileInfo[] files = null;
            if (depth > 0) { try { subs = di.GetDirectories(); files = di.GetFiles(); } catch { } }
            if (subs == null || files == null || subs.Length < 2 || files.Length > SplitMaxLooseFiles) { res.Add(DirStage(path, it)); return; }
            foreach (FileInfo f in files) res.Add(FileStage(f.FullName, it, false));
            foreach (DirectoryInfo s in subs)
            {
                if ((s.Attributes & FileAttributes.ReparsePoint) != 0)
                {
                    lock (stats) { stats.Links.Add(s.FullName + "  (link inside a folder; not followed, same as Defender's own scan)"); }
                    continue;
                }
                Expand(s.FullName, it, depth - 1, res);
            }
        }

        void Chain(List<Item> items, List<Item> all, double limit, bool guard)
        {
            DateTime started = DateTime.Now;
            SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED); // no sleeping mid-scan
            string mp = MpCmdRun();
            bootPending = true;
            Log("chain started: " + items.Count + " parts, limit " + limit + " C, guard " + (guard ? "on" : "OFF") + ", " + mp);

            // expand the ticked parts into individual Defender calls (skipping pieces already finished in this pass)
            List<Stage> stages = new List<Stage>();
            Dictionary<string, List<string>> groupKeys = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
            foreach (Item it in items)
            {
                if (stopRequested) break;
                if (Opt.Only != null && !Opt.ItemMayCover(it)) continue; // test run: skip parts that hold none of the targets
                SetStatus("Preparing " + it.Text + " ...");
                List<Stage> part = BuildStages(it);
                List<string> keys = new List<string>();
                foreach (Stage s0 in part) { keys.Add(s0.Key); if (!IsDone(s0.Key) && (Opt.Only == null || Opt.StageCovers(s0.Key))) stages.Add(s0); }
                groupKeys[it.Key] = keys;
                if (keys.Count == 0) MarkDone(it.Key); // nothing to scan in it (e.g. no files in a drive root)
            }
            Log(stages.Count + " scan steps to run.");

            string endReason = "All steps finished.";
            int finished = 0, n = 0;
            HashSet<string> ran = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (Stage sg in stages)
            {
                if (stopRequested || heatTripped) break;
                n++;
                if (guard && !lastOk && !stopRequested) { SetStatus("Temperature feed lost - restoring it before " + sg.Label + " ..."); RepairFeedBetweenSteps(); }
                // let the machine cool before starting the next piece
                int waited = 0;
                while (guard && lastOk && lastC >= limit - CooldownMargin && !stopRequested && !heatTripped)
                {
                    if (waited % 60 == 0) Log("cooling before " + sg.Label + " (now " + lastC.ToString("0.#") + " C, waiting for below " + (limit - CooldownMargin) + ")");
                    SetStatus("Cooling down before " + sg.Label + " ...");
                    Thread.Sleep(5000); waited += 5;
                }
                if (stopRequested || heatTripped) break;

                FolderResult fr = new FolderResult { Path = sg.Label, Group = sg.Group, Start = DateTime.Now, CooledSec = waited };
                lock (stats) { stats.Folders.Add(fr); stats.Current = fr; stats.CoolTotalSec += waited; }
                ran.Add(sg.Key);
                Log("START " + sg.Label);
                SetStatus("Scanning " + sg.Label + "  (step " + n + " of " + stages.Count + ")");
                ProcessStartInfo psi = new ProcessStartInfo(mp, sg.Args);
                psi.CreateNoWindow = true; psi.UseShellExecute = false; psi.RedirectStandardOutput = true;
                try
                {
                    scanProc = Process.Start(psi);
                    // Keep the console text: it is the record of what Defender said about each step.
                    System.Threading.Tasks.Task<string> outTask = scanProc.StandardOutput.ReadToEndAsync();
                    while (!scanProc.WaitForExit(2000)) { if (stopRequested || heatTripped) { CancelDefender(); break; } }
                    scanProc.WaitForExit(15000);
                    int code = scanProc.HasExited ? scanProc.ExitCode : -1;
                    string outText = "";
                    try { if (outTask.Wait(5000)) outText = outTask.Result.Trim(); } catch { }
                    lock (stats) { fr.Output = outText; }
                    if (code != 0 && outText.Length > 0) Log("Defender output for " + sg.Label + ":\r\n" + outText);
                    if (stopRequested || heatTripped)
                    {
                        lock (stats) { fr.End = DateTime.Now; fr.Outcome = "stopped before finishing"; stats.Current = null; }
                        Log("STOPPED during " + sg.Label); break;
                    }
                    bool skipped = code == 0 && outText.IndexOf("was skipped", StringComparison.OrdinalIgnoreCase) >= 0;
                    Log("DONE  " + sg.Label + " (MpCmdRun exit " + code + (code == 2 ? ", threats reported" : skipped ? ", skipped by Defender" : code == 0 ? ", clean" : "") + ")");
                    lock (stats)
                    {
                        fr.End = DateTime.Now; fr.Code = code; stats.Current = null;
                        fr.Outcome = code == 0 ? (skipped ? "skipped by Defender" : "clean") : code == 2 ? "threats reported" : "error (MpCmdRun exit " + code + ")";
                    }
                    if (code == 0 || code == 2)
                    {
                        MarkDone(sg.Key); finished++;
                        List<string> keys;
                        if (groupKeys.TryGetValue(sg.ItemKey, out keys))
                        {
                            bool all2 = true; foreach (string k in keys) if (!IsDone(k)) { all2 = false; break; }
                            if (all2) MarkDone(sg.ItemKey);
                        }
                    }
                }
                catch (Exception e)
                {
                    lock (stats) { fr.End = DateTime.Now; fr.Outcome = "error: " + e.Message; stats.Current = null; }
                    Log("ERROR scanning " + sg.Label + ": " + e.Message);
                }
            }
            SetThreadExecutionState(ES_CONTINUOUS);

            if (heatTripped) endReason = "STOPPED by the heat guard (" + lastLabel + " " + lastC.ToString("0.#") + " C).";
            else if (stopRequested) endReason = "Stopped by you.";

            // steps the chain never reached, and whether the whole pass is now finished
            lock (stats)
            {
                foreach (Stage sg in stages)
                    if (!ran.Contains(sg.Key)) stats.Folders.Add(new FolderResult { Path = sg.Label, Group = sg.Group, Outcome = "not run (chain stopped)" });
                stats.Ended = DateTime.Now; stats.Heat = heatTripped; stats.User = stopRequested && !heatTripped;
                if (stats.TripLabel.Length == 0) { stats.TripLabel = lastLabel; stats.TripC = lastC; }
                int doneItems = 0; foreach (Item it in all) if (IsDone(it.Key)) doneItems++;
                stats.ItemsTotal = all.Count; stats.ItemsDone = doneItems;
                if (doneItems == all.Count && !heatTripped && !stopRequested)
                {
                    stats.PassComplete = true;
                    passOpen = false; lastComplete = DateTime.Now; SaveState();
                    Log("FULL PASS COMPLETE: every part has been scanned.");
                }
            }
            bool detFailed;
            List<Det> dets = Detections(started, out detFailed);
            Log("chain ended: " + endReason + " " + finished + " steps completed. Detections in Defender's history since start: " + (dets.Count == 0 ? (detFailed ? "unknown (query failed)" : "none") : dets.Count + " (see report)"));
            foreach (Det d in dets) Log("DETECTION " + d.Name + " [" + d.Severity + "] " + d.Files);

            string reportText = "", reportPath = "";
            try
            {
                reportText = ReportBuilder.Build(stats, dets, detFailed);
                if (Opt.Run) { Finish(endReason, finished, dets.Count, heatTripped, reportText, ""); return; } // test run: report goes only where the bench asked
                Directory.CreateDirectory(ReportDir);
                reportPath = Path.Combine(ReportDir, "coolscan-report-" + stats.Started.ToString("yyyy-MM-dd-HHmm") + ".txt");
                File.WriteAllText(reportPath, reportText, Encoding.UTF8);
                Log("report written: " + reportPath);
            }
            catch (Exception e) { Log("could not write report: " + e.Message); }
            Finish(endReason, finished, dets.Count, heatTripped, reportText, reportPath);
        }

        // Ask Defender what it logged since the chain started (read-only).
        static List<Det> Detections(DateTime since, out bool failed)
        {
            List<Det> res = new List<Det>(); failed = false;
            try
            {
                // name | severity | status | files ; joined with Get-MpThreat so we get the threat's name, not just an ID
                string cmd = "$t=@{}; Get-MpThreat | ForEach-Object { $t[[string]$_.ThreatID]=$_ }; " +
                             "Get-MpThreatDetection | Where-Object { $_.InitialDetectionTime -ge [datetime]'" + since.ToString("yyyy-MM-ddTHH:mm:ss") + "' } | ForEach-Object { " +
                             "$x=$t[[string]$_.ThreatID]; $n=''; $s=0; if($x){$n=$x.ThreatName; $s=$x.SeverityID}; " +
                             "$n + '|' + $s + '|' + $_.ThreatStatusID + '|' + (($_.Resources | ForEach-Object { $_ -replace '^file:_','' }) -join ';') }";
                string enc = Convert.ToBase64String(Encoding.Unicode.GetBytes(cmd));
                ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -EncodedCommand " + enc);
                psi.CreateNoWindow = true; psi.UseShellExecute = false; psi.RedirectStandardOutput = true;
                using (Process p = Process.Start(psi))
                {
                    string o = p.StandardOutput.ReadToEnd();
                    if (!p.WaitForExit(30000)) { failed = true; return res; }
                    if (p.ExitCode != 0) failed = true;
                    foreach (string ln in o.Split(new char[] { '\n' }, StringSplitOptions.RemoveEmptyEntries))
                    {
                        string[] parts = ln.Trim().Split(new char[] { '|' }, 4);
                        if (parts.Length < 4) continue;
                        Det d = new Det { Name = parts[0], Files = parts[3] };
                        int.TryParse(parts[1], out d.Severity); int.TryParse(parts[2], out d.Status);
                        res.Add(d);
                    }
                }
            }
            catch { failed = true; }
            return res;
        }

        void Finish(string reason, int done, int detections, bool hot, string reportText, string reportPath)
        {
            if (Opt.Run)
            {
                // Test-bench run: no windows, no sounds. Report copy + exit code are the result.
                try { if (Opt.Report != null && reportText.Length > 0) File.WriteAllText(Opt.Report, reportText, Encoding.UTF8); } catch { }
                int code = hot ? 3 : stopRequested ? 4 : detections > 0 ? 2 : 0;
                if (code == 0 && stats != null) foreach (FolderResult f in stats.Folders) if (f.Outcome.StartsWith("error")) { code = 1; break; }
                Log("test run finished, exit code " + code);
                tray.Visible = false;
                Environment.Exit(code);
            }
            BeginInvoke((MethodInvoker)delegate
            {
                if (reportPath.Length > 0) { lastReportPath = reportPath; reportBtn.Enabled = true; }
                running = false;
                startBtn.Enabled = true; stopBtn.Enabled = false; list.Enabled = true; limitBox.Enabled = true; noGuard.Enabled = true;
                statusLbl.Text = reason;
                string body = reason + " " + done + " folder(s) done. " + (detections > 0 ? detections + " detection(s) - open the report." : "No detections.");
                tray.BalloonTipTitle = hot ? "CoolScan: stopped, too hot" : "CoolScan finished";
                tray.BalloonTipText = body; tray.BalloonTipIcon = hot ? ToolTipIcon.Warning : ToolTipIcon.Info;
                tray.ShowBalloonTip(15000);
                (hot ? SystemSounds.Hand : SystemSounds.Exclamation).Play();
                Text = "CoolScan - " + (hot ? "STOPPED (heat)" : "finished");
                FillList();
                if (reportText.Length > 0) new ReportForm(reportText, ReportDir).Show();
            });
        }
    }

    // Command-line switches used by the test bench. Normal use passes none of them.
    static class Opt
    {
        public static string Plan, Report, State, Log, Feed;
        public static HashSet<string> Only;  // /only <file>: one target path per line; only steps covering them run
        public static bool Run, FeedCheck;
        public static int Limit;
        public static void Parse(string[] a)
        {
            for (int i = 0; i < a.Length; i++)
            {
                string k = a[i].ToLowerInvariant(); string v = i + 1 < a.Length ? a[i + 1] : null;
                if (k == "/plan") { Plan = v; i++; }
                else if (k == "/report") { Report = v; i++; }
                else if (k == "/state") { State = v; i++; }
                else if (k == "/log") { Log = v; i++; }
                else if (k == "/feed") { Feed = v; i++; }
                else if (k == "/limit") { int.TryParse(v, out Limit); i++; }
                else if (k == "/only") { Only = new HashSet<string>(StringComparer.OrdinalIgnoreCase); foreach (string l in File.ReadAllLines(v)) if (l.Trim().Length > 0) Only.Add(l.Trim().TrimEnd('\\')); i++; }
                else if (k == "/run") Run = true;
                else if (k == "/feedcheck") FeedCheck = true;
            }
        }
        static bool Under(string target, string folder) { return target.StartsWith(folder.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase); }
        public static bool StageCovers(string key)
        {
            if (Only.Contains(key.TrimEnd('\\'))) return true;
            foreach (string t in Only) if (Under(t, key)) return true;
            return false;
        }
        public static bool ItemMayCover(Item it)
        {
            if (it.Kind == "quick") return Only.Contains("[quick scan]");
            foreach (string t in Only)
            {
                if (it.Kind == "rootfiles") { string d = Path.GetDirectoryName(t); if (d != null && d.TrimEnd('\\').Equals(it.Path.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return true; }
                else if (t.Equals(it.Path.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase) || Under(t, it.Path)) return true;
            }
            return false;
        }
    }

    static class Program
    {
        [STAThread]
        static void Main(string[] args)
        {
            Opt.Parse(args);
            if (Opt.Feed != null) Hwinfo.MapName = Opt.Feed;
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (Opt.Plan != null) { try { new MainForm().DumpPlan(Opt.Plan); } catch (Exception e) { File.WriteAllText(Opt.Plan + ".error.txt", e.ToString()); Environment.Exit(1); } Environment.Exit(0); }
            Application.Run(new MainForm());
        }
    }
}
