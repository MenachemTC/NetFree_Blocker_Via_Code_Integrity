using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;
using System.Windows;
using System.Windows.Threading;

namespace NetFreeCodeIntegrityLab;

public partial class MainWindow : Window
{
    Process? active;
    readonly string scripts;
    readonly StringBuilder errors = new();
    readonly DispatcherTimer heartbeatTimer;
    readonly Stopwatch operationClock = new();
    string operation = "";
    bool cancelRequested;
    bool terminalNotified;
    DateTime lastOutputUtc;

    public MainWindow()
    {
        InitializeComponent();
        scripts = Extract();
        heartbeatTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(15) };
        heartbeatTimer.Tick += HeartbeatTimer_Tick;
        Closing += (_, _) => CancelForClose();
        Append("Ready. Scripts extracted to " + scripts);
    }

    static string Extract()
    {
        var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "NetFreeCodeIntegrityLab", "Scripts", "1.0.2");
        Directory.CreateDirectory(root);
        var assembly = Assembly.GetExecutingAssembly();
        const string prefix = "NetFreeCodeIntegrityLab.Scripts.";
        foreach (var resource in assembly.GetManifestResourceNames().Where(x => x.StartsWith(prefix, StringComparison.Ordinal)))
        {
            using var input = assembly.GetManifestResourceStream(resource)!;
            using var output = File.Create(Path.Combine(root, resource[prefix.Length..]));
            input.CopyTo(output);
        }
        return root;
    }

    void DryRun_Click(object s, RoutedEventArgs e) => Run("NetFree-Temporary-DryRun.ps1", "Dry run");
    void Status_Click(object s, RoutedEventArgs e) => Run("NetFree-Temporary-Status.ps1", "Status check");
    void Start_Click(object s, RoutedEventArgs e)
    {
        if (MessageBox.Show("Create and deploy a reversible Code Integrity policy denying the exact current hashes of tsh3, service-wifree3.bin, and ui-wifree3.exe?", "Start temporary block", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
            Run("NetFree-Temporary-Start.ps1", "Start temporary block");
    }
    void Reverse_Click(object s, RoutedEventArgs e)
    {
        if (MessageBox.Show("Remove the exact saved temporary policy?", "Remove block / recover", MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes)
            Run("NetFree-Temporary-Reverse.ps1", "Remove block / recover");
    }

    void Run(string file, string name)
    {
        if (active is { HasExited: false }) { MessageBox.Show("Another operation is running."); return; }
        var path = Path.Combine(scripts, file);
        if (!File.Exists(path)) { ShowError("Missing embedded script: " + path); return; }
        operation = name;
        errors.Clear();
        cancelRequested = false;
        terminalNotified = false;
        lastOutputUtc = DateTime.UtcNow;
        operationClock.Restart();
        var psi = new ProcessStartInfo
        {
            FileName = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"),
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            WorkingDirectory = scripts
        };
        foreach (var arg in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", path }) psi.ArgumentList.Add(arg);
        var process = new Process { StartInfo = psi, EnableRaisingEvents = true };
        active = process;
        process.OutputDataReceived += (_, e) => { if (e.Data != null) Dispatcher.BeginInvoke(() => AppendProcessOutput(e.Data)); };
        process.ErrorDataReceived += (_, e) => { if (e.Data != null) { lock (errors) errors.AppendLine(e.Data); Dispatcher.BeginInvoke(() => AppendProcessOutput("ERROR: " + e.Data)); } };
        process.Exited += (_, _) => Dispatcher.BeginInvoke(() => Complete(process));
        try
        {
            process.Start(); process.BeginOutputReadLine(); process.BeginErrorReadLine();
            SetRunning(true); heartbeatTimer.Start();
            Append("Started: " + name);
        }
        catch (Exception ex)
        {
            active = null; process.Dispose(); StopProgressMonitor(); SetRunning(false); ShowError(ex.Message);
        }
    }

    void AppendProcessOutput(string message)
    {
        lastOutputUtc = DateTime.UtcNow;
        Append(message);
        if (terminalNotified) return;
        if (message.Contains("APP_RESULT:WINDOWS_ACTIVATED_REBOOT_REQUIRED", StringComparison.Ordinal))
        {
            terminalNotified = true;
            EnterTerminalRebootState("Windows activated the exact policy - reboot required");
            Append("SUCCESS: Windows Code Integrity confirmed event 3099 / Status 0x0 for the exact PolicyId. Reboot Windows, then run Check status. No modal dialog is used.");
        }
        else if (message.Contains("APP_RESULT:SUBMITTED_REBOOT_VERIFICATION_REQUIRED", StringComparison.Ordinal))
        {
            terminalNotified = true;
            EnterTerminalRebootState("Deployment submitted - reboot verification required");
            Append("WARNING: Windows activation was not confirmed within 45 seconds. CiTool was not terminated. Reboot once, then run Check status. No modal dialog is used.");
        }
    }

    void EnterTerminalRebootState(string status)
    {
        heartbeatTimer.Stop();
        operationClock.Stop();
        Status.Text = status;
        DryRunButton.IsEnabled = false;
        StartButton.IsEnabled = false;
        StatusButton.IsEnabled = true;
        ReverseButton.IsEnabled = true;
        CancelButton.IsEnabled = false;
        Append("Terminal pre-reboot state reached. The UI is responsive and is no longer waiting for the PowerShell wrapper or CiTool process.");
    }

    void HeartbeatTimer_Tick(object? sender, EventArgs e)
    {
        if (active is not { HasExited: false } process) return;
        var quiet = DateTime.UtcNow - lastOutputUtc;
        var text = $"{operation} running | elapsed {operationClock.Elapsed:hh\\:mm\\:ss} | no new output for {quiet.TotalSeconds:0}s | PowerShell PID {process.Id}";
        Status.Text = text;
        Append("STILL RUNNING: " + text);
    }

    void Complete(Process process)
    {
        int code;
        try { process.WaitForExit(); code = process.ExitCode; } catch { code = -1; }
        if (ReferenceEquals(active, process)) active = null;
        StopProgressMonitor(); SetRunning(false);
        Append(operation + " exited with code " + code + ".");
        if (code == 0 && !cancelRequested && !terminalNotified)
            MessageBox.Show(operation + " completed successfully.", "Operation complete", MessageBoxButton.OK, MessageBoxImage.Information);
        else if (code == 10 && !cancelRequested && !terminalNotified)
            MessageBox.Show("Deployment requires reboot verification. Reboot once and select Check status.", "Reboot required", MessageBoxButton.OK, MessageBoxImage.Warning);
        else if (code != 0 && code != 10 && !cancelRequested)
        {
            string detail; lock (errors) detail = errors.ToString();
            MessageBox.Show(operation + " failed.\n\nExit code: " + code + "\n" + detail, "Operation failed", MessageBoxButton.OK, MessageBoxImage.Error);
        }
        try { process.Dispose(); } catch { }
    }

    void StopProgressMonitor() { heartbeatTimer.Stop(); operationClock.Stop(); }
    void Cancel_Click(object s, RoutedEventArgs e) { if (active is { HasExited: false } p) { cancelRequested = true; try { p.Kill(true); } catch { } } }
    void SetRunning(bool on) { DryRunButton.IsEnabled = !on; StartButton.IsEnabled = !on; StatusButton.IsEnabled = !on; ReverseButton.IsEnabled = !on; CancelButton.IsEnabled = on; if (!on) Status.Text = "Ready"; }
    void CancelForClose() { try { if (active is { HasExited: false } p) p.Kill(true); } catch { } }
    void ShowError(string message) { Append("ERROR: " + message); MessageBox.Show(message, "NetFree WiFree3 Code Integrity Lab", MessageBoxButton.OK, MessageBoxImage.Error); }
    void Append(string message) { Log.AppendText($"{DateTime.Now:HH:mm:ss}  {message}{Environment.NewLine}"); Log.ScrollToEnd(); }
    void Copy_Click(object s, RoutedEventArgs e) => Clipboard.SetText(Log.Text);
}
