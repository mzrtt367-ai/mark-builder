using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Text.Json.Nodes;
using System.Threading.Tasks;

namespace Mark
{
    /// <summary>The actions Mark can really perform. Tool declarations for the Live session live here too.</summary>
    public sealed class Actions
    {
        public Func<string, string, bool> Confirm;      // (title, detail) -> allowed
        public Func<bool> Halted;
        public Func<Task<byte[]>> Screenshot;           // returns jpeg (already gridded)
        public ApkBuilder Apk;
        public string LastAction = "";

        public static JsonArray Declarations()
        {
            JsonObject P(string type = "STRING") => new JsonObject { ["type"] = type };
            JsonObject Tool(string name, string desc, JsonObject props, params string[] req)
            {
                var o = new JsonObject { ["name"] = name, ["description"] = desc };
                if (props != null)
                {
                    var p = new JsonObject { ["type"] = "OBJECT", ["properties"] = props };
                    if (req.Length > 0)
                    {
                        var ra = new JsonArray();
                        foreach (var r in req) ra.Add(r);
                        p["required"] = ra;
                    }
                    o["parameters"] = p;
                }
                return o;
            }
            var list = new JsonArray(
                Tool("look", "صوّر الشاشة وشوفها. استخدمها قبل أي كليك على حاجة في المتصفح أو أي برنامج، ولو مش متأكد إيه اللي على الشاشة.", null),
                Tool("open_app", "افتح برنامج على ويندوز بالاسم: chrome, edge, notepad, calc, explorer, word, excel, whatsapp, telegram, vscode.", new JsonObject { ["name"] = P() }, "name"),
                Tool("open_url", "افتح لينك في المتصفح الافتراضي.", new JsonObject { ["url"] = P() }, "url"),
                Tool("click", "اضغط بالماوس على إحداثيات الشاشة الحقيقية بالبكسل (زي اللي في صورة look).", new JsonObject
                {
                    ["x"] = P("INTEGER"), ["y"] = P("INTEGER"),
                    ["button"] = P(), ["double"] = P("BOOLEAN")
                }, "x", "y"),
                Tool("move_mouse", "حرّك الماوس لإحداثيات من غير ما تضغط.", new JsonObject { ["x"] = P("INTEGER"), ["y"] = P("INTEGER") }, "x", "y"),
                Tool("scroll", "اعمل سكرول فوق أو تحت. القيمة موجبة لفوق وسالبة لتحت.", new JsonObject { ["amount"] = P("INTEGER") }, "amount"),
                Tool("type_text", "اكتب نص في المكان اللي عليه التركيز دلوقتي. بيشتغل بالعربي والإنجليزي.", new JsonObject { ["text"] = P() }, "text"),
                Tool("press_keys", "اضغط اختصار كيبورد زي ctrl+s أو alt+tab أو enter.", new JsonObject { ["keys"] = P() }, "keys"),
                Tool("list_windows", "اعرض البرامج والنوافذ المفتوحة دلوقتي.", null),
                Tool("focus_window", "روح لنافذة برنامج مفتوح بالاسم.", new JsonObject { ["title"] = P() }, "title"),
                Tool("close_window", "اقفل برنامج. بيطلب تأكيد من ميزو الأول.", new JsonObject { ["title"] = P() }, "title"),
                Tool("delete_path", "احذف ملف أو فولدر (بيروح سلة المحذوفات). بيطلب تأكيد الأول.", new JsonObject { ["path"] = P() }, "path"),
                Tool("build_apk", "ابني تطبيق أندرويد APK من وصف ميزو: بيولّد مشروع حقيقي، يبنيه على GitHub، وينزّل الـ APK. بيطلب تأكيد الأول.", new JsonObject { ["description"] = P() }, "description")
            );
            return new JsonArray(new JsonObject { ["functionDeclarations"] = list });
        }

