using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Web.Script.Serialization;
using AgyPeriShared;

namespace AgyPeriHook
{
    internal static class Program
    {
        private static int Main(string[] args)
        {
            string rawInput = "";
            string hookEventName = "";

            try
            {
                Console.OutputEncoding = new UTF8Encoding(false);

                if (Console.IsInputRedirected)
                {
                    using (StreamReader reader = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false), true))
                    {
                        rawInput = reader.ReadToEnd();
                    }
                }

                JavaScriptSerializer serializer = new JavaScriptSerializer();
                serializer.MaxJsonLength = 1024 * 1024 * 8;

                Dictionary<string, object> payload = null;
                if (!string.IsNullOrEmpty(rawInput))
                {
                    try
                    {
                        payload = serializer.Deserialize<Dictionary<string, object>>(rawInput);
                    }
                    catch (Exception ex)
                    {
                        LogHookError("JSON parse failed: " + ex.Message);
                        payload = null;
                    }
                }

                if (payload != null && payload.ContainsKey("hookEventName") && payload["hookEventName"] != null)
                {
                    hookEventName = payload["hookEventName"].ToString();
                }

                Dictionary<string, object> compact = BuildCompactEvent(payload, hookEventName, serializer);
                string compactJson = serializer.Serialize(compact);

                bool isDryRun = false;
                if (args != null)
                {
                    foreach (string a in args)
                    {
                        if (string.Equals(a, "--dry-run", StringComparison.OrdinalIgnoreCase))
                        {
                            isDryRun = true;
                            break;
                        }
                    }
                }

