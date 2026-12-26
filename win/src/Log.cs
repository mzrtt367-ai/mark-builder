using System;
using System.Collections.Generic;
using System.IO;
using System.Text.RegularExpressions;

namespace Mark
{
    /// <summary>File logger. Never writes keys or config values: every line passes through Redact().</summary>
    public static class Log
    {
        static readonly object Gate = new object();
        static readonly List<string> Secrets = new List<string>();
        static string _path;
        static readonly Regex KeyShape = new Regex(
            @"(AIza[0-9A-Za-z_\-]{10,}|AQ\.[0-9A-Za-z_\-\.]{10,}|nvapi-[0-9A-Za-z_\-]{6,}|github_pat_[0-9A-Za-z_]{10,}|ghp_[0-9A-Za-z]{10,})",
            RegexOptions.Compiled);

        public static void Init(string dir)
        {
            try
            {
                Directory.CreateDirectory(dir);
                _path = Path.Combine(dir, "mark.log");
                if (File.Exists(_path) && new FileInfo(_path).Length > 400_000)
                    File.Move(_path, Path.Combine(dir, "mark.old.log"), true);
            }
            catch { }
        }

        public static void RegisterSecret(string s)
        {
            if (!string.IsNullOrWhiteSpace(s) && s.Length >= 12) lock (Gate) Secrets.Add(s);
        }

        public static string Redact(string s)
        {
            if (string.IsNullOrEmpty(s)) return s;
            lock (Gate)
                foreach (var sec in Secrets)
                    if (s.Contains(sec, StringComparison.Ordinal)) s = s.Replace(sec, "***", StringComparison.Ordinal);
            return KeyShape.Replace(s, "***");
        }

        public static void W(string msg)
        {
            var line = DateTime.Now.ToString("HH:mm:ss.fff") + "  " + Redact(msg);
            try { lock (Gate) { if (_path != null) File.AppendAllText(_path, line + Environment.NewLine); } } catch { }
        }

        public static void E(string where, Exception ex) => W("ERR " + where + ": " + ex.GetType().Name + " " + ex.Message + " @ " + First(ex.StackTrace));
        static string First(string st) { if (string.IsNullOrEmpty(st)) return ""; var i = st.IndexOf('\n'); return (i > 0 ? st.Substring(0, i) : st).Trim(); }
    }
}
