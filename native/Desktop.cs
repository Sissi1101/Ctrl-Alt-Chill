using System;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Media;

namespace CtrlAltChill
{
    public static class Desktop
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct LastInputInfo
        {
            public uint Size;
            public uint Tick;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Margins
        {
            public int Left, Right, Top, Bottom;
        }

        [DllImport("user32.dll")]
        private static extern bool GetLastInputInfo(ref LastInputInfo info);

        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        [DllImport("user32.dll")]
        private static extern bool SetWindowDisplayAffinity(IntPtr window, uint affinity);

        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

        [DllImport("dwmapi.dll")]
        private static extern int DwmExtendFrameIntoClientArea(IntPtr window, ref Margins margins);

        public static double IdleSeconds()
        {
            var input = new LastInputInfo { Size = (uint)Marshal.SizeOf(typeof(LastInputInfo)) };
            if (!GetLastInputInfo(ref input)) return 0;
            return unchecked((uint)Environment.TickCount - input.Tick) / 1000.0;
        }

        public static void ExcludeFromCapture(IntPtr window)
        {
            const uint wdaExcludeFromCapture = 0x11;
            const uint wdaMonitor = 0x01;
            if (!SetWindowDisplayAffinity(window, wdaExcludeFromCapture))
                SetWindowDisplayAffinity(window, wdaMonitor);
        }

        public static bool CanUseAcrylic
        {
            get { return Environment.OSVersion.Version.Build >= 22621; }
        }

        public static bool ApplyAcrylic(IntPtr window)
        {
            const int systemBackdrop = 38;
            const int windowCornerPreference = 33;
            const int borderColor = 34;
            int desktopAcrylic = 3;
            if (DwmSetWindowAttribute(window, systemBackdrop, ref desktopAcrylic, sizeof(int)) < 0) return false;

            var margins = new Margins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
            var source = HwndSource.FromHwnd(window);
            if (source == null || DwmExtendFrameIntoClientArea(window, ref margins) < 0) return false;

            int rounded = 2;
            DwmSetWindowAttribute(window, windowCornerPreference, ref rounded, sizeof(int));
            int noBorder = unchecked((int)0xFFFFFFFE);
            DwmSetWindowAttribute(window, borderColor, ref noBorder, sizeof(int));
            source.CompositionTarget.BackgroundColor = Colors.Transparent;
            return true;
        }
    }
}
