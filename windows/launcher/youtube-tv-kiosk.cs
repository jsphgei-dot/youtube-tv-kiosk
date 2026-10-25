// Steam shortcut target for the YouTube TV kiosk. Steam's "Add a Non-Steam
// Game" picker only accepts .exe files, so this tiny launcher runs
// youtube-tv-kiosk.ps1 (next to it) with Windows PowerShell, hidden, passing
// through any launch options (e.g. -NoAntiMicroX or -AntiMicroX "C:\path\to\antimicrox.exe").
//
// It waits for the script so Steam shows the game as running until the kiosk
// closes, and puts the script (and so Brave, which it starts) in a job object
// that's killed when this process ends, so Steam's "Stop" closes everything.
//
// Build with build-launcher.cmd (uses the C# compiler built into Windows).
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

static class Launcher
{
    [StructLayout(LayoutKind.Sequential)]
    struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct IO_COUNTERS
    {
        public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount;
        public ulong ReadTransferCount, WriteTransferCount, OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    const int JobObjectExtendedLimitInformation = 9;
    const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr CreateJobObject(IntPtr lpJobAttributes, string lpName);

    [DllImport("kernel32.dll")]
    static extern bool SetInformationJobObject(IntPtr hJob, int infoClass,
        ref JOBOBJECT_EXTENDED_LIMIT_INFORMATION info, uint cbInfo);

    [DllImport("kernel32.dll")]
    static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);

    // Quotes one argument the way CommandLineToArgvW expects, so paths with
    // spaces from Steam's launch options reach the script intact.
    static string Quote(string arg)
    {
        if (arg.Length > 0 && arg.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return arg;
        var sb = new StringBuilder("\"");
        int backslashes = 0;
        foreach (char c in arg)
        {
            if (c == '\\') { backslashes++; continue; }
            if (c == '"') sb.Append('\\', backslashes * 2 + 1);
            else sb.Append('\\', backslashes);
            backslashes = 0;
            sb.Append(c);
        }
        sb.Append('\\', backslashes * 2);
        return sb.Append('"').ToString();
    }

    [STAThread]
    static int Main(string[] args)
    {
        string dir = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(dir, "youtube-tv-kiosk.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("youtube-tv-kiosk.ps1 was not found next to this launcher:\n" + dir,
                "YouTube TV Kiosk", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }

        var cmd = new StringBuilder("-NoProfile -ExecutionPolicy Bypass -File ");
        cmd.Append(Quote(script));
        foreach (string a in args) cmd.Append(' ').Append(Quote(a));

        var psi = new ProcessStartInfo
        {
            FileName = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
            Arguments = cmd.ToString(),
            WorkingDirectory = dir,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardError = true
        };

        // Job handle is deliberately never closed: Windows closes it when this
        // process exits (normally or killed by Steam), which kills the job.
        IntPtr job = CreateJobObject(IntPtr.Zero, null);
        var limits = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
        limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        SetInformationJobObject(job, JobObjectExtendedLimitInformation, ref limits,
            (uint)Marshal.SizeOf(typeof(JOBOBJECT_EXTENDED_LIMIT_INFORMATION)));

        using (Process ps = Process.Start(psi))
        {
            AssignProcessToJobObject(job, ps.Handle);
            string errors = ps.StandardError.ReadToEnd();
            ps.WaitForExit();
            // The script failing before Brave starts would otherwise be
            // invisible, since nothing here has a window.
            if (ps.ExitCode != 0 && errors.Trim().Length > 0)
            {
                MessageBox.Show(errors.Trim(), "YouTube TV Kiosk failed to start",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            return ps.ExitCode;
        }
    }
}
