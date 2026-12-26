using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;

namespace Mark
{
    /// <summary>
    /// Builds a real Android app: asks a code model for a working project, commits it to the
    /// mark-builder repo, runs build-apk.yml on GitHub, then downloads the APK artifact.
    /// </summary>
    public sealed class ApkBuilder
    {
        readonly Config _cfg;
        static readonly HttpClient Http = new HttpClient { Timeout = TimeSpan.FromMinutes(10) };
        public Action<string> Progress;

        public ApkBuilder(Config cfg) { _cfg = cfg; }

        public async Task<JsonObject> Build(string description)
        {
            try
            {
                Progress?.Invoke("بكتب كود التطبيق…");
                var files = await GenerateProject(description);
                if (files == null || files.Count == 0)
                    return R("error", "موديل الكود مرجعش مشروع صالح.");

                Progress?.Invoke("برفع المشروع على GitHub…");
                string commit = await CommitFiles(files, "Mark: " + Short(description, 60));
                Log.W("apk: committed " + files.Count + " files, commit " + Short(commit, 10));

                Progress?.Invoke("بشغّل البناء على GitHub…");
                long runId = await Dispatch();
                var artifact = await PollRun(runId);
                if (artifact == null)
                    return R("error", "البناء فشل على GitHub. شوف اللوج في الريبو.");

                Progress?.Invoke("بنزّل الـ APK…");
                string path = await Download(artifact.Value.id, artifact.Value.name);
                if (path == null) return R("error", "الـ APK اتبني بس التنزيل فشل.");

                Progress?.Invoke("خلص");
                return new JsonObject
                {
                    ["result"] = "ok",
                    ["message"] = "التطبيق اتبني واتحفظ في " + path,
                    ["path"] = path
                };
            }
            catch (Exception ex)
            {
                Log.E("apk.build", ex);
                return R("error", "البناء وقف: " + ex.Message);
            }
        }

        // ---------- 1. code generation ----------
        async Task<List<(string path, string content)>> GenerateProject(string description)
        {
            string prompt =
                "You are generating a small but REAL Android app project (Java, no external libraries, no AndroidX, " +
                "no Jetpack, no Kotlin, no Compose). The user asked in Arabic: \"" + description + "\".\n\n" +
                "Return ONLY minified JSON, no markdown, no commentary, in exactly this shape:\n" +
                "{\"files\":[{\"path\":\"app/src/main/AndroidManifest.xml\",\"content\":\"...\"}," +
                "{\"path\":\"app/src/main/java/com/jarvis/assistant/MainActivity.java\",\"content\":\"...\"}," +
                "{\"path\":\"app/src/main/res/values/strings.xml\",\"content\":\"...\"}]}\n\n" +
                "Rules:\n" +
                "- package must be com.jarvis.assistant, activity class MainActivity extends android.app.Activity.\n" +
                "- build the UI in code with LinearLayout/TextView/Button/EditText; do NOT reference layouts or drawables that are not in the JSON.\n" +
                "- use only android.* APIs available since API 21.\n" +
                "- the app must do the thing the user asked for in a basic but working way, and must not crash on open.\n" +
                "- Arabic UI strings, RTL friendly.\n" +
                "- manifest: no INTERNET permission unless needed; application label from @string/app_name, theme @android:style/Theme.Material.Light.\n" +
                "- strings.xml: app_name plus any strings you use.\n" +
                "- every \"content\" value must be a valid JSON string with \\n escapes; no trailing commas.";

            string answer = await NvidiaChat(prompt);
            string json = ExtractJson(answer);
            if (json == null) { Log.W("apk: model returned no json: " + Short(answer ?? "", 200)); return null; }

            var node = JsonNode.Parse(json) as JsonObject;
            var arr = node?["files"] as JsonArray;
            if (arr == null) return null;

            var list = new List<(string, string)>();
            foreach (var f in arr)
            {
                if (f is not JsonObject fo) continue;
                string p = fo["path"]?.GetValue<string>();
                string c = fo["content"]?.GetValue<string>();
                if (string.IsNullOrWhiteSpace(p) || c == null) continue;
                if (!p.StartsWith("app/src/main/")) continue;          // never touch gradle files
                if (p.Contains("..")) continue;
                list.Add((p.Replace('\\', '/'), c));
            }
            return list;
        }