                if (isDryRun)
                {
                    Console.Error.Write(compactJson);
                }
                else
                {
                    // Attach local Language Server endpoint ONLY for in-memory Named Pipe IPC
                    // (never written to pending_events.jsonl on disk and never emitted in --dry-run).
                    string pipeJson = compactJson;
                    string lsAddr = Environment.GetEnvironmentVariable("ANTIGRAVITY_LS_ADDRESS");
                    string lsToken = Environment.GetEnvironmentVariable("ANTIGRAVITY_CSRF_TOKEN");
                    if (!string.IsNullOrEmpty(lsAddr) && !string.IsNullOrEmpty(lsToken))
                    {
                        Dictionary<string, object> pipeEnvelope = new Dictionary<string, object>(compact);
                        pipeEnvelope["_lsAddr"] = lsAddr;
                        pipeEnvelope["_lsToken"] = lsToken;
                        pipeJson = serializer.Serialize(pipeEnvelope);
                    }

                    bool daemonRunning = IsDaemonRunning();
                    if (!daemonRunning)
                    {
                        WritePendingEvent(compactJson);
                        TryStartDaemon();
                    }
                    else
                    {
                        if (!TrySendPipe(pipeJson))
                        {
                            WritePendingEvent(compactJson);
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                // Fail open silently so Antigravity is never delayed or blocked
                LogHookError("Unhandled hook error: " + ex.Message);
            }

            if (string.Equals(hookEventName, "Stop", StringComparison.OrdinalIgnoreCase))
            {
                Console.Write("{\"decision\":\"stop\"}");
            }
            else if (string.Equals(hookEventName, "PreToolUse", StringComparison.OrdinalIgnoreCase))
            {
                Console.Write("{\"decision\":\"allow\"}");
            }
            else
            {
                Console.Write("{}");
            }

            return 0;
        }

        private static Dictionary<string, object> BuildCompactEvent(
            Dictionary<string, object> src,
            string eventName,
            JavaScriptSerializer serializer)
        {
            Dictionary<string, object> ev = new Dictionary<string, object>();
            ev["ts"] = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            ev["hookEventName"] = string.IsNullOrEmpty(eventName) ? "Unknown" : eventName;

            if (src == null)
            {
                return ev;
            }

            CopyField(src, ev, "conversationId");
            CopyField(src, ev, "modelName");
            CopyField(src, ev, "invocationNum");
            CopyField(src, ev, "stepIdx");
            CopyField(src, ev, "terminationReason");
            CopyField(src, ev, "fullyIdle");
            CopyField(src, ev, "continuationActive");
            CopyField(src, ev, "error");
            CopyField(src, ev, "cwd");

            if (src.ContainsKey("lastUserInput") && src["lastUserInput"] != null)
            {
                ev["lastUserInput"] = CleanSingleLine(src["lastUserInput"].ToString(), 120);
            }

            if (src.ContainsKey("toolCall") && src["toolCall"] is Dictionary<string, object>)
            {
                Dictionary<string, object> tc = (Dictionary<string, object>)src["toolCall"];
                string toolName = tc.ContainsKey("name") && tc["name"] != null ? tc["name"].ToString() : "";
                ev["toolName"] = toolName;
                ev["toolDetail"] = ExtractToolDetail(toolName, tc);

                if (tc.ContainsKey("args") && tc["args"] is Dictionary<string, object>)
                {
                    Dictionary<string, object> args = (Dictionary<string, object>)tc["args"];
                    if (toolName == "update_focus" && args.ContainsKey("focus") && args["focus"] != null)
                    {
                        ev["focusText"] = CleanSingleLine(args["focus"].ToString(), 90);
                    }
                    else if (toolName == "update_steps" && args.ContainsKey("steps") && args["steps"] is ArrayList)
                    {
                        ArrayList steps = (ArrayList)args["steps"];
                        int total = 0;
                        int done = 0;
                        string currentTitle = "";
                        foreach (object item in steps)
                        {
                            Dictionary<string, object> st = item as Dictionary<string, object>;
                            if (st == null) continue;
                            total++;
                            string status = st.ContainsKey("status") && st["status"] != null ? st["status"].ToString() : "";
                            string title = st.ContainsKey("title") && st["title"] != null ? st["title"].ToString() : "";
                            if (status == "done" || status == "skipped") done++;
                            else if (status == "in_progress" && currentTitle.Length == 0) currentTitle = CleanSingleLine(title, 64);
                        }
                        if (total > 0)
                        {
                            ev["stepsTotal"] = total;
                            ev["stepsDone"] = done;
                            if (currentTitle.Length > 0) ev["currentStep"] = currentTitle;
                        }
                    }
                }
            }

            if ((eventName == "Stop" || eventName == "PreInvocation" || eventName == "PostToolUse") &&
                src.ContainsKey("transcriptPath") && src["transcriptPath"] != null)
            {
                string tpath = src["transcriptPath"].ToString();
                string toolNameForScan = ev.ContainsKey("toolName") && ev["toolName"] != null ? ev["toolName"].ToString() : "";
                bool needAsyncScan =
                    eventName == "Stop" ||
                    eventName == "PreInvocation" ||
                    (eventName == "PostToolUse" && IsAsyncLifecycleTool(toolNameForScan));
                InspectTranscriptTail(tpath, serializer, ev, needAsyncScan);
            }

            return ev;
        }

        private static bool IsAsyncLifecycleTool(string toolName)
        {
            if (string.IsNullOrEmpty(toolName)) return false;
            return toolName == "invoke_subagent" ||
                   toolName == "run_command" ||
                   toolName == "run_workflow" ||
                   toolName == "swarm" ||
                   toolName == "schedule" ||
                   toolName == "manage_subagents" ||
                   toolName == "manage_task";
        }

        private static readonly Regex RxSubagentCreatedId = new Regex(
            @"\\?""conversationId\\?""\s*:\s*\\?""([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\\?""",
            RegexOptions.Compiled);

        private static readonly Regex RxSenderUuid = new Regex(
            @"sender=([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})(?![/\w-])",
            RegexOptions.Compiled);

        private static readonly Regex RxBgTaskStart = new Regex(
            @"Tool is running as a background task with task id:\s*([A-Za-z0-9_./-]+)",
            RegexOptions.Compiled);

        private static readonly Regex RxBgTaskDone = new Regex(
            @"Task id \\?""([^""\\]+)\\?"" (?:finished|was canceled|was cancelled|exited|failed)|Task \\?""([^""\\]+)\\?"" (?:cancelled|canceled|killed)|sender=([0-9a-fA-F-]{36}/task-[0-9]+)",
            RegexOptions.Compiled);

        private static void InspectTranscriptTail(
            string transcriptPath,
            JavaScriptSerializer serializer,
            Dictionary<string, object> ev,
            bool extractAsyncState)
        {
            try
            {
                if (string.IsNullOrEmpty(transcriptPath) || !File.Exists(transcriptPath)) return;

                byte[] tailBytes;
                using (FileStream fs = new FileStream(transcriptPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                {
                    long len = fs.Length;
                    int maxBytes = extractAsyncState ? 256 * 1024 : 48 * 1024;
                    int toRead = (int)Math.Min(len, maxBytes);
                    if (toRead <= 0) return;
                    fs.Seek(len - toRead, SeekOrigin.Begin);
                    tailBytes = new byte[toRead];
                    int offset = 0;
                    while (offset < toRead)
                    {
                        int r = fs.Read(tailBytes, offset, toRead - offset);
                        if (r <= 0) break;
                        offset += r;
                    }
                }

                string tailText = Encoding.UTF8.GetString(tailBytes);
                string[] lines = tailText.Split(new char[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);

                // 1. Backward pass: latest assistant response preview (stops at USER_INPUT)
                for (int i = lines.Length - 1; i >= 0; i--)
                {
                    string line = lines[i].Trim();
                    if (!line.StartsWith("{") || !line.EndsWith("}")) continue;

                    if (line.IndexOf("\"USER_INPUT\"", StringComparison.Ordinal) >= 0)
                    {
                        break;
                    }

                    if (line.IndexOf("\"PLANNER_RESPONSE\"", StringComparison.Ordinal) < 0)
                    {
                        continue;
                    }

                    try
                    {
                        Dictionary<string, object> obj = serializer.Deserialize<Dictionary<string, object>>(line);
                        if (obj != null && obj.ContainsKey("content") && obj["content"] != null)
                        {
                            string cleaned = CleanMarkdownSnippet(obj["content"].ToString(), 115);
                            if (cleaned.Length >= 4)
                            {
                                ev["responsePreview"] = cleaned;
                                break;
                            }
                        }
                    }
                    catch { }
                }

                if (!extractAsyncState) return;

                // 2. Forward pass: extract spawned subagents & unfinished non-daemon background tasks
                List<string> spawnedChildren = new List<string>();
                HashSet<string> spawnedSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                HashSet<string> completedChildren = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                HashSet<string> runningBgTasks = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                bool prevPlannerHadDaemon = false;

                for (int i = 0; i < lines.Length; i++)
                {
                    string line = lines[i].Trim();
                    if (!line.StartsWith("{") || !line.EndsWith("}")) continue;

                    if (line.IndexOf("All your subagents and background tasks have been stopped due to server restart", StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        spawnedChildren.Clear();
                        spawnedSet.Clear();
                        completedChildren.Clear();
                        runningBgTasks.Clear();
                        prevPlannerHadDaemon = false;
                        continue;
                    }

                    if (line.IndexOf("\"PLANNER_RESPONSE\"", StringComparison.Ordinal) >= 0)
                    {
                        prevPlannerHadDaemon = line.IndexOf("IsDaemon", StringComparison.Ordinal) >= 0 &&
                                               line.IndexOf("true", StringComparison.OrdinalIgnoreCase) >= 0;
                        continue;
                    }

                    if (line.IndexOf("Created the following subagent:", StringComparison.Ordinal) >= 0)
                    {
                        MatchCollection mc = RxSubagentCreatedId.Matches(line);
                        foreach (Match m in mc)
                        {
                            string cid = m.Groups[1].Value;
                            if (spawnedSet.Add(cid))
                            {
                                spawnedChildren.Add(cid);
                            }
                            completedChildren.Remove(cid);
                        }
                    }

                    if (line.IndexOf("Tool is running as a background task with task id:", StringComparison.Ordinal) >= 0)
                    {
                        if (!prevPlannerHadDaemon)
                        {
                            Match tm = RxBgTaskStart.Match(line);
                            if (tm.Success)
                            {
                                string tid = tm.Groups[1].Value.TrimEnd('\\', '"', ',', '.', ';');
                                if (tid.Length > 0) runningBgTasks.Add(tid);
                            }
                        }
                    }

                    if (line.IndexOf("\"SYSTEM_MESSAGE\"", StringComparison.Ordinal) >= 0 ||
                        line.IndexOf("cancelled", StringComparison.OrdinalIgnoreCase) >= 0 ||
                        line.IndexOf("canceled", StringComparison.OrdinalIgnoreCase) >= 0 ||
                        line.IndexOf("killed", StringComparison.OrdinalIgnoreCase) >= 0)
                    {
                        MatchCollection smc = RxSenderUuid.Matches(line);
                        foreach (Match sm in smc)
                        {
                            string cid = sm.Groups[1].Value;
                            if (spawnedSet.Contains(cid))
                            {
                                completedChildren.Add(cid);
                            }
                        }

                        MatchCollection tmc = RxBgTaskDone.Matches(line);
                        foreach (Match tm in tmc)
                        {
                            string tid = tm.Groups[1].Success ? tm.Groups[1].Value
                                       : tm.Groups[2].Success ? tm.Groups[2].Value
                                       : tm.Groups[3].Success ? tm.Groups[3].Value : "";
                            if (tid.Length > 0)
                            {
                                runningBgTasks.Remove(tid);
                            }
                        }
                    }
                }

                if (spawnedChildren.Count > 0)
                {
                    ev["spawnedChildren"] = spawnedChildren.ToArray();
                }
                if (completedChildren.Count > 0)
                {
                    string[] compArr = new string[completedChildren.Count];
                    completedChildren.CopyTo(compArr);
                    ev["completedChildren"] = compArr;
                }
                ev["activeBgTaskCount"] = runningBgTasks.Count;
            }
            catch { }
        }

        private static string CleanMarkdownSnippet(string raw, int maxLen)
        {
            if (string.IsNullOrEmpty(raw)) return "";
            string s = Regex.Replace(raw, @"```[\s\S]*?```", " ");
            s = Regex.Replace(s, @"\[([^\]]+)\]\([^\)]+\)", "$1");
            s = Regex.Replace(s, @"[#>*`~_]+", " ");
            s = Regex.Replace(s, @"\s+", " ").Trim();
            if (s.Length > maxLen)
            {
                s = s.Substring(0, maxLen - 1).TrimEnd() + "…";
            }
            return s;
        }

        private static string CleanSingleLine(string raw, int maxLen)
        {
            if (string.IsNullOrEmpty(raw)) return "";
            string s = Regex.Replace(raw, @"\s+", " ").Trim();
            if (s.Length > maxLen)
            {
                s = s.Substring(0, maxLen - 1).TrimEnd() + "…";
            }
            return s;
        }

        private static string ExtractToolDetail(string toolName, Dictionary<string, object> tc)
        {
            if (!tc.ContainsKey("args") || !(tc["args"] is Dictionary<string, object>))
            {
                return "";
            }

            Dictionary<string, object> args = (Dictionary<string, object>)tc["args"];
            string[] priorityKeys = new string[]
            {
                "focus", "toolSummary", "Path", "CommandLine", "query", "Description", "Role", "Action"
            };

            foreach (string key in priorityKeys)
            {
                if (args.ContainsKey(key) && args[key] != null)
                {
                    string val = CleanSingleLine(args[key].ToString(), 68);
                    if (val.Length == 0) continue;

                    if (key == "Path")
                    {
                        try { val = Path.GetFileName(val); } catch { }
                    }
                    return val;
                }
            }

            return "";
        }

        private static void CopyField(Dictionary<string, object> src, Dictionary<string, object> dst, string key)
        {
            if (src.ContainsKey(key) && src[key] != null)
            {
                dst[key] = src[key];
            }
        }

        private static bool IsDaemonRunning()
        {
            Mutex existing = null;
            try
            {
                if (Mutex.TryOpenExisting(PeriConstants.MutexName, out existing))
                {
                    return true;
                }
            }
            catch { }
            finally
            {
                if (existing != null) existing.Dispose();
            }
            return false;
        }

        private static bool TrySendPipe(string json)
        {
            try
            {
                using (NamedPipeClientStream pipe = new NamedPipeClientStream(".", PeriConstants.PipeName, PipeDirection.Out))
                {
                    pipe.Connect(PeriConstants.PipeConnectTimeoutMs);
                    byte[] bytes = Encoding.UTF8.GetBytes(json + "\n");
                    pipe.Write(bytes, 0, bytes.Length);
                    pipe.Flush();
                    return true;
                }
            }
            catch
            {
                return false;
            }
        }

        private static string GetDataDir()
        {
            string pluginData = Environment.GetEnvironmentVariable("PLUGIN_DATA");
            string dir = !string.IsNullOrEmpty(pluginData)
                ? pluginData
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), PeriConstants.DataFolderName);
            if (!Directory.Exists(dir))
            {
                Directory.CreateDirectory(dir);
            }
            return dir;
        }

        private static void WritePendingEvent(string json)
        {
            try
            {
                string path = Path.Combine(GetDataDir(), PeriConstants.PendingEventsFileName);
                // Enforce 256 KB cap so unattended hook writes never grow unbounded
                if (File.Exists(path))
                {
                    FileInfo fi = new FileInfo(path);
                    if (fi.Length > PeriConstants.MaxPendingBytes)
                    {
                        File.WriteAllText(path, json + Environment.NewLine, new UTF8Encoding(false));
                        return;
                    }
                }
                File.AppendAllText(path, json + Environment.NewLine, new UTF8Encoding(false));
            }
            catch { }
        }

        private static void LogHookError(string msg)
        {
            try
            {
                string logPath = Path.Combine(GetDataDir(), PeriConstants.LogFileName);
                if (File.Exists(logPath))
                {
                    FileInfo fi = new FileInfo(logPath);
                    if (fi.Length > PeriConstants.MaxLogBytes)
                    {
                        File.WriteAllText(logPath, "", new UTF8Encoding(false));
                    }
                }
                File.AppendAllText(logPath, DateTime.Now.ToString("s") + " [hook] " + msg + Environment.NewLine, new UTF8Encoding(false));
            }
            catch { }
        }

        private static void TryStartDaemon()
        {
            try
            {
                string exeDir = AppDomain.CurrentDomain.BaseDirectory;
                string hostExe = Path.Combine(exeDir, PeriConstants.HostExeName);
                if (!File.Exists(hostExe)) return;

                ProcessStartInfo psi = new ProcessStartInfo();
                psi.FileName = hostExe;
                psi.WorkingDirectory = Path.GetFullPath(Path.Combine(exeDir, ".."));
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
                Process.Start(psi);
            }
            catch (Exception ex)
            {
                LogHookError("Failed to start daemon: " + ex.Message);
            }
        }
    }
}
