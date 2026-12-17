// CoolScan - heat-guarded, folder-by-folder Microsoft Defender custom scans.
// Built for ONE machine (see README). C# 5 / .NET Framework 4, compiled with the
// csc.exe that ships with Windows - no SDK required.
//
// Method (the whole app is these four ideas stitched together):
//   1. Scan one folder at a time with Defender's own MpCmdRun.exe (custom scan, report-only).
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
        const string MapName = "Global\\HWiNFO_SENS_SM2";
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
                        bool cpu = l.StartsWith("core ") || l.StartsWith("cpu");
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

    // ---------------------------------------------------------------- main window
    class MainForm : Form
    {
        static readonly string AppDir = AppDomain.CurrentDomain.BaseDirectory;
        static readonly string LogFile = Path.Combine(AppDir, "coolscan-log.txt");
        static readonly string StateFile = Path.Combine(AppDir, "coolscan-state.txt");
        const string HwinfoExe = @"C:\Program Files\HWiNFO64\HWiNFO64.EXE";
        const int FreshDays = 30;
        const int CooldownMargin = 10; // wait for temps to fall this far below the limit between folders

        CheckedListBox list = new CheckedListBox();
        NumericUpDown limitBox = new NumericUpDown();
        CheckBox noGuard = new CheckBox();
        Button startBtn = new Button(), stopBtn = new Button(), hwBtn = new Button();
        Label tempLbl = new Label(), statusLbl = new Label();
        TextBox logBox = new TextBox();
        NotifyIcon tray = new NotifyIcon();
        System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer();

        Dictionary<string, DateTime> state = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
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

            Label h = new Label { Text = "Folders to scan (ticked = not scanned in the last " + FreshDays + " days):", Left = 12, Top = 10, Width = 700 };
            list.Left = 12; list.Top = 32; list.Width = 716; list.Height = 190; list.CheckOnClick = true;
            Label l1 = new Label { Text = "Non-CPU stop (C):", Left = 12, Top = 234, Width = 100 };
            limitBox.Left = 112; limitBox.Top = 230; limitBox.Width = 55; limitBox.Minimum = 50; limitBox.Maximum = 110; limitBox.Value = 90;
            noGuard.Text = "Run WITHOUT the temperature guard"; noGuard.Left = 190; noGuard.Top = 232; noGuard.Width = 260;
            hwBtn.Text = "Open HWiNFO"; hwBtn.Left = 470; hwBtn.Top = 228; hwBtn.Width = 120; hwBtn.Click += delegate { EnsureHwinfo(true); };
            startBtn.Text = "Start scan"; startBtn.Left = 12; startBtn.Top = 266; startBtn.Width = 120; startBtn.Height = 30; startBtn.Click += delegate { Start(); };
            stopBtn.Text = "Stop"; stopBtn.Left = 140; stopBtn.Top = 266; stopBtn.Width = 90; stopBtn.Height = 30; stopBtn.Enabled = false;
            stopBtn.Click += delegate { stopRequested = true; Log("stop requested by user"); CancelDefender(); };
            tempLbl.Left = 12; tempLbl.Top = 306; tempLbl.Width = 716; tempLbl.Text = "Temperature: -";
            statusLbl.Left = 12; statusLbl.Top = 328; statusLbl.Width = 716; statusLbl.Text = "Idle.";
            logBox.Left = 12; logBox.Top = 354; logBox.Width = 716; logBox.Height = 240; logBox.Multiline = true;
            logBox.ReadOnly = true; logBox.ScrollBars = ScrollBars.Vertical; logBox.Font = new Font("Consolas", 9f);
            Controls.AddRange(new Control[] { h, list, l1, limitBox, noGuard, hwBtn, startBtn, stopBtn, tempLbl, statusLbl, logBox });

            tray.Icon = Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); tray.Text = "CoolScan"; tray.Visible = true;

            poll.Interval = 5000; poll.Tick += delegate { Poll(); }; poll.Start();
            Shown += delegate { LoadState(); FillList(); EnsureHwinfo(false); Poll(); };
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

        void LoadState()
        {
            try
            {
                if (!File.Exists(StateFile)) return;
                foreach (string ln in File.ReadAllLines(StateFile))
                {
                    int i = ln.LastIndexOf('|'); DateTime d;
                    if (i > 0 && DateTime.TryParse(ln.Substring(i + 1), out d)) state[ln.Substring(0, i)] = d;
                }
            }
            catch { }
        }
        void SaveDone(string folder)
        {
            lock (state)
            {
                state[folder] = DateTime.Now;
                List<string> lines = new List<string>();
                foreach (KeyValuePair<string, DateTime> kv in state) lines.Add(kv.Key + "|" + kv.Value.ToString("yyyy-MM-dd"));
                try { File.WriteAllLines(StateFile, lines.ToArray()); } catch { }
            }
        }

        static readonly string[] SkipNames = { "System Volume Information", "$Recycle.Bin", "Recovery", "$WinREAgent", "$SysReset", "$Windows.~WS", "Config.Msi", "Documents and Settings" };

        void FillList()
        {
            list.Items.Clear();
            foreach (DriveInfo d in DriveInfo.GetDrives())
            {
                if (d.DriveType != DriveType.Fixed || !d.IsReady) continue;
                DirectoryInfo[] dirs;
                try { dirs = d.RootDirectory.GetDirectories(); } catch { continue; }
                Array.Sort(dirs, delegate(DirectoryInfo a, DirectoryInfo b) { return string.Compare(a.Name, b.Name, true); });
                foreach (DirectoryInfo di in dirs)
                {
                    if (Array.IndexOf(SkipNames, di.Name) >= 0) continue;
                    if ((di.Attributes & FileAttributes.ReparsePoint) != 0) continue; // junctions/links
                    DateTime done; bool fresh = state.TryGetValue(di.FullName, out done) && (DateTime.Now - done).TotalDays < FreshDays;
                    list.Items.Add(di.FullName, !fresh);
                }
            }
            Log("Loaded " + list.Items.Count + " folders. Files sitting directly in a drive root are not covered by folder scans.");
        }

        // ------------------------------------------------------------ HWiNFO
        void EnsureHwinfo(bool force)
        {
            if (Process.GetProcessesByName("HWiNFO64").Length > 0)
            {
                if (force) Log("HWiNFO is already running.");
                return;
            }
            if (!File.Exists(HwinfoExe)) { Log("HWiNFO not found at " + HwinfoExe); return; }
            try
            {
                // On-demand start through the existing elevated \HWiNFO scheduled task (no logon trigger, so it never
                // autostarts at boot). CoolScan is already admin, so this needs no extra prompt.
                ProcessStartInfo psi = new ProcessStartInfo("schtasks.exe", "/run /tn HWiNFO") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
                Process p = Process.Start(psi);
                p.WaitForExit(10000);
                if (p.HasExited && p.ExitCode == 0) { Log("Started HWiNFO via its elevated task; the guard comes online once its Sensors window is open and Shared Memory Support is on."); return; }
                Process.Start(new ProcessStartInfo(HwinfoExe) { UseShellExecute = true, WorkingDirectory = Path.GetDirectoryName(HwinfoExe) });
                Log("HWiNFO task not available; started HWiNFO directly.");
            }
            catch (Exception e) { Log("Could not start HWiNFO: " + e.Message); }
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
                    heatTripped = true;
                    Log("HOT: " + r.WorstLabel + " = " + r.WorstC.ToString("0.#") + " C for two readings; cancelling scan");
                    CancelDefender();
                }
            }
            else tempLbl.Text = "Temperature: unavailable (" + r.Problem + ")";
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
            List<string> folders = new List<string>();
            foreach (object o in list.CheckedItems) folders.Add((string)o);
            if (folders.Count == 0) { MessageBox.Show("Tick at least one folder."); return; }
            if (!noGuard.Checked && !lastOk)
            {
                MessageBox.Show("No temperature reading yet (" + "HWiNFO sensors must be running).\r\n\r\nUse 'Open HWiNFO', wait for a reading, or tick 'Run WITHOUT the temperature guard'.", "CoolScan");
                return;
            }
            stopRequested = false; heatTripped = false; hotStreak = 0; running = true;
            startBtn.Enabled = false; stopBtn.Enabled = true; list.Enabled = false; limitBox.Enabled = false; noGuard.Enabled = false;
            double limit = (double)limitBox.Value; bool guard = !noGuard.Checked;
            Thread t = new Thread(delegate() { Chain(folders, limit, guard); }) { IsBackground = true };
            t.Start();
        }

        void Chain(List<string> folders, double limit, bool guard)
        {
            DateTime started = DateTime.Now;
            SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED); // no sleeping mid-scan
            string mp = MpCmdRun();
            Log("chain started: " + folders.Count + " folders, limit " + limit + " C, guard " + (guard ? "on" : "OFF") + ", " + mp);
            string endReason = "All folders finished.";
            int done = 0, withThreats = 0;
            foreach (string f in folders)
            {
                if (stopRequested || heatTripped) break;
                // let the machine cool before starting the next piece
                int waited = 0;
                while (guard && lastOk && lastC >= limit - CooldownMargin && !stopRequested && !heatTripped)
                {
                    if (waited % 60 == 0) Log("cooling before " + f + " (now " + lastC.ToString("0.#") + " C, waiting for below " + (limit - CooldownMargin) + ")");
                    SetStatus("Cooling down before " + f + " ...");
                    Thread.Sleep(5000); waited += 5;
                }
                if (stopRequested || heatTripped) break;

                Log("START " + f);
                SetStatus("Scanning " + f + "  (" + (done + 1) + " of " + folders.Count + ")");
                ProcessStartInfo psi = new ProcessStartInfo(mp, "-Scan -ScanType 3 -File \"" + f + "\" -DisableRemediation");
                psi.CreateNoWindow = true; psi.UseShellExecute = false; psi.RedirectStandardOutput = true;
                try
                {
                    scanProc = Process.Start(psi);
                    scanProc.OutputDataReceived += delegate { };
                    scanProc.StandardOutput.ReadToEndAsync(); // drain; results come from Defender's own log
                    while (!scanProc.WaitForExit(2000)) { if (stopRequested || heatTripped) { CancelDefender(); break; } }
                    scanProc.WaitForExit(15000);
                    int code = scanProc.HasExited ? scanProc.ExitCode : -1;
                    if (stopRequested || heatTripped) { Log("STOPPED during " + f); break; }
                    Log("DONE  " + f + " (MpCmdRun exit " + code + (code == 2 ? ", threats reported" : code == 0 ? ", clean" : "") + ")");
                    if (code == 0 || code == 2) { SaveDone(f); done++; if (code == 2) withThreats++; }
                }
                catch (Exception e) { Log("ERROR scanning " + f + ": " + e.Message); }
            }
            SetThreadExecutionState(ES_CONTINUOUS);

            if (heatTripped) endReason = "STOPPED by the heat guard (" + lastLabel + " " + lastC.ToString("0.#") + " C).";
            else if (stopRequested) endReason = "Stopped by you.";
            string det = Detections(started);
            Log("chain ended: " + endReason + " " + done + " folders completed. Detections since start: " + (det.Length == 0 ? "none" : "\r\n" + det));
            Finish(endReason, done, det.Length == 0 ? 0 : det.Split('\n').Length, heatTripped);
        }

        // Ask Defender what it logged since the chain started (read-only).
        static string Detections(DateTime since)
        {
            try
            {
                string cmd = "Get-MpThreatDetection | Where-Object { $_.InitialDetectionTime -ge [datetime]'" + since.ToString("yyyy-MM-ddTHH:mm:ss") +
                             "' } | ForEach-Object { 'ThreatID ' + $_.ThreatID + ' : ' + ($_.Resources -join '; ') }";
                string enc = Convert.ToBase64String(Encoding.Unicode.GetBytes(cmd));
                ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -EncodedCommand " + enc);
                psi.CreateNoWindow = true; psi.UseShellExecute = false; psi.RedirectStandardOutput = true;
                using (Process p = Process.Start(psi)) { string o = p.StandardOutput.ReadToEnd(); p.WaitForExit(30000); return o.Trim(); }
            }
            catch { return ""; }
        }

        void Finish(string reason, int done, int detections, bool hot)
        {
            BeginInvoke((MethodInvoker)delegate
            {
                running = false;
                startBtn.Enabled = true; stopBtn.Enabled = false; list.Enabled = true; limitBox.Enabled = true; noGuard.Enabled = true;
                statusLbl.Text = reason;
                string body = reason + " " + done + " folder(s) done. " + (detections > 0 ? detections + " detection line(s) - see the log." : "No detections.");
                tray.BalloonTipTitle = hot ? "CoolScan: stopped, too hot" : "CoolScan finished";
                tray.BalloonTipText = body; tray.BalloonTipIcon = hot ? ToolTipIcon.Warning : ToolTipIcon.Info;
                tray.ShowBalloonTip(15000);
                (hot ? SystemSounds.Hand : SystemSounds.Exclamation).Play();
                Text = "CoolScan - " + (hot ? "STOPPED (heat)" : "finished");
                FillList();
            });
        }
    }

    static class Program
    {
        [STAThread]
        static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }
    }
}