        async Task<string> NvidiaChat(string prompt)
        {
            var models = new[] { "qwen/qwen4-35b-a3b", "nvidia/nemotron-3.5-lightning-30b-a3b", "z-ai/glm-5.3-flash" };
            var keys = new[] { _cfg.KeyNv1, _cfg.KeyNv2 };
            foreach (var model in models)
            {
                foreach (var key in keys)
                {
                    try
                    {
                        using var req = new HttpRequestMessage(HttpMethod.Post, "https://integrate.api.nvidia.com/v1/chat/completions");
                        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
                        var body = new JsonObject
                        {
                            ["model"] = model,
                            ["messages"] = new JsonArray(new JsonObject { ["role"] = "user", ["content"] = prompt }),
                            ["temperature"] = 0.2,
                            ["max_tokens"] = 4000
                        };
                        req.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                        using var resp = await Http.SendAsync(req);
                        string text = await resp.Content.ReadAsStringAsync();
                        if (!resp.IsSuccessStatusCode) { Log.W("nv " + model + " -> " + (int)resp.StatusCode); continue; }
                        var o = JsonNode.Parse(text);
                        var content = o?["choices"]?[0]?["message"]?["content"]?.GetValue<string>();
                        if (!string.IsNullOrWhiteSpace(content)) return content;
                    }
                    catch (Exception ex) { Log.E("nv." + model, ex); }
                }
            }
            return null;
        }

        static string ExtractJson(string s)
        {
            if (string.IsNullOrEmpty(s)) return null;
            int i = s.IndexOf('{'), j = s.LastIndexOf('}');
            if (i < 0 || j <= i) return null;
            string body = s.Substring(i, j - i + 1);
            try { JsonNode.Parse(body); return body; } catch { return null; }
        }

        // ---------- 2. commit ----------
        HttpClient Gh()
        {
            Http.DefaultRequestHeaders.Clear();
            Http.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", _cfg.KeyGithub);
            Http.DefaultRequestHeaders.UserAgent.ParseAdd("MarkDesktop/1.0");
            Http.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
            return Http;
        }

        async Task<string> CommitFiles(List<(string path, string content)> files, string message)
        {
            var http = Gh();
            string repo = _cfg.GithubRepo;
            var refObj = JsonNode.Parse(await http.GetStringAsync($"https://api.github.com/repos/{repo}/git/ref/heads/main"));
            string headSha = refObj["object"]["sha"].GetValue<string>();
            var commitObj = JsonNode.Parse(await http.GetStringAsync($"https://api.github.com/repos/{repo}/git/commits/{headSha}"));
            string baseTree = commitObj["tree"]["sha"].GetValue<string>();

            var treeItems = new JsonArray();
            foreach (var f in files)
            {
                var blobBody = new JsonObject { ["content"] = f.content, ["encoding"] = "utf-8" };
                using var blobResp = await http.PostAsync($"https://api.github.com/repos/{repo}/git/blobs",
                    new StringContent(blobBody.ToJsonString(), Encoding.UTF8, "application/json"));
                string blobText = await blobResp.Content.ReadAsStringAsync();
                if (!blobResp.IsSuccessStatusCode) throw new Exception("blob " + f.path + ": " + blobText);
                string blobSha = JsonNode.Parse(blobText)["sha"].GetValue<string>();
                treeItems.Add(new JsonObject { ["path"] = f.path, ["mode"] = "100644", ["type"] = "blob", ["sha"] = blobSha });
            }

            var treeBody = new JsonObject { ["base_tree"] = baseTree, ["tree"] = treeItems };
            using var treeResp = await http.PostAsync($"https://api.github.com/repos/{repo}/git/trees",
                new StringContent(treeBody.ToJsonString(), Encoding.UTF8, "application/json"));
            string treeText = await treeResp.Content.ReadAsStringAsync();
            if (!treeResp.IsSuccessStatusCode) throw new Exception("tree: " + treeText);
            string treeSha = JsonNode.Parse(treeText)["sha"].GetValue<string>();

            var commitBody = new JsonObject { ["message"] = message, ["tree"] = treeSha, ["parents"] = new JsonArray(headSha) };
            using var commitResp = await http.PostAsync($"https://api.github.com/repos/{repo}/git/commits",
                new StringContent(commitBody.ToJsonString(), Encoding.UTF8, "application/json"));
            string commitText = await commitResp.Content.ReadAsStringAsync();
            if (!commitResp.IsSuccessStatusCode) throw new Exception("commit: " + commitText);
            string newSha = JsonNode.Parse(commitText)["sha"].GetValue<string>();

            var patchBody = new JsonObject { ["sha"] = newSha, ["force"] = false };
            using var patchReq = new HttpRequestMessage(HttpMethod.Patch, $"https://api.github.com/repos/{repo}/git/refs/heads/main")
            { Content = new StringContent(patchBody.ToJsonString(), Encoding.UTF8, "application/json") };
            using var patchResp = await http.SendAsync(patchReq);
            if (!patchResp.IsSuccessStatusCode)
                throw new Exception("ref update: " + await patchResp.Content.ReadAsStringAsync());
            return newSha;
        }