        public async Task<JsonObject> Run(ToolCallMsg call)
        {
            string name = call.Name ?? "";
            var a = call.Args ?? new JsonObject();
            try
            {
                if (Halted != null && Halted())
                {
                    Log.W("action blocked (stopped): " + name);
                    return R("stopped", "ميزو وقّف مارك، مفيش تنفيذ.");
                }
                switch (name)
                {
                    case "look":
                        {
                            var jpeg = Screenshot != null ? await Screenshot() : null;
                            LastAction = "بيبص على الشاشة";
                            if (jpeg == null) return R("error", "مش قادر أصور الشاشة.");
                            await SendFrame(jpeg);
                            return R("ok", $"صورة الشاشة اتبعتت. مقاس الشاشة الحقيقي {Screen.Bounds.Width}x{Screen.Bounds.Height} بكسل، والصورة فيها شبكة كل {Screen.GridStep} بكسل بأرقام الإحداثيات الحقيقية. استخدم الإحداثيات الحقيقية.");
                        }
                    case "open_app":
                        {
                            string app = S(a, "name");
                            LastAction = "بيفتح " + app;
                            bool ok = OpenApp(app, out string why);
                            if (!ok) Log.W("open_app failed for '" + app + "': " + why);
                            return ok ? R("ok", "فتحت " + app) : R("error", "مش لاقي برنامج اسمه " + app + " (" + why + ")");
                        }
                    case "open_url":
                        {
                            string url = S(a, "url");
                            if (!url.StartsWith("http", StringComparison.OrdinalIgnoreCase)) url = "https://" + url;
                            LastAction = "بيفتح لينك";
                            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
                            return R("ok", "اتفتح اللينك");
                        }
                    case "move_mouse":
                        Sys.SetCursorPos(I(a, "x"), I(a, "y"));
                        return R("ok", "اتحرك");
                    case "click":
                        {
                            int x = I(a, "x"), y = I(a, "y");
                            string btn = S(a, "button"); if (string.IsNullOrEmpty(btn)) btn = "left";
                            bool dbl = a["double"]?.GetValue<bool>() == true;
                            LastAction = $"بيضغط على {x},{y}";
                            Sys.Click(x, y, btn, dbl ? 2 : 1);
                            return R("ok", "اتضغط");
                        }
                    case "scroll":
                        Sys.Scroll(I(a, "amount"));
                        return R("ok", "اتعمل سكرول");
                    case "type_text":
                        {
                            string text = S(a, "text");
                            if (Sys.FocusLooksLikePassword())
                            {
                                Log.W("type_text refused: password field");
                                return R("refused", "الحقل اللي عليه التركيز حقل باسورد، مارك مش بيكتب باسوردات. سيبها لميزو.");
                            }
                            LastAction = "بيكتب";
                            var sw = Stopwatch.StartNew();
                            int n = Sys.TypeText(text);
                            Log.W($"type: {n} chars in {sw.ElapsedMilliseconds} ms");
                            return R("ok", $"اتكتب {n} حرف في {sw.ElapsedMilliseconds} مللي ثانية");
                        }
                    case "press_keys":
                        {
                            string keys = S(a, "keys");
                            bool ok = Sys.PressKeys(keys);
                            LastAction = "بيضغط " + keys;
                            return ok ? R("ok", "اتضغط " + keys) : R("error", "مش فاهم الاختصار: " + keys);
                        }
                    case "list_windows":
                        {
                            var wins = Sys.Windows();
                            var arr = new JsonArray();
                            int n = 0;
                            foreach (var w in wins)
                            {
                                if (n++ >= 25) break;
                                arr.Add(new JsonObject { ["title"] = Trunc(w.Title, 70), ["process"] = w.Process, ["minimized"] = w.Min });
                            }
                            return new JsonObject { ["result"] = "ok", ["windows"] = arr };
                        }
                    case "focus_window":
                        {
                            string t = S(a, "title");
                            var h = Sys.FindWindow(t);
                            if (h == IntPtr.Zero) return R("error", "مفيش نافذة اسمها " + t);
                            LastAction = "بيروح لـ " + t;
                            Sys.FocusWindow(h);
                            return R("ok", "اتنقلت لـ " + t);
                        }
                    case "close_window":
                        {
                            string t = S(a, "title");
                            var h = Sys.FindWindow(t);
                            if (h == IntPtr.Zero) return R("error", "مفيش نافذة اسمها " + t);
                            if (!Ask("قفل برنامج", "أقفل " + t + "؟ ممكن يكون فيه شغل مش متحفظ.")) return R("refused", "ميزو رفض القفل.");
                            Sys.PostMessage(h, Sys.WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
                            LastAction = "بيقفل " + t;
                            return R("ok", "اتبعت أمر القفل لـ " + t);
                        }
                    case "delete_path":
                        {
                            string p = S(a, "path");
                            if (string.IsNullOrWhiteSpace(p) || !(File.Exists(p) || Directory.Exists(p)))
                                return R("error", "مفيش حاجة بالمسار ده: " + p);
                            if (!Ask("حذف", "أحذف " + p + "؟ هيروح سلة المحذوفات.")) return R("refused", "ميزو رفض الحذف.");
                            Sys.RecycleDelete(p);
                            LastAction = "بيحذف ملف";
                            return R("ok", "اتحذف لسلة المحذوفات");
                        }
                    case "build_apk":
                        {
                            string desc = S(a, "description");
                            if (string.IsNullOrWhiteSpace(desc)) return R("error", "محتاج وصف التطبيق.");
                            if (!Ask("بناء تطبيق", "أبني تطبيق أندرويد: " + Trunc(desc, 120) + "؟\nهياخد شوية دقايق على GitHub."))
                                return R("refused", "ميزو رفض البناء.");
                            if (Apk == null) return R("error", "الباني مش متوصل.");
                            LastAction = "بيبني تطبيق";
                            var res = await Apk.Build(desc);
                            return res;
                        }
                    default:
                        return R("error", "أداة مش معروفة: " + name);
                }
            }
            catch (Exception ex)
            {
                Log.E("action." + name, ex);
                return R("error", "حصل خطأ في " + name + ": " + ex.Message);
            }
        }

        public Func<byte[], Task> FrameSender;
        Task SendFrame(byte[] jpeg) => FrameSender != null ? FrameSender(jpeg) : Task.CompletedTask;

        bool Ask(string title, string detail) => Confirm != null && Confirm(title, detail);

        static JsonObject R(string result, string message) =>
            new JsonObject { ["result"] = result, ["message"] = message };

        static string S(JsonObject o, string k)
        {
            try { var v = o?[k]; return v == null ? "" : (v.GetValueKind() == System.Text.Json.JsonValueKind.String ? v.GetValue<string>() : v.ToJsonString()); }
            catch { return ""; }
        }

        static int I(JsonObject o, string k)
        {
            try { return o?[k]?.GetValue<int>() ?? 0; } catch { return 0; }
        }

        static string Trunc(string s, int n) => string.IsNullOrEmpty(s) ? "" : (s.Length <= n ? s : s.Substring(0, n) + "…");

        /// <summary>Launches a real program and only reports success when the launch actually happened.</summary>
        public static bool OpenApp(string name, out string why)
        {
            why = "";
            string raw = (name ?? "").Trim();
            if (raw.Length == 0) { why = "الاسم فاضي"; return false; }
            string n = raw.ToLowerInvariant();

            var alias = new Dictionary<string, string[]>
            {
                {"كروم", new[]{"chrome"}}, {"chrome", new[]{"chrome"}}, {"جوجل كروم", new[]{"chrome"}},
                {"edge", new[]{"msedge"}}, {"ايدج", new[]{"msedge"}}, {"مايكروسوفت ايدج", new[]{"msedge"}},
                {"firefox", new[]{"firefox"}}, {"فايرفوكس", new[]{"firefox"}}, {"فيرفوكس", new[]{"firefox"}},
                {"notepad", new[]{"notepad"}}, {"نوت باد", new[]{"notepad"}}, {"المفكرة", new[]{"notepad"}},
                {"calc", new[]{"calc"}}, {"الحاسبة", new[]{"calc"}}, {"آلة حاسبة", new[]{"calc"}},
                {"explorer", new[]{"explorer"}}, {"الملفات", new[]{"explorer"}}, {"مستكشف الملفات", new[]{"explorer"}},
                {"word", new[]{"winword"}}, {"وورد", new[]{"winword"}},
                {"excel", new[]{"excel"}}, {"اكسل", new[]{"excel"}},
                {"whatsapp", new[]{"whatsapp"}}, {"واتساب", new[]{"whatsapp"}},
                {"telegram", new[]{"telegram"}}, {"تليجرام", new[]{"telegram"}},
                {"vscode", new[]{"code"}}, {"code", new[]{"code"}},
                {"paint", new[]{"mspaint"}}, {"الرسام", new[]{"mspaint"}},
                {"settings", new[]{"ms-settings:"}}, {"الاعدادات", new[]{"ms-settings:"}}
            };

            var names = new List<string>();
            if (alias.TryGetValue(n, out var mapped)) names.AddRange(mapped);
            names.Add(raw);

            var candidates = new List<string>();
            foreach (var exe in names)
            {
                candidates.Add(exe);
                if (!exe.Contains(".")) candidates.Add(exe + ".exe");
            }
            candidates.AddRange(KnownPaths(n));

            var tried = new List<string>();
            foreach (var c in candidates)
            {
                if (string.IsNullOrWhiteSpace(c)) continue;
                tried.Add(c);
                try
                {
                    var psi = new ProcessStartInfo(c) { UseShellExecute = true };
                    var p = Process.Start(psi);
                    Log.W("open_app: launched '" + c + "'" + (p == null ? " (no process handle)" : " pid=" + SafePid(p)));
                    return true;
                }
                catch (Exception ex) { Log.W("open_app: '" + c + "' failed: " + ex.GetType().Name + " " + ex.Message); }
            }

            try
            {
                var lnk = FindShortcut(raw);
                if (lnk != null)
                {
                    Process.Start(new ProcessStartInfo(lnk) { UseShellExecute = true });
                    Log.W("open_app: launched shortcut " + lnk);
                    return true;
                }
            }
            catch (Exception ex) { Log.W("open_app: shortcut failed " + ex.Message); }

            why = "جربت: " + string.Join(", ", tried.GetRange(0, Math.Min(4, tried.Count)));
            return false;
        }

        static string SafePid(Process p) { try { return p.Id.ToString(); } catch { return "?"; } }

        static IEnumerable<string> KnownPaths(string n)
        {
            var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            var pf86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            var list = new List<string>();
            void Add(string dir, string exe) { if (!string.IsNullOrEmpty(dir)) list.Add(Path.Combine(dir, exe)); }

            if (n.Contains("chrome") || n.Contains("كروم"))
            {
                Add(pf, @"Google\Chrome\Application\chrome.exe");
                Add(pf86, @"Google\Chrome\Application\chrome.exe");
                Add(local, @"Google\Chrome\Application\chrome.exe");
            }
            if (n.Contains("firefox") || n.Contains("فاير"))
            {
                Add(pf, @"Mozilla Firefox\firefox.exe");
                Add(pf86, @"Mozilla Firefox\firefox.exe");
                Add(local, @"Mozilla Firefox\firefox.exe");
            }
            if (n.Contains("edge") || n.Contains("ايدج"))
            {
                Add(pf86, @"Microsoft\Edge\Application\msedge.exe");
                Add(pf, @"Microsoft\Edge\Application\msedge.exe");
            }
            if (n.Contains("whatsapp") || n.Contains("واتس"))
                Add(local, @"WhatsApp\WhatsApp.exe");
            return list;
        }

        static string FindShortcut(string needle)
        {
            try
            {
                var roots = new[]
                {
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu), "Programs"),
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.StartMenu), "Programs")
                };
                foreach (var root in roots)
                {
                    if (!Directory.Exists(root)) continue;
                    foreach (var f in Directory.EnumerateFiles(root, "*.lnk", SearchOption.AllDirectories))
                    {
                        var name = Path.GetFileNameWithoutExtension(f);
                        if (name.IndexOf(needle, StringComparison.OrdinalIgnoreCase) >= 0) return f;
                    }
                }
            }
            catch { }
            return null;
        }
    }
}
