using System;
using System.IO;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Mark
{
    /// <summary>Settings + baked-in defaults. Empty user value falls back to the built-in one.</summary>
    public sealed class Config
    {
        // ---- baked-in defaults, injected at build time from secrets; never in git ----
        public const string B_GEMINI = BuildKeys.Gemini;
        public const string B_NV1 = BuildKeys.Nvidia1;
        public const string B_NV2 = BuildKeys.Nvidia2;
        public const string B_GITHUB = BuildKeys.Github;
        // ---------------------------------------------------------------------------------

        public string GeminiKey = "";
        public string NvidiaKey1 = "";
        public string NvidiaKey2 = "";
        public string GithubToken = "";

        public string Model = "models/gemini-3.8-live";
        public string Voice = "Fenrir";
        public bool VoiceEnabled = true;
        public bool NoiseSuppression = true;
        public bool HalfDuplex = true;   // do not stream the mic while Mark is talking (stops self-interruption)
        public int SilenceMs = 400;         // Gemini end-of-speech wait
        public int PrefixPadMs = 100;
        public string HotkeyStop = "Ctrl+Alt+Space";
        public int PanelX = -1;
        public int PanelY = -1;
        public bool Armed = true;
        public int MicDevice = -1;          // -1 = default capture device
        public string GithubRepo = "mzrtt367-ai/mark-builder";
        public string GithubWorkflow = "build-apk.yml";
        public string GithubArtifact = "mark-debug-apk";

        public string KeyGemini => string.IsNullOrWhiteSpace(GeminiKey) ? B_GEMINI : GeminiKey.Trim();
        public string KeyNv1 => string.IsNullOrWhiteSpace(NvidiaKey1) ? B_NV1 : NvidiaKey1.Trim();
        public string KeyNv2 => string.IsNullOrWhiteSpace(NvidiaKey2) ? B_NV2 : NvidiaKey2.Trim();
        public string KeyGithub => string.IsNullOrWhiteSpace(GithubToken) ? B_GITHUB : GithubToken.Trim();

        public static string Dir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "MarkDesktop");
        public static string FilePath => Path.Combine(Dir, "config.json");

        public static Config Load()
        {
            var c = new Config();
            try
            {
                if (File.Exists(FilePath))
                {
                    var node = JsonNode.Parse(File.ReadAllText(FilePath)) as JsonObject;
                    if (node != null)
                    {
                        c.GeminiKey = Str(node, "geminiKey", c.GeminiKey);
                        c.NvidiaKey1 = Str(node, "nvidiaKey1", c.NvidiaKey1);
                        c.NvidiaKey2 = Str(node, "nvidiaKey2", c.NvidiaKey2);
                        c.GithubToken = Str(node, "githubToken", c.GithubToken);
                        c.Model = Str(node, "model", c.Model);
                        c.Voice = Str(node, "voice", c.Voice);
                        c.VoiceEnabled = Bool(node, "voiceEnabled", c.VoiceEnabled);
                        c.NoiseSuppression = Bool(node, "noiseSuppression", c.NoiseSuppression);
                        c.HalfDuplex = Bool(node, "halfDuplex", c.HalfDuplex);
                        c.SilenceMs = Int(node, "silenceMs", c.SilenceMs);
                        c.PrefixPadMs = Int(node, "prefixPadMs", c.PrefixPadMs);
                        c.HotkeyStop = Str(node, "hotkeyStop", c.HotkeyStop);
                        c.PanelX = Int(node, "panelX", c.PanelX);
                        c.PanelY = Int(node, "panelY", c.PanelY);
                        c.Armed = Bool(node, "armed", c.Armed);
                        c.MicDevice = Int(node, "micDevice", c.MicDevice);
                        c.GithubRepo = Str(node, "githubRepo", c.GithubRepo);
                        c.GithubWorkflow = Str(node, "githubWorkflow", c.GithubWorkflow);
                        c.GithubArtifact = Str(node, "githubArtifact", c.GithubArtifact);
                    }
                }
            }
            catch (Exception ex) { Log.E("config.load", ex); }
            return c;
        }

        public void Save()
        {
            try
            {
                Directory.CreateDirectory(Dir);
                var o = new JsonObject
                {
                    ["geminiKey"] = GeminiKey, ["nvidiaKey1"] = NvidiaKey1, ["nvidiaKey2"] = NvidiaKey2,
                    ["githubToken"] = GithubToken, ["model"] = Model, ["voice"] = Voice,
                    ["voiceEnabled"] = VoiceEnabled, ["noiseSuppression"] = NoiseSuppression, ["halfDuplex"] = HalfDuplex,
                    ["silenceMs"] = SilenceMs, ["prefixPadMs"] = PrefixPadMs, ["hotkeyStop"] = HotkeyStop,
                    ["panelX"] = PanelX, ["panelY"] = PanelY, ["armed"] = Armed, ["micDevice"] = MicDevice,
                    ["githubRepo"] = GithubRepo, ["githubWorkflow"] = GithubWorkflow, ["githubArtifact"] = GithubArtifact
                };
                File.WriteAllText(FilePath, o.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
            }
            catch (Exception ex) { Log.E("config.save", ex); }
        }

        static string Str(JsonObject o, string k, string d) { try { return o[k]?.GetValue<string>() ?? d; } catch { return d; } }
        static bool Bool(JsonObject o, string k, bool d) { try { return o[k]?.GetValue<bool>() ?? d; } catch { return d; } }
        static int Int(JsonObject o, string k, int d) { try { return o[k]?.GetValue<int>() ?? d; } catch { return d; } }
    }
}