        // ---------- 3. dispatch + poll ----------
        async Task<long> Dispatch()
        {
            var http = Gh();
            string url = $"https://api.github.com/repos/{_cfg.GithubRepo}/actions/workflows/{_cfg.GithubWorkflow}/dispatches";
            var body = new JsonObject { ["ref"] = "main" };
            using var resp = await http.PostAsync(url, new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json"));
            if (!resp.IsSuccessStatusCode)
                throw new Exception("dispatch: " + await resp.Content.ReadAsStringAsync());
            await Task.Delay(1500);
            var runs = JsonNode.Parse(await http.GetStringAsync($"https://api.github.com/repos/{_cfg.GithubRepo}/actions/runs?per_page=5"));
            var arr = runs?["workflow_runs"] as JsonArray;
            if (arr == null || arr.Count == 0) throw new Exception("no run started");
            return arr[0]["id"].GetValue<long>();
        }

        async Task<(long id, string name)?> PollRun(long runId)
        {
            var http = Gh();
            var deadline = DateTime.UtcNow.AddMinutes(9);
            while (DateTime.UtcNow < deadline)
            {
                await Task.Delay(6000);
                var run = JsonNode.Parse(await http.GetStringAsync($"https://api.github.com/repos/{_cfg.GithubRepo}/actions/runs/{runId}"));
                string status = run?["status"]?.GetValue<string>() ?? "";
                string conclusion = run?["conclusion"]?.GetValue<string>() ?? "";
                if (status == "completed")
                {
                    Log.W("apk: run " + runId + " " + conclusion);
                    if (conclusion != "success") return null;
                    var arts = JsonNode.Parse(await http.GetStringAsync($"https://api.github.com/repos/{_cfg.GithubRepo}/actions/runs/{runId}/artifacts"));
                    foreach (var a in arts?["artifacts"] as JsonArray ?? new JsonArray())
                    {
                        string name = a["name"]?.GetValue<string>() ?? "";
                        if (name.Contains(_cfg.GithubArtifact))
                            return (a["id"].GetValue<long>(), name);
                    }
                    return null;
                }
                Progress?.Invoke("البناء شغال… " + status);
            }
            return null;
        }

        async Task<string> Download(long artifactId, string name)
        {
            var http = Gh();
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "Mark");
            Directory.CreateDirectory(dir);
            string target = Path.Combine(dir, $"mark-{DateTime.Now:yyyyMMdd-HHmm}.zip");
            using var resp = await http.GetAsync($"https://api.github.com/repos/{_cfg.GithubRepo}/actions/artifacts/{artifactId}/zip");
            if (!resp.IsSuccessStatusCode) { Log.W("apk download " + (int)resp.StatusCode); return null; }
            using var fs = File.Create(target);
            await resp.Content.CopyToAsync(fs);
            return target;
        }

        static JsonObject R(string result, string message) => new JsonObject { ["result"] = result, ["message"] = message };
        static string Short(string s, int n) => string.IsNullOrEmpty(s) ? "" : (s.Length <= n ? s : s.Substring(0, n));
    }
}
