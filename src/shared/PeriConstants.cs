namespace AgyPeriShared
{
    internal static class PeriConstants
    {
        public const string AppVersion = "0.1.1";
        public const string AppName = "Peri";
        public const string ProcessName = "agy-peri";
        public const string HostExeName = "agy-peri.exe";
        public const string DataFolderName = "AgyPeri";

        public const string MutexName = "Local\\AgyPeriDaemonMutex";
        public const string PipeName = "AgyPeriEvents";
        public const int DefaultHttpPort = 47891;

        public const string DefaultSkinId = "peri-obsidian";
        public const string DefaultVisibilityMode = "auto";

        public const string ConfigFileName = "config.json";
        public const string PendingEventsFileName = "pending_events.jsonl";
        public const string LogFileName = "peri.log";

        public const string UiHostName = "ui.peri.local";
        public const string SkinsHostName = "skins.peri.local";
        public const string UiEntryUrl = "https://ui.peri.local/index.html";

        public const int MaxPendingBytes = 256 * 1024;
        public const int MaxLogBytes = 512 * 1024;
        public const int PipeConnectTimeoutMs = 150;

        public const string AntigravityProcessToken = "Antigravity";
        public const string AntigravityWindowClass = "Chrome_WidgetWin_1";

        public const string StartupRegistryRunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        public const string StartupRegistryValueName = "AgyPeri";
    }
}
