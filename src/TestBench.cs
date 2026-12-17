// Test Bench launcher: starts the local bench server (elevated, hidden) if it is not already up,
// then opens the bench in the normal (non-elevated) browser.
using System;
using System.Diagnostics;
using System.IO;
using System.Net.Sockets;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

static class TestBench
{
    static string AppDir { get { return AppDomain.CurrentDomain.BaseDirectory; } }
    static string DataDir { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "TestBench"); } }
    static string ServerJson { get { return Path.Combine(DataDir, "server.json"); } }

    [STAThread]
    static void Main()
    {
        try
        {
            Directory.CreateDirectory(DataDir);
            int port; string token; int pid;
            if (!ReadServer(out port, out token, out pid) || !Alive(pid) || !Listening(port))
            {
                try { File.Delete(ServerJson); } catch { }
                string server = Path.Combine(AppDir, "server.ps1");
                if (!File.Exists(server)) { MessageBox.Show("server.ps1 is missing from " + AppDir + ". Reinstall Test Bench.", "Test Bench"); return; }
                ProcessStartInfo psi = new ProcessStartInfo("powershell.exe",
                    "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + server + "\" -DataDir \"" + DataDir + "\"");
                psi.CreateNoWindow = true; psi.UseShellExecute = false; psi.WorkingDirectory = AppDir;
                Process p = Process.Start(psi);
                DateTime until = DateTime.Now.AddSeconds(20);
                bool up = false;
                while (DateTime.Now < until)
                {
                    Thread.Sleep(250);
                    if (ReadServer(out port, out token, out pid) && pid == p.Id && Listening(port)) { up = true; break; }
                    if (p.HasExited) break;
                }
                if (!up) { MessageBox.Show("The bench server did not start. Its log is in " + Path.Combine(DataDir, "server-log.txt") + ".", "Test Bench"); return; }
            }
            // explorer.exe hands the address to the user's default browser without our admin rights
            Process.Start("explorer.exe", "\"http://127.0.0.1:" + port + "/?t=" + token + "\"");
        }
        catch (Exception e) { MessageBox.Show("Test Bench could not start: " + e.Message, "Test Bench"); }
    }

    static bool ReadServer(out int port, out string token, out int pid)
    {
        port = 0; token = null; pid = 0;
        try
        {
            if (!File.Exists(ServerJson)) return false;
            string j = File.ReadAllText(ServerJson);
            Match mp = Regex.Match(j, "\"port\"\\s*:\\s*(\\d+)"), mt = Regex.Match(j, "\"token\"\\s*:\\s*\"(\\w+)\""), mi = Regex.Match(j, "\"pid\"\\s*:\\s*(\\d+)");
            if (!mp.Success || !mt.Success || !mi.Success) return false;
            port = int.Parse(mp.Groups[1].Value); token = mt.Groups[1].Value; pid = int.Parse(mi.Groups[1].Value);
            return true;
        }
        catch { return false; }
    }
    static bool Alive(int pid) { try { return !Process.GetProcessById(pid).HasExited; } catch { return false; } }
    static bool Listening(int port)
    {
        try { using (TcpClient c = new TcpClient()) { IAsyncResult r = c.BeginConnect("127.0.0.1", port, null, null); bool ok = r.AsyncWaitHandle.WaitOne(500) && c.Connected; return ok; } }
        catch { return false; }
    }
}
