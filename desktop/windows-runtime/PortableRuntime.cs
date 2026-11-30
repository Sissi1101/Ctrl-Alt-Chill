using System;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Threading;
using Windows.Graphics.Imaging;

[assembly: AssemblyTitle("MY Reminder Runtime")]
[assembly: AssemblyProduct("MY Reminder")]

namespace CtrlAltChill
{
    internal static class PortableRuntime
    {
        private static readonly string RuntimeFolder = AppDomain.CurrentDomain.BaseDirectory;
        private static readonly string ModelPath = Path.Combine(RuntimeFolder, "movenet-lightning.onnx");
        private static readonly JavaScriptSerializer Json = new JavaScriptSerializer();

        [STAThread]
        private static int Main(string[] args)
        {
            Console.InputEncoding = new UTF8Encoding(false);
            Console.OutputEncoding = new UTF8Encoding(false);
            try
            {
                if (args.Length == 0) return 2;
                switch (args[0])
                {
                    case "serve":
                        Serve();
                        return 0;
                    case "camera":
                        RunCamera(args.Length < 2 || args[1] != "FullBody");
                        return 0;
                    case "probe":
                        Write(new { camera = CameraSupported(), autostart = File.Exists(StartupLink) || File.Exists(LegacyLink) });
                        return 0;
                    case "autostart":
                        if (args.Length != 2 || (args[1] != "on" && args[1] != "off")) return 2;
                        SetAutostart(args[1] == "on");
                        return 0;
                    case "self-test":
                        TestModel();
                        return 0;
                    default:
                        return 2;
                }
            }
            catch (Exception error)
            {
                Console.Error.WriteLine(error.Message);
                return 1;
            }
        }

        private static string StartupLink
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup), "MY Reminder.lnk"); }
        }

        private static string LegacyLink
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup), "Ctrl-Alt-Chill.lnk"); }
        }

        private static bool CameraSupported()
        {
            try { return File.Exists(ModelPath) && StandCamera.IsSupported; }
            catch (Exception) { return false; }
        }

        private static void SetAutostart(bool enabled)
        {
            if (enabled)
            {
                string parent = new DirectoryInfo(RuntimeFolder).Parent.FullName;
                string app = Path.Combine(parent, "MY Reminder.exe");
                if (!File.Exists(app)) throw new IOException("The portable application is missing next to the runtime.");
                dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell", true));
                dynamic link = shell.CreateShortcut(StartupLink);
                link.TargetPath = app;
                link.Arguments = "-Background";
                link.Description = "MY Reminder";
                link.WorkingDirectory = parent;
                link.IconLocation = app + ",0";
                link.Save();
            }
            else File.Delete(StartupLink);
            File.Delete(LegacyLink);
        }

        private static void Serve()
        {
            string operation;
            while ((operation = Console.ReadLine()) != null)
            {
                try
                {
                    switch (operation)
                    {
                        case "quote":
                            Write(OnlineQuotes.FetchAsync().GetAwaiter().GetResult());
                            break;
                        case "tips":
                            Write(OnlineTips.FetchAsync().GetAwaiter().GetResult());
                            break;
                        default:
                            Write(null);
                            break;
                    }
                }
                catch (Exception) { Write(null); }
            }
        }

        private static void RunCamera(bool deskMode)
        {
            if (!CameraSupported())
            {
                Write(StandState.Unavailable.ToString());
                return;
            }
            var dispatcher = Dispatcher.CurrentDispatcher;
            var camera = StandCamera.Start(deskMode, ModelPath, trackSitting: true);
            Task.Run(() =>
            {
                try { Console.ReadLine(); }
                finally { camera.Stop(); }
            });
            string previous = null;
            var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(100) };
            timer.Tick += (sender, args) =>
            {
                string state = camera.State.ToString();
                if (state != previous)
                {
                    Write(state);
                    previous = state;
                }
                if (camera.Completion.IsCompleted)
                {
                    timer.Stop();
                    dispatcher.BeginInvokeShutdown(DispatcherPriority.Normal);
                }
            };
            timer.Start();
            Dispatcher.Run();
        }

        private static void TestModel()
        {
            using (var model = PoseModel.OpenFileAsync(ModelPath, CancellationToken.None).GetAwaiter().GetResult())
            using (var image = new SoftwareBitmap(BitmapPixelFormat.Bgra8, 64, 64, BitmapAlphaMode.Ignore))
            {
                var landmarks = StandCamera.EstimateBitmap(model, image);
                if (landmarks.Length != 51 || Array.Exists(landmarks, value => Single.IsNaN(value) || Single.IsInfinity(value)))
                    throw new InvalidDataException("The separate pose model did not return 17 landmarks.");
                Write(new { landmarks = 17 });
            }
        }

        private static void Write(object value)
        {
            Console.WriteLine("MYR:" + Json.Serialize(value));
            Console.Out.Flush();
        }
    }
}
