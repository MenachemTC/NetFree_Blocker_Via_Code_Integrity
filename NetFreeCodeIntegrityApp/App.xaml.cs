using System.Threading;
using System.Windows;

namespace NetFreeCodeIntegrityLab;

public partial class App : Application
{
    private Mutex? mutex;

    protected override void OnStartup(StartupEventArgs e)
    {
        mutex = new Mutex(true, "Global\\NetFreeCodeIntegrityLab-8661E8D2", out var first);
        if (!first)
        {
            MessageBox.Show("NetFree WiFree3 Code Integrity Lab is already running.");
            Shutdown();
            return;
        }
        DispatcherUnhandledException += (_, args) =>
        {
            MessageBox.Show(args.Exception.ToString(), "Unexpected error", MessageBoxButton.OK, MessageBoxImage.Error);
            args.Handled = true;
        };
        base.OnStartup(e);
    }
}
