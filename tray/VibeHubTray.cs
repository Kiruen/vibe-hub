using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace VibeHubTray
{
    static class Program
    {
        private const string RunRegKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string RunValueName = "VibeHubTray";

        public static string BridgeDir;
        public static int Port = 17880;
        public static string NodeExe = @"C:\Program Files\nodejs\node.exe";
        public static bool Headless = false;

        private static Mutex _mutex;

        [STAThread]
        static void Main(string[] args)
        {
            ParseArgs(args);

            if (string.IsNullOrEmpty(BridgeDir))
            {
                BridgeDir = ResolveDefaultBridgeDir();
            }
            if (!File.Exists(NodeExe))
            {
                string fromPath = FindInPath("node.exe");
                if (!string.IsNullOrEmpty(fromPath)) NodeExe = fromPath;
            }

            string mutexName = Headless
                ? string.Format(@"Local\VibeHubWatchdog_{0}", Port)
                : string.Format(@"Local\VibeHubTray_{0}", Port);

            bool createdNew;
            _mutex = new Mutex(true, mutexName, out createdNew);
            if (!createdNew)
            {
                return;
            }

            try
            {
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);

                var supervisor = new BridgeSupervisor(BridgeDir, Port, NodeExe);
                if (Headless)
                {
                    supervisor.StartWatchdog();
                    var wait = new ManualResetEvent(false);
                    AppDomain.CurrentDomain.ProcessExit += (s, e) => wait.Set();
                    wait.WaitOne();
                    supervisor.Dispose();
                }
                else
                {
                    using (var ctx = new TrayAppContext(supervisor, BridgeDir, Port))
                    {
                        Application.Run(ctx);
                    }
                }
            }
            finally
            {
                try { _mutex.ReleaseMutex(); } catch { }
                _mutex.Dispose();
            }
        }

        private static void ParseArgs(string[] args)
        {
            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i];
                if ((a == "--bridge-dir" || a == "-d") && i + 1 < args.Length)
                {
                    BridgeDir = args[++i].Trim('"');
                }
                else if ((a == "--port" || a == "-p") && i + 1 < args.Length)
                {
                    int p;
                    if (int.TryParse(args[++i], out p) && p > 0 && p < 65536) Port = p;
                }
                else if ((a == "--node" || a == "-n") && i + 1 < args.Length)
                {
                    NodeExe = args[++i].Trim('"');
                }
                else if (a == "--headless" || a == "--watchdog")
                {
                    Headless = true;
                }
            }
        }

        private static string ResolveDefaultBridgeDir()
        {
            string exeDir = AppDomain.CurrentDomain.BaseDirectory;
            string[] candidates = new string[]
            {
                exeDir,
                Path.Combine(exeDir, "bridge"),
                Path.GetFullPath(Path.Combine(exeDir, "..", "bridge")),
                @"C:\VibeHubBridge",
                Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "VibeHubBridge")
            };
            foreach (string c in candidates)
            {
                if (File.Exists(Path.Combine(c, "index.mjs"))) return c;
            }
            return exeDir;
        }

        private static string FindInPath(string fileName)
        {
            try
            {
                string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
                foreach (string dir in pathEnv.Split(';'))
                {
                    if (string.IsNullOrWhiteSpace(dir)) continue;
                    string candidate = Path.Combine(dir.Trim(), fileName);
                    if (File.Exists(candidate)) return candidate;
                }
            }
            catch { }
            return null;
        }

        public static bool IsAutoStartEnabled()
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunRegKey, false))
                {
                    if (key == null) return false;
                    object val = key.GetValue(RunValueName);
                    return val != null && val.ToString().Length > 0;
                }
            }
            catch { return false; }
        }

        public static void SetAutoStart(bool enabled)
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RunRegKey, true))
                {
                    if (key == null) return;
                    if (enabled)
                    {
                        string exe = Application.ExecutablePath;
                        string cmd = string.Format("\"{0}\" --bridge-dir \"{1}\" --port {2}", exe, BridgeDir, Port);
                        key.SetValue(RunValueName, cmd, RegistryValueKind.String);
                    }
                    else
                    {
                        key.DeleteValue(RunValueName, false);
                    }
                }
            }
            catch { }
        }
    }

    sealed class HealthSnapshot
    {
        public bool Online;
        public bool RelayConnected;
        public string HostName = "";
        public int Projects;
        public int Threads;
        public int Messages;
        public int UptimeSec;
    }

    sealed class BridgeSupervisor : IDisposable
    {
        private readonly string _bridgeDir;
        private readonly int _port;
        private readonly string _nodeExe;
        private readonly object _lock = new object();
        private System.Threading.Timer _timer;
        private Process _child;
        private int _backoffSec = 3;
        private DateTime _nextRestartAt = DateTime.MinValue;
        private bool _disposed;

        public bool UserStopped { get; private set; }
        public HealthSnapshot LastHealth { get; private set; }
        public event Action<HealthSnapshot, bool> StatusChanged;

        public BridgeSupervisor(string bridgeDir, int port, string nodeExe)
        {
            _bridgeDir = bridgeDir;
            _port = port;
            _nodeExe = nodeExe;
            LastHealth = new HealthSnapshot();
            SystemEvents.PowerModeChanged += OnPowerModeChanged;
        }

        public void StartWatchdog()
        {
            _timer = new System.Threading.Timer(Tick, null, 0, 4000);
        }

        private void OnPowerModeChanged(object sender, PowerModeChangedEventArgs e)
        {
            if (e.Mode == PowerModes.Resume)
            {
                Log("System resumed from sleep/hibernate; triggering immediate bridge check.");
                _nextRestartAt = DateTime.MinValue;
                _backoffSec = 2;
                if (_timer != null) _timer.Change(1000, 4000);
            }
        }

        private int _checking;
        private int _failedPid;
        private int _failures;
        private const int FailureLimit = 3;

        private void Tick(object state)
        {
            if (_disposed || Interlocked.Exchange(ref _checking, 1) != 0) return;
            try
            {
                lock (_lock)
                {
                    if (_disposed) return;
                    HealthSnapshot h = CheckHealth();
                    if (h.Online)
                    {
                        ReportHealthy(h);
                        return;
                    }
                    LastHealth = h;
                    Notify(h);
                    if (UserStopped || DateTime.UtcNow < _nextRestartAt) return;

                    // The tray and the headless watchdog may run in different sessions.
                    using (var gate = new Mutex(false, @"Global\VibeHubRecovery_" + _port))
                    {
                        try { if (!gate.WaitOne(0)) return; }
                        catch (AbandonedMutexException) { }
                        try { RecoverLocked(); }
                        finally { gate.ReleaseMutex(); }
                    }
                }
            }
            catch (Exception ex) { Log("Watchdog check failed: " + ex.Message); }
            finally { Interlocked.Exchange(ref _checking, 0); }
        }

        private void ReportHealthy(HealthSnapshot h)
        {
            if (_failures > 0) Log("Bridge healthy again after " + _failures + " failed probes");
            _failures = 0;
            _backoffSec = 3;
            _nextRestartAt = DateTime.MinValue;
            LastHealth = h;
            Notify(h);
        }

        private void RecoverLocked()
        {
            int pid = FindBridgePid();
            if (pid < 0) return; // Discovery failed. Never start a competing process.
            if (pid != _failedPid)
            {
                _failedPid = pid;
                _failures = 0;
            }
            if (pid > 0)
            {
                ++_failures;
                Log(string.Format("Health failed PID={0} probe={1}/{2}", pid, _failures, FailureLimit));
                if (_failures < FailureLimit) return;
            }
            var last = CheckHealth();
            if (last.Online) { ReportHealthy(last); return; }
            if (UserStopped || _disposed) return;
            if (pid > 0)
            {
                using (var process = Process.GetProcessById(pid))
                {
                    if (process.StartTime.ToUniversalTime() > DateTime.UtcNow.AddSeconds(-30)) return;
                    if (process.HasExited || UserStopped) return;
                    Log("Restarting unresponsive Bridge PID=" + pid);
                    process.Kill();
                    if (!process.WaitForExit(5000)) return;
                }
                ClearPidFile();
                if (_child != null) { try { _child.Dispose(); } catch { } _child = null; }
            }
            if (UserStopped || _disposed) return;
            _failures = 0;
            StartBridgeProcessLocked();
            _nextRestartAt = DateTime.UtcNow.AddSeconds(_backoffSec);
            _backoffSec = Math.Min(_backoffSec * 2, 15);
        }

        public void RestartNow()
        {
            UserStopped = false;
            _backoffSec = 3;
            _nextRestartAt = DateTime.MinValue;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                lock (_lock)
                {
                    StopOwnedAndMatchingProcessesLocked();
                    Thread.Sleep(400);
                    StartBridgeProcessLocked();
                }
                Thread.Sleep(1500);
                HealthSnapshot h = CheckHealth();
                LastHealth = h;
                Notify(h);
            });
        }

        public void StartNow()
        {
            UserStopped = false;
            _backoffSec = 3;
            _nextRestartAt = DateTime.MinValue;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                lock (_lock)
                {
                    if (!CheckHealth().Online && FindBridgePid() == 0)
                    {
                        StartBridgeProcessLocked();
                    }
                }
                Thread.Sleep(1500);
                HealthSnapshot h = CheckHealth();
                LastHealth = h;
                Notify(h);
            });
        }

        public void StopNow()
        {
            UserStopped = true;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                lock (_lock)
                {
                    StopOwnedAndMatchingProcessesLocked();
                }
                var h = new HealthSnapshot();
                LastHealth = h;
                Notify(h);
            });
        }

        private void StartBridgeProcessLocked()
        {
            string entry = Path.Combine(_bridgeDir, "index.mjs");
            if (!File.Exists(entry))
            {
                Log("Cannot start bridge: missing " + entry);
                return;
            }
            if (!File.Exists(_nodeExe))
            {
                Log("Cannot start bridge: missing node executable " + _nodeExe);
                return;
            }

            string envPath = Path.Combine(_bridgeDir, ".env");
            string args = File.Exists(envPath)
                ? string.Format("--env-file=\"{0}\" \"{1}\"", envPath, entry)
                : string.Format("\"{0}\"", entry);

            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = _nodeExe,
                    Arguments = args,
                    WorkingDirectory = _bridgeDir,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };
                var proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
                string logOut = Path.Combine(_bridgeDir, "local-bridge.log");
                string logErr = Path.Combine(_bridgeDir, "local-bridge.err.log");
                proc.OutputDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data)) AppendLog(logOut, e.Data); };
                proc.ErrorDataReceived += (s, e) => { if (!string.IsNullOrEmpty(e.Data)) AppendLog(logErr, e.Data); };
                proc.Exited += (s, e) =>
                {
                    int code = -1;
                    try { code = proc.ExitCode; } catch { }
                    Log("Bridge process exited with code " + code);
                };
                proc.Start();
                proc.BeginOutputReadLine();
                proc.BeginErrorReadLine();
                _child = proc;
                WritePidFile(proc.Id);
                Log("Started bridge PID=" + proc.Id + " dir=" + _bridgeDir);
            }
            catch (Exception ex)
            {
                Log("Failed to start bridge: " + ex.Message);
            }
        }

        private void StopOwnedAndMatchingProcessesLocked()
        {
            if (_child != null)
            {
                try
                {
                    if (!_child.HasExited)
                    {
                        KillTree(_child.Id);
                    }
                }
                catch { }
                try { _child.Dispose(); } catch { }
                _child = null;
            }
            int detached = FindBridgePid();
            if (detached > 0) KillTree(detached);
            Log("Stopped bridge processes for " + _bridgeDir);
        }

        private static void KillTree(int pid)
        {
            try
            {
                var psi = new ProcessStartInfo("taskkill.exe", string.Format("/T /F /PID {0}", pid))
                {
                    UseShellExecute = false,
                    CreateNoWindow = true
                };
                using (var p = Process.Start(psi))
                {
                    if (p != null) p.WaitForExit(4000);
                }
            }
            catch { }
        }

        private string PidFilePath { get { return Path.Combine(_bridgeDir, ".bridge.pid"); } }

        private void WritePidFile(int pid)
        {
            try
            {
                long startTicks = 0;
                try
                {
                    using (var p = Process.GetProcessById(pid))
                    {
                        if (!p.HasExited) startTicks = p.StartTime.ToUniversalTime().Ticks;
                    }
                }
                catch { }
                File.WriteAllText(PidFilePath, pid + ":" + startTicks, Encoding.ASCII);
            }
            catch { }
        }

        private void ClearPidFile()
        {
            try { if (File.Exists(PidFilePath)) File.Delete(PidFilePath); } catch { }
        }

        private int ReadLivePidFromFile()
        {
            try
            {
                if (!File.Exists(PidFilePath)) return 0;
                string[] parts = File.ReadAllText(PidFilePath, Encoding.ASCII).Trim().Split(':');
                int pid;
                if (parts.Length == 0 || !int.TryParse(parts[0], out pid) || pid <= 0)
                {
                    ClearPidFile();
                    return 0;
                }
                long expectedTicks = 0;
                bool hasTicks = parts.Length >= 2 && long.TryParse(parts[1], out expectedTicks) && expectedTicks > 0;
                using (var p = Process.GetProcessById(pid))
                {
                    if (!p.HasExited && string.Equals(p.ProcessName, "node", StringComparison.OrdinalIgnoreCase))
                    {
                        if (hasTicks && Math.Abs(p.StartTime.ToUniversalTime().Ticks - expectedTicks) > TimeSpan.TicksPerSecond * 2)
                        {
                            ClearPidFile();
                            return 0;
                        }
                        if (!hasTicks) return 0;
                        return pid;
                    }
                }
            }
            catch { }
            ClearPidFile();
            return 0;
        }

        private int FindBridgePid()
        {
            if (_child != null)
            {
                if (!_child.HasExited) return _child.Id;
                _child.Dispose();
                _child = null;
            }
            int fromFile = ReadLivePidFromFile();
            if (fromFile > 0) return fromFile;
            // Only accept a node entry point, never an arbitrary command mentioning this directory.
            string entry = Regex.Escape(Path.GetFullPath(Path.Combine(_bridgeDir, "index.mjs")));
            string pattern = @"^\s*(?:""[^""]*node(?:\.exe)?""|\S*node(?:\.exe)?)\s+(?:--env-file=(?:""[^""]+""|\S+)\s+)?""?" +
                entry + @"""?(?:\s|$)";
            string ps = "$ErrorActionPreference='Stop'; $pattern='" + pattern.Replace("'", "''") +
                "'; Get-CimInstance Win32_Process -Filter \"Name='node.exe'\" | Where-Object { $_.CommandLine -match $pattern } | Select-Object -First 1 -ExpandProperty ProcessId";
            var psi = new ProcessStartInfo("powershell.exe", "-NoProfile -NonInteractive -EncodedCommand " +
                Convert.ToBase64String(Encoding.Unicode.GetBytes(ps)))
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true
            };
            using (var p = Process.Start(psi))
            {
                if (p == null) return -1;
                if (!p.WaitForExit(12000))
                {
                    p.Kill();
                    Log("Bridge discovery timed out");
                    return -1;
                }
                if (p.ExitCode != 0) { Log("Bridge discovery failed"); return -1; }
                string output = p.StandardOutput.ReadToEnd().Trim();
                if (output.Length == 0) return 0;
                int pid;
                if (int.TryParse(output, out pid))
                {
                    if (pid > 0) WritePidFile(pid);
                    return pid;
                }
                return -1;
            }
        }

        private HealthSnapshot CheckHealth()
        {
            var snap = new HealthSnapshot();
            try
            {
                var req = (HttpWebRequest)WebRequest.Create(string.Format("http://127.0.0.1:{0}/health", _port));
                req.Proxy = null;
                req.KeepAlive = false;
                req.AllowAutoRedirect = false;
                req.Timeout = 6000;
                req.ReadWriteTimeout = 6000;
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var stream = resp.GetResponseStream())
                using (var sr = new StreamReader(stream, Encoding.UTF8))
                {
                    string json = sr.ReadToEnd();
                    snap.Online = Regex.IsMatch(json, @"""ok""\s*:\s*true\b") &&
                        MatchInt(json, "directPort") == _port;
                    snap.RelayConnected = Regex.IsMatch(json, "\"relayConnected\"\\s*:\\s*true", RegexOptions.IgnoreCase);
                    snap.HostName = MatchString(json, "hostName");
                    snap.Projects = MatchInt(json, "projects");
                    snap.Threads = MatchInt(json, "threads");
                    snap.Messages = MatchInt(json, "messages");
                    snap.UptimeSec = MatchInt(json, "uptimeSec");
                }
            }
            catch { }
            return snap;
        }

        private static string MatchString(string json, string key)
        {
            var m = Regex.Match(json, "\"" + key + "\"\\s*:\\s*\"([^\"]*)\"");
            return m.Success ? m.Groups[1].Value : "";
        }

        private static int MatchInt(string json, string key)
        {
            var m = Regex.Match(json, "\"" + key + "\"\\s*:\\s*(\\d+)");
            int val;
            return m.Success && int.TryParse(m.Groups[1].Value, out val) ? val : 0;
        }

        private void Notify(HealthSnapshot h)
        {
            var cb = StatusChanged;
            if (cb != null) cb(h, UserStopped);
        }

        private void Log(string msg)
        {
            AppendLog(Path.Combine(_bridgeDir, "watchdog.log"), string.Format("[{0:yyyy-MM-dd HH:mm:ss}] {1}", DateTime.Now, msg));
        }

        private static readonly object _logLock = new object();
        private static void AppendLog(string path, string line)
        {
            lock (_logLock)
            {
                try
                {
                    // Rotate if > 5 MB
                    var fi = new FileInfo(path);
                    if (fi.Exists && fi.Length > 5 * 1024 * 1024)
                    {
                        string bak = path + ".old";
                        if (File.Exists(bak)) File.Delete(bak);
                        File.Move(path, bak);
                    }
                    File.AppendAllText(path, line + Environment.NewLine, Encoding.UTF8);
                }
                catch { }
            }
        }

        public void Dispose()
        {
            _disposed = true;
            SystemEvents.PowerModeChanged -= OnPowerModeChanged;
            if (_timer != null) { _timer.Dispose(); _timer = null; }
        }
    }

    sealed class TrayAppContext : ApplicationContext
    {
        private readonly BridgeSupervisor _supervisor;
        private readonly string _bridgeDir;
        private readonly int _port;
        private readonly NotifyIcon _tray;
        private readonly Icon _iconOnline;
        private readonly Icon _iconWarn;
        private readonly Icon _iconOffline;
        private readonly ToolStripMenuItem _itemStatus;
        private readonly ToolStripMenuItem _itemToggle;
        private readonly ToolStripMenuItem _itemAutoStart;
        private readonly SynchronizationContext _ui;

        public TrayAppContext(BridgeSupervisor supervisor, string bridgeDir, int port)
        {
            _supervisor = supervisor;
            _bridgeDir = bridgeDir;
            _port = port;
            _ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();

            _iconOnline = CreateIcon(Color.FromArgb(52, 211, 153));
            _iconWarn = CreateIcon(Color.FromArgb(251, 191, 36));
            _iconOffline = CreateIcon(Color.FromArgb(239, 68, 68));

            var menu = new ContextMenuStrip();
            _itemStatus = new ToolStripMenuItem("状态：检测中…") { Enabled = false };
            menu.Items.Add(_itemStatus);
            menu.Items.Add(new ToolStripSeparator());

            var itemOpen = new ToolStripMenuItem("打开管理面板");
            itemOpen.Click += (s, e) => OpenPanel();
            menu.Items.Add(itemOpen);

            var itemRestart = new ToolStripMenuItem("重启 Bridge 服务");
            itemRestart.Click += (s, e) => _supervisor.RestartNow();
            menu.Items.Add(itemRestart);

            _itemToggle = new ToolStripMenuItem("停止 Bridge 服务");
            _itemToggle.Click += (s, e) =>
            {
                if (_supervisor.UserStopped) _supervisor.StartNow();
                else _supervisor.StopNow();
            };
            menu.Items.Add(_itemToggle);

            menu.Items.Add(new ToolStripSeparator());

            _itemAutoStart = new ToolStripMenuItem("开机自启动")
            {
                CheckOnClick = true,
                Checked = Program.IsAutoStartEnabled()
            };
            _itemAutoStart.Click += (s, e) => Program.SetAutoStart(_itemAutoStart.Checked);
            menu.Items.Add(_itemAutoStart);

            var itemDir = new ToolStripMenuItem("打开日志与目录");
            itemDir.Click += (s, e) =>
            {
                try { Process.Start("explorer.exe", _bridgeDir); } catch { }
            };
            menu.Items.Add(itemDir);

            menu.Items.Add(new ToolStripSeparator());

            var itemLoginCodex = new ToolStripMenuItem("登录 Codex / ChatGPT…");
            itemLoginCodex.Click += (s, e) => LaunchLoginTerminal(
                "VibeHub · Codex 登录",
                "if (Get-Command codex -ErrorAction SilentlyContinue) { codex login } else { Write-Host '当前主机未安装 Codex CLI' -ForegroundColor Yellow }"
            );
            menu.Items.Add(itemLoginCodex);

            var itemLoginGemini = new ToolStripMenuItem("配置 Gemini CLI (API Key)…");
            itemLoginGemini.Click += (s, e) => LaunchLoginTerminal(
                "VibeHub · Gemini CLI 配置（个人 Google OAuth 已迁至 Antigravity，请选 API Key 或 Vertex AI）",
                "if (Get-Command gemini -ErrorAction SilentlyContinue) { gemini } else { Write-Host '当前主机未安装 Gemini CLI（仅支持 API Key / Vertex AI）。如需安装请运行: npm install -g @google/gemini-cli' -ForegroundColor Yellow }"
            );
            menu.Items.Add(itemLoginGemini);

            var itemLoginAgy = new ToolStripMenuItem("登录 Antigravity…");
            itemLoginAgy.Click += (s, e) => LaunchLoginTerminal(
                "VibeHub · Antigravity 登录",
                "$localAgy = Join-Path $env:LOCALAPPDATA 'agy\\bin\\agy.exe'; " +
                "if (Get-Command agy -ErrorAction SilentlyContinue) { agy } " +
                "elseif (Test-Path $localAgy) { & $localAgy } " +
                "else { Write-Host '当前主机未安装 Antigravity CLI (agy)' -ForegroundColor Yellow }"
            );
            menu.Items.Add(itemLoginAgy);

            menu.Items.Add(new ToolStripSeparator());

            var itemExitKeep = new ToolStripMenuItem("退出托盘（保持后台运行）");
            itemExitKeep.Click += (s, e) => ExitTray(false);
            menu.Items.Add(itemExitKeep);

            var itemExitAll = new ToolStripMenuItem("退出并停止 Bridge");
            itemExitAll.Click += (s, e) => ExitTray(true);
            menu.Items.Add(itemExitAll);

            _tray = new NotifyIcon
            {
                Icon = _iconOffline,
                Text = "VibeHub · 检测中…",
                ContextMenuStrip = menu,
                Visible = true
            };
            _tray.DoubleClick += (s, e) => OpenPanel();

            _supervisor.StatusChanged += OnStatusChanged;
            _supervisor.StartWatchdog();
        }

        private void OnStatusChanged(HealthSnapshot h, bool userStopped)
        {
            _ui.Post(_ =>
            {
                if (h.Online)
                {
                    string relay = h.RelayConnected ? "中转在线" : "中转重连中";
                    string host = string.IsNullOrEmpty(h.HostName) ? "本机" : h.HostName;
                    _itemStatus.Text = h.Messages > 0
                        ? string.Format("{0} · {1}项目/{2}对话/{3}句 · {4}", host, h.Projects, h.Threads, h.Messages, relay)
                        : string.Format("{0} · {1}项目/{2}对话 · {3}", host, h.Projects, h.Threads, relay);
                    _tray.Text = Truncate(string.Format("VibeHub ({0}) · {1}", host, relay), 63);
                    _tray.Icon = h.RelayConnected ? _iconOnline : _iconWarn;
                    _itemToggle.Text = "停止 Bridge 服务";
                }
                else if (userStopped)
                {
                    _itemStatus.Text = "Bridge 已手动停止";
                    _tray.Text = "VibeHub · 已停止";
                    _tray.Icon = _iconOffline;
                    _itemToggle.Text = "启动 Bridge 服务";
                }
                else
                {
                    _itemStatus.Text = "Bridge 离线（自动恢复中…）";
                    _tray.Text = "VibeHub · 自动恢复中";
                    _tray.Icon = _iconWarn;
                    _itemToggle.Text = "停止 Bridge 服务";
                }
            }, null);
        }

        private void OpenPanel()
        {
            try { Process.Start(string.Format("http://127.0.0.1:{0}/", _port)); } catch { }
        }

        private static void LaunchLoginTerminal(string title, string command)
        {
            try
            {
                string safeTitle = title.Replace("'", "''");
                string script = string.Format(
                    "$Host.UI.RawUI.WindowTitle = '{0}'; Write-Host '{0}...' -ForegroundColor Cyan; {1}",
                    safeTitle, command
                );
                string encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
                var psi = new ProcessStartInfo("powershell.exe", "-NoExit -EncodedCommand " + encoded)
                {
                    UseShellExecute = true,
                    WindowStyle = ProcessWindowStyle.Normal
                };
                Process.Start(psi);
            }
            catch { }
        }

        private void ExitTray(bool stopBridge)
        {
            if (stopBridge)
            {
                _supervisor.StopNow();
                Thread.Sleep(500);
            }
            _tray.Visible = false;
            _tray.Dispose();
            _supervisor.Dispose();
            Application.Exit();
        }

        private static string Truncate(string s, int max)
        {
            return s.Length <= max ? s : s.Substring(0, max);
        }

        private static Icon CreateIcon(Color dotColor)
        {
            using (var bmp = new Bitmap(32, 32))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);
                using (var bg = new SolidBrush(Color.FromArgb(255, 20, 20, 24)))
                    g.FillEllipse(bg, 1, 1, 30, 30);
                using (var ring = new Pen(Color.FromArgb(255, 165, 180, 252), 2.8f))
                    g.DrawArc(ring, 7, 7, 18, 18, 40, 280);
                using (var dot = new SolidBrush(dotColor))
                    g.FillEllipse(dot, 20, 20, 10, 10);
                return Icon.FromHandle(bmp.GetHicon());
            }
        }
    }
}
