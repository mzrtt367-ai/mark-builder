using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace Mark
{
    /// <summary>Win32 input, window and shell helpers. Every call here is a real system call.</summary>
    public static class Sys
    {
        public const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
        public const uint KEYEVENTF_KEYUP = 0x0002, KEYEVENTF_UNICODE = 0x0004;
        public const uint MOUSEEVENTF_MOVE = 0x0001, MOUSEEVENTF_LEFTDOWN = 0x0002, MOUSEEVENTF_LEFTUP = 0x0004,
            MOUSEEVENTF_RIGHTDOWN = 0x0008, MOUSEEVENTF_RIGHTUP = 0x0010,
            MOUSEEVENTF_MIDDLEDOWN = 0x0020, MOUSEEVENTF_MIDDLEUP = 0x0040, MOUSEEVENTF_WHEEL = 0x0800;

        [StructLayout(LayoutKind.Sequential)]
        public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
        [StructLayout(LayoutKind.Sequential)]
        public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
        [StructLayout(LayoutKind.Explicit)]
        public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
        [StructLayout(LayoutKind.Sequential)]
        public struct INPUT { public uint type; public InputUnion U; }

        [DllImport("user32.dll", SetLastError = true)] public static extern uint SendInput(uint n, INPUT[] inputs, int cbSize);
        [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
        [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
        [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
        [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x, y; }

        public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
        [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
        [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
        [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
        [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
        [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id);
        [DllImport("user32.dll")] public static extern bool GetGUIThreadInfo(uint tid, ref GUITHREADINFO info);

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int left, top, right, bottom; }
        [StructLayout(LayoutKind.Sequential)]
        public struct GUITHREADINFO
        {
            public int cbSize; public int flags;
            public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
            public RECT rcCaret;
        }

        public const int WM_HOTKEY = 0x0312, WM_CLOSE = 0x0010;
        public const int GWL_STYLE = -16, ES_PASSWORD = 0x0020;

        public static INPUT Mouse(uint flags, int dx, int dy, int data = 0) => new INPUT
        {
            type = INPUT_MOUSE,
            U = new InputUnion { mi = new MOUSEINPUT { dx = dx, dy = dy, mouseData = (uint)data, dwFlags = flags } }
        };

        public static INPUT Key(ushort vk, ushort scan, uint flags) => new INPUT
        {
            type = INPUT_KEYBOARD,
            U = new InputUnion { ki = new KEYBDINPUT { wVk = vk, wScan = scan, dwFlags = flags } }
        };

        public static void Send(params INPUT[] inputs)
        {
            if (inputs.Length == 0) return;
            SendInput((uint)inputs.Length, inputs, Marshal.SizeOf(typeof(INPUT)));
        }

        /// <summary>Types text as Unicode input: one batch, no per-character delay, works for Arabic.</summary>
        public static int TypeText(string text)
        {
            if (string.IsNullOrEmpty(text)) return 0;
            var list = new List<INPUT>(text.Length * 2);
            foreach (char ch in text)
            {
                list.Add(Key(0, ch, KEYEVENTF_UNICODE));
                list.Add(Key(0, ch, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP));
            }
            // send in chunks so a very long string cannot overflow the input queue
            for (int i = 0; i < list.Count; i += 400)
            {
                int n = Math.Min(400, list.Count - i);
                var part = new INPUT[n];
                list.CopyTo(i, part, 0, n);
                SendInput((uint)n, part, Marshal.SizeOf(typeof(INPUT)));
            }
            return text.Length;
        }

        static readonly Dictionary<string, ushort> Vk = new Dictionary<string, ushort>(StringComparer.OrdinalIgnoreCase)
        {
            {"ctrl",0x11},{"control",0x11},{"alt",0x12},{"shift",0x10},{"win",0x5B},
            {"enter",0x0D},{"return",0x0D},{"tab",0x09},{"esc",0x1B},{"escape",0x1B},
            {"space",0x20},{"backspace",0x08},{"delete",0x2E},{"del",0x2E},{"insert",0x2D},
            {"up",0x26},{"down",0x28},{"left",0x25},{"right",0x27},
            {"home",0x24},{"end",0x23},{"pageup",0x21},{"pagedown",0x22},
            {"f1",0x70},{"f2",0x71},{"f3",0x72},{"f4",0x73},{"f5",0x74},{"f6",0x75},
            {"f7",0x76},{"f8",0x77},{"f9",0x78},{"f10",0x79},{"f11",0x7A},{"f12",0x7B},
            {"+",0xBB},{"-",0xBD},{",",0xBC},{".",0xBE},{"/",0xBF},{"\\",0xDC},{";",0xBA},{"'",0xDE}
        };

        public static bool PressKeys(string combo)
        {
            var parts = combo.Split(new[] { '+' }, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length == 0) return false;
            var vks = new List<ushort>();
            foreach (var raw in parts)
            {
                string p = raw.Trim();
                if (p.Length == 0) continue;
                if (Vk.TryGetValue(p, out ushort vk)) { vks.Add(vk); continue; }
                if (p.Length == 1)
                {
                    char c = char.ToUpperInvariant(p[0]);
                    if (c >= 'A' && c <= 'Z') { vks.Add((ushort)c); continue; }
                    if (c >= '0' && c <= '9') { vks.Add((ushort)c); continue; }
                }
                if (p.Equals("plus", StringComparison.OrdinalIgnoreCase)) { vks.Add(0xBB); continue; }
                return false;
            }
            var downs = new INPUT[vks.Count];
            for (int i = 0; i < vks.Count; i++) downs[i] = Key(vks[i], 0, 0);
            Send(downs);
            var ups = new INPUT[vks.Count];
            for (int i = 0; i < vks.Count; i++) ups[i] = Key(vks[vks.Count - 1 - i], 0, KEYEVENTF_KEYUP);
            Send(ups);
            return true;
        }

        public static void Click(int x, int y, string button, int count)
        {
            SetCursorPos(x, y);
            uint down = MOUSEEVENTF_LEFTDOWN, up = MOUSEEVENTF_LEFTUP;
            if (button == "right") { down = MOUSEEVENTF_RIGHTDOWN; up = MOUSEEVENTF_RIGHTUP; }
            else if (button == "middle") { down = MOUSEEVENTF_MIDDLEDOWN; up = MOUSEEVENTF_MIDDLEUP; }
            var batch = new List<INPUT>();
            for (int i = 0; i < Math.Max(1, count); i++) { batch.Add(Mouse(down, 0, 0)); batch.Add(Mouse(up, 0, 0)); }
            Send(batch.ToArray());
        }

        public static void Scroll(int amount)
        {
            Send(Mouse(MOUSEEVENTF_WHEEL, 0, 0, amount * 120));
        }

        public static string ActiveClassName()
        {
            try
            {
                var fg = GetForegroundWindow();
                GetWindowThreadProcessId(fg, out _);
                var info = new GUITHREADINFO { cbSize = Marshal.SizeOf(typeof(GUITHREADINFO)) };
                uint tid = GetWindowThreadProcessId(fg, out _);
                if (!GetGUIThreadInfo(tid, ref info) || info.hwndFocus == IntPtr.Zero) return "";
                var sb = new StringBuilder(256);
                GetClassNameW(info.hwndFocus, sb, sb.Capacity);
                return sb.ToString();
            }
            catch { return ""; }
        }

        /// <summary>True when the focused control is a password box we can identify through Win32 styles.</summary>
        public static bool FocusLooksLikePassword()
        {
            try
            {
                var fg = GetForegroundWindow();
                uint tid = GetWindowThreadProcessId(fg, out _);
                var info = new GUITHREADINFO { cbSize = Marshal.SizeOf(typeof(GUITHREADINFO)) };
                if (!GetGUIThreadInfo(tid, ref info) || info.hwndFocus == IntPtr.Zero) return false;
                var cls = new StringBuilder(256);
                GetClassNameW(info.hwndFocus, cls, cls.Capacity);
                string c = cls.ToString();
                if (c.IndexOf("edit", StringComparison.OrdinalIgnoreCase) >= 0 ||
                    c.IndexOf("TEdit", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    int style = GetWindowLong(info.hwndFocus, GWL_STYLE);
                    if ((style & ES_PASSWORD) != 0) return true;
                }
                return false;
            }
            catch { return false; }
        }

        public sealed class WindowInfo { public IntPtr Handle; public string Title; public string Process; public bool Min; }

        public static List<WindowInfo> Windows()
        {
            var list = new List<WindowInfo>();
            EnumWindows((h, l) =>
            {
                if (!IsWindowVisible(h)) return true;
                var sb = new StringBuilder(512);
                GetWindowTextW(h, sb, sb.Capacity);
                string title = sb.ToString();
                if (title.Length == 0) return true;
                GetWindowThreadProcessId(h, out uint pid);
                string pname = "";
                try { pname = Process.GetProcessById((int)pid).ProcessName; } catch { }
                list.Add(new WindowInfo { Handle = h, Title = title, Process = pname, Min = IsIconic(h) });
                return true;
            }, IntPtr.Zero);
            return list;
        }

        public static IntPtr FindWindow(string needle)
        {
            if (string.IsNullOrWhiteSpace(needle)) return IntPtr.Zero;
            var all = Windows();
            string n = needle.Trim();
            foreach (var w in all)
                if (w.Title.IndexOf(n, StringComparison.OrdinalIgnoreCase) >= 0) return w.Handle;
            foreach (var w in all)
                if (w.Process.IndexOf(n, StringComparison.OrdinalIgnoreCase) >= 0) return w.Handle;
            return IntPtr.Zero;
        }

        public static bool FocusWindow(IntPtr h)
        {
            if (h == IntPtr.Zero) return false;
            if (IsIconic(h)) ShowWindow(h, 9 /*SW_RESTORE*/);
            uint fgThread = GetWindowThreadProcessId(GetForegroundWindow(), out _);
            uint me = GetCurrentThreadId();
            AttachThreadInput(me, fgThread, true);
            bool ok = SetForegroundWindow(h);
            AttachThreadInput(me, fgThread, false);
            return ok;
        }

        public static void RecycleDelete(string path)
        {
            SHFILEOPSTRUCT op = new SHFILEOPSTRUCT
            {
                wFunc = 3, // FO_DELETE
                pFrom = path + "\0\0",
                fFlags = 0x0040 | 0x0010 | 0x0004 // ALLOWUNDO | NOCONFIRMATION | SILENT
            };
            SHFileOperation(ref op);
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct SHFILEOPSTRUCT
        {
            public IntPtr hwnd; public uint wFunc; public string pFrom; public string pTo;
            public ushort fFlags; public int fAnyOperationsAborted; public IntPtr hNameMappings; public string lpszProgressTitle;
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        static extern int SHFileOperation(ref SHFILEOPSTRUCT op);
    }
}
