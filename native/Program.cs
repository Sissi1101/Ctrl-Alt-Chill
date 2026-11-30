using System;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle(CtrlAltChill.Program.DisplayName)]
[assembly: AssemblyDescription("Portable desktop break reminders")]
[assembly: AssemblyProduct(CtrlAltChill.Program.DisplayName)]

namespace CtrlAltChill
{
    internal static class Program
    {
        internal const string DisplayName = "MY Reminder";

        [STAThread]
        private static int Main(string[] arguments)
        {
            try
            {
                Application.EnableVisualStyles();
                return RunApp(arguments);
            }
            catch (Exception error)
            {
                var logPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "ctrlaltchill.log");
                try { File.AppendAllText(logPath, DateTime.Now.ToString("s") + " " + error + Environment.NewLine); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                MessageBox.Show(DisplayName + " 启动失败。\n\n" + error.Message, DisplayName,
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 1;
            }
        }

        private static int RunApp(string[] arguments)
        {
            var assembly = Assembly.GetExecutingAssembly();
            using (var reader = new StreamReader(assembly.GetManifestResourceStream("CtrlAltChill.ps1")))
            using (var runspace = RunspaceFactory.CreateRunspace())
            using (var engine = PowerShell.Create())
            {
                // Keep WPF, WinForms and PowerShell event handlers on the same STA thread.
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.UseCurrentThread;
                runspace.Open();
                engine.Runspace = runspace;
                Runspace.DefaultRunspace = runspace;
                try
                {
                    engine.AddScript(reader.ReadToEnd()).AddParameter("PortableExe", Application.ExecutablePath);
                    if (HasArgument(arguments, "-Test")) engine.AddParameter("Test");
                    if (HasArgument(arguments, "-Background")) engine.AddParameter("Background");
                    engine.Invoke();
                    if (engine.HadErrors) throw new InvalidOperationException(engine.Streams.Error[0].ToString());
                    return 0;
                }
                finally
                {
                    Runspace.DefaultRunspace = null;
                }
            }
        }

        private static bool HasArgument(string[] arguments, string name)
        {
            return Array.Exists(arguments, argument => String.Equals(argument, name, StringComparison.OrdinalIgnoreCase));
        }
    }
}
