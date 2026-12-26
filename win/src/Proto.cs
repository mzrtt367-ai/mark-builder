using System;
using System.Collections.Generic;
using System.Text.Json.Nodes;

namespace Mark
{
    public sealed class ToolCallMsg
    {
        public string Id;
        public string Name;
        public JsonObject Args;
    }

    public sealed class LiveEvent
    {
        public bool SetupComplete;
        public readonly List<byte[]> Audio = new List<byte[]>();
        public string InputText;
        public string OutputText;
        public string ModelText;
        public bool TurnComplete;
        public bool Interrupted;
        public bool GenerationComplete;
        public readonly List<ToolCallMsg> Calls = new List<ToolCallMsg>();
        public readonly List<string> Cancelled = new List<string>();
        public bool GoAway;
        public string ResumptionHandle;
        public bool Resumable;
        public string Error;
    }

    /// <summary>Builds and parses the Gemini Live (BidiGenerateContent) JSON protocol. Pure, no Windows dependency.</summary>
    public static class Proto
    {
        public const string Endpoint =
            "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent";

        public static string Setup(string model, string voice, string systemPrompt, JsonArray tools,
                                   int silenceMs, int prefixPadMs, string resumeHandle)
        {
            var generation = new JsonObject
            {
                ["responseModalities"] = new JsonArray("AUDIO"),
                ["temperature"] = 0.2
            };
            if (!string.IsNullOrEmpty(voice))
                generation["speechConfig"] = new JsonObject
                {
                    ["voiceConfig"] = new JsonObject
                    {
                        ["prebuiltVoiceConfig"] = new JsonObject { ["voiceName"] = voice }
                    }
                };

            var setup = new JsonObject
            {
                ["model"] = model,
                ["generationConfig"] = generation,
                ["systemInstruction"] = new JsonObject
                {
                    ["parts"] = new JsonArray(new JsonObject { ["text"] = systemPrompt })
                },
                ["inputAudioTranscription"] = new JsonObject
                {
                    ["languageCodes"] = new JsonArray("ar-EG")
                },
                ["outputAudioTranscription"] = new JsonObject(),
                ["realtimeInputConfig"] = new JsonObject
                {
                    ["automaticActivityDetection"] = new JsonObject
                    {
                        ["silenceDurationMs"] = silenceMs,
                        ["prefixPaddingMs"] = prefixPadMs
                    }
                },
                ["tools"] = tools
            };
            if (!string.IsNullOrEmpty(resumeHandle))
                setup["sessionResumption"] = new JsonObject { ["handle"] = resumeHandle };

            return new JsonObject { ["setup"] = setup }.ToJsonString();
        }

        public static string Audio(byte[] pcm16)
        {
            return new JsonObject
            {
                ["realtimeInput"] = new JsonObject
                {
                    ["audio"] = new JsonObject
                    {
                        ["mimeType"] = "audio/pcm;rate=16000",
                        ["data"] = Convert.ToBase64String(pcm16)
                    }
                }
            }.ToJsonString();
        }

        public static string Video(byte[] jpeg)
        {
            return new JsonObject
            {
                ["realtimeInput"] = new JsonObject
                {
                    ["video"] = new JsonObject
                    {
                        ["mimeType"] = "image/jpeg",
                        ["data"] = Convert.ToBase64String(jpeg)
                    }
                }
            }.ToJsonString();
        }

        public static string TextTurn(string text)
        {
            return new JsonObject
            {
                ["clientContent"] = new JsonObject
                {
                    ["turns"] = new JsonArray(new JsonObject
                    {
                        ["role"] = "user",
                        ["parts"] = new JsonArray(new JsonObject { ["text"] = text })
                    }),
                    ["turnComplete"] = true
                }
            }.ToJsonString();
        }

        public static string ToolResponses(List<(string id, string name, JsonObject response)> results)
        {
            var arr = new JsonArray();
            foreach (var r in results)
            {
                var item = new JsonObject
                {
                    ["response"] = r.response ?? new JsonObject { ["result"] = "ok" }
                };
                if (!string.IsNullOrEmpty(r.id)) item["id"] = r.id;
                if (!string.IsNullOrEmpty(r.name)) item["name"] = r.name;
                arr.Add(item);
            }
            return new JsonObject { ["toolResponse"] = new JsonObject { ["functionResponses"] = arr } }.ToJsonString();
        }

        public static LiveEvent Parse(string json)
        {
            var ev = new LiveEvent();
            JsonNode node;
            try { node = JsonNode.Parse(json); }
            catch { return ev; }
            if (node is not JsonObject o) return ev;

            if (o.ContainsKey("setupComplete")) ev.SetupComplete = true;
            if (o["goAway"] != null) ev.GoAway = true;

            if (o["error"] is JsonObject err)
                ev.Error = Str(err, "message") ?? Str(err, "status") ?? "error";

            if (o["serverContent"] is JsonObject sc)
            {
                if (sc["interrupted"]?.GetValue<bool>() == true) ev.Interrupted = true;
                if (sc["turnComplete"]?.GetValue<bool>() == true) ev.TurnComplete = true;
                if (sc["generationComplete"]?.GetValue<bool>() == true) ev.GenerationComplete = true;

                if (sc["inputTranscription"] is JsonObject it) ev.InputText = Str(it, "text");
                if (sc["outputTranscription"] is JsonObject ot) ev.OutputText = Str(ot, "text");

                if (sc["modelTurn"] is JsonObject mt && mt["parts"] is JsonArray parts)
                {
                    foreach (var p in parts)
                    {
                        if (p is not JsonObject po) continue;
                        if (po["inlineData"] is JsonObject id)
                        {
                            var b64 = Str(id, "data");
                            if (!string.IsNullOrEmpty(b64))
                            {
                                try { ev.Audio.Add(Convert.FromBase64String(b64)); } catch { }
                            }
                        }
                        var txt = Str(po, "text");
                        if (!string.IsNullOrEmpty(txt)) ev.ModelText = (ev.ModelText ?? "") + txt;
                    }
                }
            }

            if (o["toolCall"] is JsonObject tc && tc["functionCalls"] is JsonArray calls)
            {
                foreach (var c in calls)
                {
                    if (c is not JsonObject co) continue;
                    ev.Calls.Add(new ToolCallMsg
                    {
                        Id = Str(co, "id"),
                        Name = Str(co, "name"),
                        Args = co["args"] as JsonObject
                    });
                }
            }

            if (o["toolCallCancellation"] is JsonObject cc && cc["ids"] is JsonArray ids)
                foreach (var i in ids) { try { ev.Cancelled.Add(i.GetValue<string>()); } catch { } }

            if (o["sessionResumptionUpdate"] is JsonObject ru)
            {
                ev.ResumptionHandle = Str(ru, "newHandle");
                ev.Resumable = ru["resumable"]?.GetValue<bool>() == true;
            }

            return ev;
        }

        static string Str(JsonObject o, string key)
        {
            try
            {
                var v = o[key];
                if (v == null) return null;
                return v.GetValueKind() == System.Text.Json.JsonValueKind.String ? v.GetValue<string>() : v.ToJsonString();
            }
            catch { return null; }
        }
    }
}
