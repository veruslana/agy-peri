using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.IO.Pipes;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using AgyPeriShared;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;
using Microsoft.Win32;
using Forms = System.Windows.Forms;

namespace AgyPeri
{
    public class PeriConfig
    {
        public double Left { get; set; }
        public double Top { get; set; }
        public bool HasPosition { get; set; }
        public string VisibilityMode { get; set; } // "auto" or "always"
        public string SkinId { get; set; }
        public string Language { get; set; } // "zh-CN", "en", or any locales/<id>.json
        public bool Muted { get; set; }
        public int[] Milestones { get; set; }
        public int HttpPort { get; set; }

        public PeriConfig()
        {
            VisibilityMode = PeriConstants.DefaultVisibilityMode;
            SkinId = PeriConstants.DefaultSkinId;
            Language = "";
            Muted = false;
            Milestones = new int[] { 5, 10, 20 };
            HttpPort = PeriConstants.DefaultHttpPort;
        }
    }

    public class PeriWindow : Window
    {
        private readonly string _pluginRoot;
        private readonly string _dataDir;
        private readonly string _configPath;
        private readonly bool _debugMode;
        private readonly JavaScriptSerializer _json = new JavaScriptSerializer();

        private WebView2CompositionControl _webView;
        private bool _webReady;
        private readonly Queue<string> _queuedEvents = new Queue<string>();

        private Forms.NotifyIcon _trayIcon;
        private Forms.ToolStripMenuItem _toggleItem;
        private Forms.ToolStripMenuItem _focusItem;
        private Forms.ToolStripMenuItem _modeAutoItem;
        private Forms.ToolStripMenuItem _modeAlwaysItem;
        private Forms.ToolStripMenuItem _skinsMenu;
        private Forms.ToolStripMenuItem _openSkinsItem;
        private Forms.ToolStripMenuItem _langMenu;
        private Forms.ToolStripMenuItem _demoMenu;
        private Forms.ToolStripMenuItem _demoWorkItem;
        private Forms.ToolStripMenuItem _demoDoneItem;
        private Forms.ToolStripMenuItem _demoWait5Item;
        private Forms.ToolStripMenuItem _demoErrItem;
        private Forms.ToolStripMenuItem _startupItem;
        private Forms.ToolStripMenuItem _quitItem;
        private List<Dictionary<string, object>> _locales = new List<Dictionary<string, object>>();

        private DispatcherTimer _focusPollTimer;
        private DispatcherTimer _hoverGuardTimer;
        private int _outsideTicks;
        private bool _isDragging;
        private IntPtr _selfHwnd = IntPtr.Zero;
        private POINT _dragStartScreen;
        private POINT _dragStartWinPhys;
        private int _lastDragMouseX;
        private int _lastDragMouseY;
        private double _cachedDpiX = 1.0;
        private double _cachedDpiY = 1.0;
        private int _dragMinPhysX, _dragMaxPhysX, _dragMinPhysY, _dragMaxPhysY;

        private PeriConfig _config;
        private bool _isExpanded;
        private bool _forceHidden;
        private bool _isOverlayShown;
        private bool _hasActivity;
        private bool _agyIsForeground;
        private bool _previewForced;
        private IntPtr _lastAgyHwnd = IntPtr.Zero;
        private IntPtr _lastCheckedFgHwnd = IntPtr.Zero;
        private bool _lastCheckedFgIsAgy;
        private int _pollTickCount;
        private int _enumInFlight;
        private bool _hasSeenAgyWindow;
        private int _emptyAgyPollStreak;
        private bool _isShuttingDown;
        private const int AgyExitGracePolls = 3;
        private List<Dictionary<string, object>> _agyWindows = new List<Dictionary<string, object>>();
        private string _lastWindowsSignature = "";
        private TcpListener _loopbackListener;

        private class LsEndpoint
        {
            public string Address;
            public string Token;
        }

        private class ConvMeta
        {
            public string Id;
            public string ParentId;
            public string RootId;
            public string Title;
            public string RunState;
        }

        private readonly object _lsLock = new object();
        private LsEndpoint _defaultLsEndpoint;
        private readonly Dictionary<string, LsEndpoint> _convLsEndpoints = new Dictionary<string, LsEndpoint>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, ConvMeta> _convMetaCache = new Dictionary<string, ConvMeta>(StringComparer.OrdinalIgnoreCase);
        private readonly HashSet<string> _watchedRootIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private DispatcherTimer _bgTreePollTimer;
        private int _bgTreePollInFlight;

        private const double CanvasW = 364;
        private const double CanvasH = 490;
        private Rect _hitRect = new Rect(CanvasW - 20 - 226, CanvasH - 20 - 52, 226, 52);
        private bool _anchorRight = true;
        private bool _anchorBottom = true;

        private CancellationTokenSource _pipeCts = new CancellationTokenSource();

        public PeriWindow(string pluginRoot, bool showImmediately, bool debugMode)
        {
            _pluginRoot = pluginRoot;
            _debugMode = debugMode;
            _dataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), PeriConstants.DataFolderName);
            if (!Directory.Exists(_dataDir)) Directory.CreateDirectory(_dataDir);
            _configPath = Path.Combine(_dataDir, PeriConstants.ConfigFileName);
            _json.MaxJsonLength = 1024 * 1024 * 4;

            _config = LoadConfig();
            _locales = DiscoverLocales();
            EnsureValidLanguage();
            RegisterLsEndpoint(
                "",
                Environment.GetEnvironmentVariable("ANTIGRAVITY_LS_ADDRESS"),
                Environment.GetEnvironmentVariable("ANTIGRAVITY_CSRF_TOKEN"));
            _agyIsForeground = DetectAntigravityForeground();
            if (showImmediately)
            {
                _previewForced = true;
            }

            Title = PeriConstants.AppName;
            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = System.Windows.Media.Brushes.Transparent;
            Topmost = true;
            ShowInTaskbar = false;
            ResizeMode = ResizeMode.NoResize;
            Width = CanvasW;
            Height = CanvasH;
            Opacity = 0;

            PositionWindowInitial();

            _webView = new WebView2CompositionControl();
            _webView.DefaultBackgroundColor = System.Drawing.Color.Transparent;
            _webView.Focusable = false;
            Content = _webView;

            SourceInitialized += OnSourceInitialized;
            Loaded += OnLoaded;
            Closing += OnWindowClosing;

            InitTrayIcon();
        }

        private Rect GetVirtualBounds()
        {
            return new Rect(
                SystemParameters.VirtualScreenLeft,
                SystemParameters.VirtualScreenTop,
                SystemParameters.VirtualScreenWidth,
                SystemParameters.VirtualScreenHeight);
        }

        private void PositionWindowInitial()
        {
            Rect workArea = SystemParameters.WorkArea;
            if (_config.HasPosition && IsSavedPositionOnAnyMonitor(_config.Left, _config.Top))
            {
                Left = _config.Left;
                Top = _config.Top;
            }
            else
            {
                Left = workArea.Right - CanvasW - 4;
                Top = workArea.Bottom - CanvasH - 4;
            }
            ComputeAnchorFlags();
        }

        private bool IsSavedPositionOnAnyMonitor(double savedLeft, double savedTop)
        {
            try
            {
                double dpiX = _cachedDpiX > 0 ? _cachedDpiX : 1.0;
                double dpiY = _cachedDpiY > 0 ? _cachedDpiY : 1.0;
                int physCx = (int)Math.Round((savedLeft + _hitRect.X + _hitRect.Width / 2.0) * dpiX);
                int physCy = (int)Math.Round((savedTop + _hitRect.Y + _hitRect.Height / 2.0) * dpiY);
                System.Drawing.Point pt = new System.Drawing.Point(physCx, physCy);
                foreach (Forms.Screen s in Forms.Screen.AllScreens)
                {
                    if (s.WorkingArea.Contains(pt)) return true;
                }
            }
            catch { }
            return false;
        }

        private void ComputeAnchorFlags()
        {
            try
            {
                System.Drawing.Point physCenter;
                PresentationSource ps = PresentationSource.FromVisual(this);
                if (ps != null && ps.CompositionTarget != null)
                {
                    System.Windows.Point scrPt = PointToScreen(new System.Windows.Point(
                        _hitRect.X + _hitRect.Width / 2.0,
                        _hitRect.Y + _hitRect.Height / 2.0));
                    physCenter = new System.Drawing.Point((int)Math.Round(scrPt.X), (int)Math.Round(scrPt.Y));
                }
                else
                {
                    physCenter = new System.Drawing.Point(
                        (int)Math.Round(Left + _hitRect.X + _hitRect.Width / 2.0),
                        (int)Math.Round(Top + _hitRect.Y + _hitRect.Height / 2.0));
                }

                Forms.Screen scr = Forms.Screen.FromPoint(physCenter);
                _anchorRight = physCenter.X > (scr.WorkingArea.Left + scr.WorkingArea.Width / 2.0);
                _anchorBottom = physCenter.Y > (scr.WorkingArea.Top + scr.WorkingArea.Height / 2.0);
            }
            catch
            {
                _anchorRight = true;
                _anchorBottom = true;
            }
        }

        private void OnSourceInitialized(object sender, EventArgs e)
        {
            _selfHwnd = new WindowInteropHelper(this).Handle;
            int exStyle = GetWindowLong(_selfHwnd, GWL_EXSTYLE);
            exStyle |= WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
            SetWindowLong(_selfHwnd, GWL_EXSTYLE, exStyle);

            HwndSource src = HwndSource.FromHwnd(_selfHwnd);
            if (src != null)
            {
                src.AddHook(WndProc);
            }
        }

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == WM_MOUSEACTIVATE)
            {
                handled = true;
                return new IntPtr(MA_NOACTIVATE);
            }
            if (msg == WM_NCHITTEST && !_isDragging)
            {
                int lp = lParam.ToInt32();
                int sx = (short)(lp & 0xFFFF);
                int sy = (short)((lp >> 16) & 0xFFFF);

                double lx;
                double ly;
                try
                {
                    // WPF PointFromScreen handles per-monitor mixed DPI (e.g. 150% + 100%) accurately
                    System.Windows.Point localPt = PointFromScreen(new System.Windows.Point(sx, sy));
                    lx = localPt.X;
                    ly = localPt.Y;
                }
                catch
                {
                    lx = (sx / _cachedDpiX) - Left;
                    ly = (sy / _cachedDpiY) - Top;
                }

                // Small grace halo around the visible capsule/card; all empty canvas pixels pass straight through!
                double grace = _isExpanded ? 8.0 : 4.0;
                if (lx < _hitRect.Left - grace || lx > _hitRect.Right + grace ||
                    ly < _hitRect.Top - grace || ly > _hitRect.Bottom + grace)
                {
                    handled = true;
                    return new IntPtr(HTTRANSPARENT);
                }
            }
            return IntPtr.Zero;
        }

        private async void OnLoaded(object sender, RoutedEventArgs e)
        {
            try
            {
                Environment.SetEnvironmentVariable("WEBVIEW2_DEFAULT_BACKGROUND_COLOR", "00FFFFFF");
                string userDataDir = Path.Combine(_dataDir, "WebView2UserData");
                CoreWebView2Environment env = await CoreWebView2Environment.CreateAsync(null, userDataDir, null);
                await _webView.EnsureCoreWebView2Async(env);

                _webView.DefaultBackgroundColor = System.Drawing.Color.Transparent;

                CoreWebView2 core = _webView.CoreWebView2;
                core.Settings.AreDefaultContextMenusEnabled = false;
                core.Settings.AreDevToolsEnabled = _debugMode;
                core.Settings.IsStatusBarEnabled = false;
                core.Settings.IsZoomControlEnabled = false;
                core.Settings.AreBrowserAcceleratorKeysEnabled = false;

                string uiDir = Path.Combine(_pluginRoot, "ui");
                string skinsDir = Path.Combine(_pluginRoot, "skins");
                core.SetVirtualHostNameToFolderMapping(PeriConstants.UiHostName, uiDir, CoreWebView2HostResourceAccessKind.Allow);
                core.SetVirtualHostNameToFolderMapping(PeriConstants.SkinsHostName, skinsDir, CoreWebView2HostResourceAccessKind.Allow);

                _webView.WebMessageReceived += OnWebMessageReceived;
                core.NavigationCompleted += OnNavigationCompleted;

                core.Navigate(PeriConstants.UiEntryUrl);
            }
            catch (Exception ex)
            {
                LogError("WebView2 init error: " + ex.ToString());
                Forms.MessageBox.Show("Peri failed to initialize WebView2:\n" + ex.Message, "Peri", Forms.MessageBoxButtons.OK, Forms.MessageBoxIcon.Error);
            }

            StartPipeServer();
            StartLoopbackHttpServer();
            StartFocusMonitor();
            StartHoverGuardTimer();
            InitBgTreePollTimer();
        }

        private void OnNavigationCompleted(object sender, CoreWebView2NavigationCompletedEventArgs e)
        {
            _webReady = true;
            PushInitPayload();
            DrainPendingEventsFile();
            while (_queuedEvents.Count > 0)
            {
                PostToJs(_queuedEvents.Dequeue());
            }

            UpdateOverlayVisibility(true);
        }

        private void PushInitPayload()
        {
            _locales = DiscoverLocales();
            EnsureValidLanguage();
            _agyWindows = EnumerateAgyWindows();
            _lastWindowsSignature = BuildWindowsSignature(_agyWindows);
            if (_agyWindows.Count > 0)
            {
                _hasSeenAgyWindow = true;
                _emptyAgyPollStreak = 0;
            }
            RebuildWindowsTraySubmenu();
            ApplyTrayLocale();
            Dictionary<string, object> msg = new Dictionary<string, object>();
            msg["type"] = "init";
            msg["config"] = _config;
            msg["skins"] = DiscoverSkins();
            msg["locales"] = _locales;
            msg["agyWindows"] = _agyWindows;
            msg["agyForeground"] = _agyIsForeground;
            msg["anchorRight"] = _anchorRight;
            msg["anchorBottom"] = _anchorBottom;
            PostToJs(_json.Serialize(msg));
        }

        private List<Dictionary<string, object>> DiscoverLocales()
        {
            List<Dictionary<string, object>> list = new List<Dictionary<string, object>>();
            string localesDir = Path.Combine(_pluginRoot, "locales");
            if (!Directory.Exists(localesDir)) return list;

            string[] files = Directory.GetFiles(localesDir, "*.json");
            Array.Sort(files, StringComparer.OrdinalIgnoreCase);
            foreach (string file in files)
            {
                try
                {
                    string text = File.ReadAllText(file, Encoding.UTF8);
                    Dictionary<string, object> loc = _json.Deserialize<Dictionary<string, object>>(text);
                    if (loc != null)
                    {
                        string id = Path.GetFileNameWithoutExtension(file);
                        if (!loc.ContainsKey("id") || loc["id"] == null) loc["id"] = id;
                        list.Add(loc);
                    }
                }
                catch (Exception ex)
                {
                    LogError("Locale parse error (" + file + "): " + ex.Message);
                }
            }
            return list;
        }

        private void EnsureValidLanguage()
        {
            if (string.IsNullOrEmpty(_config.Language))
            {
                string uiLang = CultureInfo.CurrentUICulture.Name;
                _config.Language = uiLang.StartsWith("zh", StringComparison.OrdinalIgnoreCase) ? "zh-CN" : "en";
            }

            bool exists = false;
            foreach (Dictionary<string, object> loc in _locales)
            {
                if (loc.ContainsKey("id") && string.Equals(loc["id"].ToString(), _config.Language, StringComparison.OrdinalIgnoreCase))
                {
                    _config.Language = loc["id"].ToString();
                    exists = true;
                    break;
                }
            }
            if (!exists && _locales.Count > 0 && _locales[0].ContainsKey("id"))
            {
                _config.Language = _locales[0]["id"].ToString();
            }
        }

        private string T(string key, string fallback)
        {
            Dictionary<string, object> active = null;
            Dictionary<string, object> enFallback = null;
            foreach (Dictionary<string, object> loc in _locales)
            {
                if (!loc.ContainsKey("id") || loc["id"] == null) continue;
                string id = loc["id"].ToString();
                if (string.Equals(id, _config.Language, StringComparison.OrdinalIgnoreCase)) active = loc;
                if (string.Equals(id, "en", StringComparison.OrdinalIgnoreCase)) enFallback = loc;
            }
            string v = LookupString(active, key);
            if (v != null) return v;
            v = LookupString(enFallback, key);
            if (v != null) return v;
            return fallback;
        }

        private static string LookupString(Dictionary<string, object> loc, string key)
        {
            if (loc == null || !loc.ContainsKey("strings")) return null;
            Dictionary<string, object> dict = loc["strings"] as Dictionary<string, object>;
            if (dict == null || !dict.ContainsKey(key) || dict[key] == null) return null;
            return dict[key].ToString();
        }

        private string GetSkinLocalizedName(Dictionary<string, object> skin)
        {
            if (skin.ContainsKey("names") && skin["names"] is Dictionary<string, object>)
            {
                Dictionary<string, object> names = (Dictionary<string, object>)skin["names"];
                if (!string.IsNullOrEmpty(_config.Language) && names.ContainsKey(_config.Language) && names[_config.Language] != null)
                {
                    return names[_config.Language].ToString();
                }
                if (names.ContainsKey("en") && names["en"] != null)
                {
                    return names["en"].ToString();
                }
            }
            if (skin.ContainsKey("name") && skin["name"] != null) return skin["name"].ToString();
            return skin.ContainsKey("id") && skin["id"] != null ? skin["id"].ToString() : "Skin";
        }

        private List<Dictionary<string, object>> DiscoverSkins()
        {
            List<Dictionary<string, object>> list = new List<Dictionary<string, object>>();
            string skinsDir = Path.Combine(_pluginRoot, "skins");
            if (!Directory.Exists(skinsDir)) return list;

            string[] dirs = Directory.GetDirectories(skinsDir);
            Array.Sort(dirs, StringComparer.OrdinalIgnoreCase);

            foreach (string dir in dirs)
            {
                string manifestPath = Path.Combine(dir, "skin.json");
                if (!File.Exists(manifestPath)) continue;
                try
                {
                    string text = File.ReadAllText(manifestPath, Encoding.UTF8);
                    Dictionary<string, object> skin = _json.Deserialize<Dictionary<string, object>>(text);
                    if (skin != null)
                    {
                        string folder = Path.GetFileName(dir);
                        skin["folder"] = folder;
                        if (!skin.ContainsKey("id")) skin["id"] = folder;
                        skin["baseUrl"] = "https://skins.peri.local/" + folder + "/";
                        list.Add(skin);
                    }
                }
                catch (Exception ex)
                {
                    LogError("Skin parse error (" + manifestPath + "): " + ex.Message);
                }
            }

            RebuildSkinsTrayMenu(list);
            return list;
        }

        private void RebuildSkinsTrayMenu(List<Dictionary<string, object>> skins)
        {
            if (_skinsMenu == null) return;
            Dispatcher.BeginInvoke(new Action(delegate
            {
                _skinsMenu.DropDownItems.Clear();
                foreach (Dictionary<string, object> s in skins)
                {
                    string id = s.ContainsKey("id") && s["id"] != null ? s["id"].ToString() : "";
                    string name = GetSkinLocalizedName(s);
                    Forms.ToolStripMenuItem item = new Forms.ToolStripMenuItem(name);
                    item.Checked = string.Equals(id, _config.SkinId, StringComparison.OrdinalIgnoreCase);
                    string capturedId = id;
                    item.Click += delegate
                    {
                        _config.SkinId = capturedId;
                        SaveConfig();
                        PushInitPayload();
                    };
                    _skinsMenu.DropDownItems.Add(item);
                }
            }));
        }

        private void OnWebMessageReceived(object sender, CoreWebView2WebMessageReceivedEventArgs e)
        {
            try
            {
                string raw = e.WebMessageAsJson;
                Dictionary<string, object> msg = _json.Deserialize<Dictionary<string, object>>(raw);
                if (msg == null || !msg.ContainsKey("type")) return;
                string type = msg["type"].ToString();

                if (type == "focusAgy")
                {
                    long reqHwnd = 0;
                    if (msg.ContainsKey("hwnd") && msg["hwnd"] != null)
                    {
                        long.TryParse(msg["hwnd"].ToString(), out reqHwnd);
                    }
                    FocusAntigravityWindow(reqHwnd);
                }
                else if (type == "dragStart")
                {
                    BeginManualDrag();
                }
                else if (type == "dragEnd")
                {
                    EndManualDrag();
                }
                else if (type == "hitRect")
                {
                    double x = msg.ContainsKey("x") ? Convert.ToDouble(msg["x"]) : 0;
                    double y = msg.ContainsKey("y") ? Convert.ToDouble(msg["y"]) : 0;
                    double w = msg.ContainsKey("w") ? Convert.ToDouble(msg["w"]) : 226;
                    double h = msg.ContainsKey("h") ? Convert.ToDouble(msg["h"]) : 52;
                    _hitRect = new Rect(x, y, Math.Max(40, w), Math.Max(30, h));
                    if (msg.ContainsKey("expanded"))
                    {
                        SetExpandedState(Convert.ToBoolean(msg["expanded"]));
                    }
                }
                else if (type == "prepareExpand" || type == "commitCollapse" || type == "setExpanded" || type == "setSize")
                {
                    // Fixed-size canvas + WM_NCHITTEST click-through: zero HWND resizing for silky 60fps!
                }
                else if (type == "updateConfig")
                {
                    if (msg.ContainsKey("visibilityMode") && msg["visibilityMode"] != null)
                    {
                        _config.VisibilityMode = msg["visibilityMode"].ToString();
                        SyncTrayModeChecks();
                    }
                    if (msg.ContainsKey("skinId") && msg["skinId"] != null)
                    {
                        _config.SkinId = msg["skinId"].ToString();
                    }
                    if (msg.ContainsKey("language") && msg["language"] != null)
                    {
                        _config.Language = msg["language"].ToString();
                        EnsureValidLanguage();
                        ApplyTrayLocale();
                    }
                    if (msg.ContainsKey("muted"))
                    {
                        _config.Muted = Convert.ToBoolean(msg["muted"]);
                    }
                    if (msg.ContainsKey("milestones") && msg["milestones"] is System.Collections.ArrayList)
                    {
                        System.Collections.ArrayList arr = (System.Collections.ArrayList)msg["milestones"];
                        List<int> ms = new List<int>();
                        foreach (object o in arr)
                        {
                            int v;
                            if (o != null && int.TryParse(o.ToString(), out v) && v > 0 && v <= 240)
                            {
                                ms.Add(v);
                            }
                        }
                        ms.Sort();
                        _config.Milestones = ms.ToArray();
                    }
                    SaveConfig();
                    DiscoverSkins();
                    UpdateOverlayVisibility(false);
                }
                else if (type == "reloadAssets")
                {
                    PushInitPayload();
                }
                else if (type == "openSkinsFolder")
                {
                    OpenSkinsFolder();
                }
                else if (type == "activityState")
                {
                    _hasActivity = msg.ContainsKey("active") && Convert.ToBoolean(msg["active"]);
                    UpdateOverlayVisibility(false);
                }
                else if (type == "hideNow")
                {
                    _forceHidden = true;
                    _previewForced = false;
                    UpdateOverlayVisibility(false);
                }
                else if (type == "verifyIdle")
                {
                    string rootId = msg.ContainsKey("rootId") && msg["rootId"] != null ? msg["rootId"].ToString() : "";
                    long verifySeq = 0;
                    if (msg.ContainsKey("verifySeq") && msg["verifySeq"] != null)
                    {
                        long.TryParse(msg["verifySeq"].ToString(), out verifySeq);
                    }
                    HandleVerifyIdleRequest(rootId, verifySeq);
                }
                else if (type == "watchRoots")
                {
                    List<string> roots = new List<string>();
                    if (msg.ContainsKey("rootIds") && msg["rootIds"] is System.Collections.ArrayList)
                    {
                        foreach (object o in (System.Collections.ArrayList)msg["rootIds"])
                        {
                            if (o != null)
                            {
                                string rid = o.ToString().Trim();
                                if (rid.Length > 0) roots.Add(rid);
                            }
                        }
                    }
                    UpdateWatchedRoots(roots);
                }
            }
            catch (Exception ex)
            {
                LogError("OnWebMessageReceived error: " + ex.Message);
            }
        }

        private bool _collapseRequested;

        private void SetExpandedState(bool expanded)
        {
            if (_isExpanded == expanded)
            {
                if (expanded) _collapseRequested = false;
                return;
            }
            _isExpanded = expanded;
            _outsideTicks = 0;
            _collapseRequested = false;
            if (_hoverGuardTimer != null)
            {
                if (expanded) _hoverGuardTimer.Start();
                else _hoverGuardTimer.Stop();
            }
        }

        private void StartHoverGuardTimer()
        {
            _hoverGuardTimer = new DispatcherTimer();
            _hoverGuardTimer.Interval = TimeSpan.FromMilliseconds(90);
            _hoverGuardTimer.Tick += delegate
            {
                if (!_isExpanded || _isDragging)
                {
                    _outsideTicks = 0;
                    return;
                }

                POINT pt;
                if (!GetCursorPos(out pt)) return;

                double dpiX = 1.0, dpiY = 1.0;
                PresentationSource ps = PresentationSource.FromVisual(this);
                if (ps != null && ps.CompositionTarget != null)
                {
                    dpiX = ps.CompositionTarget.TransformToDevice.M11;
                    dpiY = ps.CompositionTarget.TransformToDevice.M22;
                }

                double lx = (pt.X / dpiX) - Left;
                double ly = (pt.Y / dpiY) - Top;

                double grace = 10.0;
                bool inside = (lx >= _hitRect.Left - grace) && (lx <= _hitRect.Right + grace) &&
                              (ly >= _hitRect.Top - grace) && (ly <= _hitRect.Bottom + grace);

                if (inside)
                {
                    _outsideTicks = 0;
                    if (_collapseRequested)
                    {
                        _collapseRequested = false;
                        PostToJs("{\"type\":\"cancelCollapse\"}");
                    }
                }
                else
                {
                    _outsideTicks++;
                    if (_outsideTicks >= 2 && !_collapseRequested)
                    {
                        _collapseRequested = true;
                        PostToJs("{\"type\":\"beginCollapse\"}");
                    }
                }
            };
        }

        private void OnDragRendering(object sender, EventArgs e)
        {
            if (!_isDragging) return;
            if ((GetAsyncKeyState(VK_LBUTTON) & 0x8000) == 0)
            {
                EndManualDrag();
                return;
            }

            POINT pt;
            if (GetCursorPos(out pt))
            {
                if (pt.X == _lastDragMouseX && pt.Y == _lastDragMouseY) return;
                _lastDragMouseX = pt.X;
                _lastDragMouseY = pt.Y;

                int nx = _dragStartWinPhys.X + (pt.X - _dragStartScreen.X);
                int ny = _dragStartWinPhys.Y + (pt.Y - _dragStartScreen.Y);
                if (nx < _dragMinPhysX) nx = _dragMinPhysX;
                if (nx > _dragMaxPhysX) nx = _dragMaxPhysX;
                if (ny < _dragMinPhysY) ny = _dragMinPhysY;
                if (ny > _dragMaxPhysY) ny = _dragMaxPhysY;

                if (_selfHwnd != IntPtr.Zero)
                {
                    // Single atomic VSync-locked Win32 move (zero double-move & zero WPF timer jitter)
                    SetWindowPos(_selfHwnd, IntPtr.Zero, nx, ny, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
                }
            }
        }

        private void BeginManualDrag()
        {
            POINT pt;
            if (!GetCursorPos(out pt)) return;

            PresentationSource ps = PresentationSource.FromVisual(this);
            if (ps != null && ps.CompositionTarget != null)
            {
                _cachedDpiX = ps.CompositionTarget.TransformToDevice.M11;
                _cachedDpiY = ps.CompositionTarget.TransformToDevice.M22;
            }

            _dragStartScreen = pt;
            _lastDragMouseX = pt.X;
            _lastDragMouseY = pt.Y;
            _dragStartWinPhys.X = (int)Math.Round(Left * _cachedDpiX);
            _dragStartWinPhys.Y = (int)Math.Round(Top * _cachedDpiY);

            Rect wa = GetVirtualBounds();
            _dragMinPhysX = (int)Math.Round((wa.Left - _hitRect.Left + 4) * _cachedDpiX);
            _dragMaxPhysX = (int)Math.Round((wa.Right - _hitRect.Right - 4) * _cachedDpiX);
            _dragMinPhysY = (int)Math.Round((wa.Top - _hitRect.Top + 4) * _cachedDpiY);
            _dragMaxPhysY = (int)Math.Round((wa.Bottom - _hitRect.Bottom - 4) * _cachedDpiY);

            if (!_isDragging)
            {
                _isDragging = true;
                CompositionTarget.Rendering += OnDragRendering;
            }
        }

        private void EndManualDrag()
        {
            if (!_isDragging) return;
            _isDragging = false;
            CompositionTarget.Rendering -= OnDragRendering;

            double visScreenX = Left + _hitRect.X;
            double visScreenY = Top + _hitRect.Y;
            double visW = _hitRect.Width;
            double visH = _hitRect.Height;

            ComputeAnchorFlags();
            double desiredLocalX = _anchorRight ? (CanvasW - 20.0 - visW) : 20.0;
            double desiredLocalY = _anchorBottom ? (CanvasH - 20.0 - visH) : 20.0;

            Left = visScreenX - desiredLocalX;
            Top = visScreenY - desiredLocalY;
            _hitRect = new Rect(desiredLocalX, desiredLocalY, visW, visH);

            _config.Left = Left;
            _config.Top = Top;
            _config.HasPosition = true;
            SaveConfig();

            Dictionary<string, object> anchorMsg = new Dictionary<string, object>();
            anchorMsg["type"] = "anchor";
            anchorMsg["anchorRight"] = _anchorRight;
            anchorMsg["anchorBottom"] = _anchorBottom;
            PostToJs(_json.Serialize(anchorMsg));
            // Always notify JS that dragging ended (guards against mouseup outside WebView2)
            PostToJs("{\"type\":\"dragEnded\"}");
        }

        private void StartFocusMonitor()
        {
            _focusPollTimer = new DispatcherTimer();
            _focusPollTimer.Interval = TimeSpan.FromMilliseconds(350);
            _focusPollTimer.Tick += delegate
            {
                bool prevFg = _agyIsForeground;
                _agyIsForeground = DetectAntigravityForeground();

                _pollTickCount++;
                // Refresh full AGY window list on a background thread every ~1.4s (never block WPF UI thread!)
                if ((_pollTickCount % 4 == 0 || _agyIsForeground != prevFg) && Interlocked.CompareExchange(ref _enumInFlight, 1, 0) == 0)
                {
                    Task.Run(delegate
                    {
                        try
                        {
                            List<Dictionary<string, object>> wins = EnumerateAgyWindows();
                            string sig = BuildWindowsSignature(wins);
                            bool hasWins = wins.Count > 0;
                            bool sigChanged = (sig != _lastWindowsSignature);
                            if (sigChanged)
                            {
                                _lastWindowsSignature = sig;
                            }

                            Dispatcher.BeginInvoke(new Action(delegate
                            {
                                if (_isShuttingDown) return;

                                if (hasWins)
                                {
                                    _hasSeenAgyWindow = true;
                                    _emptyAgyPollStreak = 0;
                                }
                                else if (_hasSeenAgyWindow)
                                {
                                    _emptyAgyPollStreak++;
                                }

                                if (sigChanged)
                                {
                                    _agyWindows = wins;
                                    RebuildWindowsTraySubmenu();
                                    Dictionary<string, object> wMsg = new Dictionary<string, object>();
                                    wMsg["type"] = "agyWindows";
                                    wMsg["windows"] = _agyWindows;
                                    PostToJs(_json.Serialize(wMsg));
                                    UpdateOverlayVisibility(false);
                                }

                                if (_hasSeenAgyWindow && _emptyAgyPollStreak >= AgyExitGracePolls && !_isDragging)
                                {
                                    ShutdownPeri();
                                }
                            }));
                        }
                        catch { }
                        finally
                        {
                            Interlocked.Exchange(ref _enumInFlight, 0);
                        }
                    });
                }

                if (_agyIsForeground != prevFg)
                {
                    Dictionary<string, object> fgMsg = new Dictionary<string, object>();
                    fgMsg["type"] = "agyFocus";
                    fgMsg["foreground"] = _agyIsForeground;
                    PostToJs(_json.Serialize(fgMsg));

                    if (_agyIsForeground)
                    {
                        _forceHidden = false;
                        // User returned to AGY, cancel preview override in auto mode
                        if (_config.VisibilityMode == "auto")
                        {
                            _previewForced = false;
                        }
                    }

                    UpdateOverlayVisibility(false);
                }
            };
            _focusPollTimer.Start();
        }

        private bool DetectAntigravityForeground()
        {
            IntPtr fg = GetForegroundWindow();
            if (fg == IntPtr.Zero || IsIconic(fg))
            {
                _lastCheckedFgHwnd = IntPtr.Zero;
                _lastCheckedFgIsAgy = false;
                return false;
            }

            if (fg == _lastCheckedFgHwnd)
            {
                return _lastCheckedFgIsAgy;
            }

            _lastCheckedFgHwnd = fg;
            _lastCheckedFgIsAgy = false;

            uint pid;
            GetWindowThreadProcessId(fg, out pid);
            if (pid == 0) return false;

            try
            {
                using (Process proc = Process.GetProcessById((int)pid))
                {
                    if (IsAntigravityProcessName(proc.ProcessName))
                    {
                        _lastAgyHwnd = fg;
                        _lastCheckedFgIsAgy = true;
                        return true;
                    }
                }
            }
            catch
            {
            }
            return false;
        }

        private static bool IsAntigravityProcessName(string name)
        {
            if (string.IsNullOrEmpty(name)) return false;
            return name.IndexOf(PeriConstants.AntigravityProcessToken, StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private void UpdateOverlayVisibility(bool instant)
        {
            bool shouldShow;
            if (_forceHidden)
            {
                shouldShow = false;
            }
            else if (_hasSeenAgyWindow && _agyWindows.Count == 0)
            {
                // All Antigravity windows closed — hide immediately in both Auto and Always modes while exit grace counts down
                shouldShow = false;
            }
            else if (_config.VisibilityMode == "always" || _previewForced)
            {
                shouldShow = true;
            }
            else
            {
                // Auto mode: hide while AGY is focused in foreground; surface whenever AGY is minimized or in background
                bool agyOpen = _agyWindows.Count > 0 || _hasActivity;
                shouldShow = !_agyIsForeground && agyOpen;
            }

            if (shouldShow == _isOverlayShown && !instant)
            {
                return;
            }

            _isOverlayShown = shouldShow;
            PostToJs(shouldShow ? "{\"type\":\"visibility\",\"visible\":true}" : "{\"type\":\"visibility\",\"visible\":false}");

            if (shouldShow)
            {
                if (!IsVisible)
                {
                    Show();
                }
                Topmost = false;
                Topmost = true;

                if (instant)
                {
                    BeginAnimation(OpacityProperty, null);
                    Opacity = 1.0;
                }
                else
                {
                    DoubleAnimation anim = new DoubleAnimation(1.0, TimeSpan.FromMilliseconds(220));
                    anim.EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut };
                    BeginAnimation(OpacityProperty, anim);
                }
            }
            else
            {
                if (_isExpanded)
                {
                    SetExpandedState(false);
                }

                if (instant)
                {
                    BeginAnimation(OpacityProperty, null);
                    Opacity = 0.0;
                    Hide();
                }
                else
                {
                    DoubleAnimation anim = new DoubleAnimation(0.0, TimeSpan.FromMilliseconds(180));
                    anim.Completed += delegate
                    {
                        if (!_isOverlayShown)
                        {
                            Hide();
                        }
                    };
                    BeginAnimation(OpacityProperty, anim);
                }
            }
        }

        private List<Dictionary<string, object>> EnumerateAgyWindows()
        {
            List<Dictionary<string, object>> list = new List<Dictionary<string, object>>();
            IntPtr fg = GetForegroundWindow();
            Regex remoteRx = new Regex(@"\((SSH|WSL|Remote|Container|Tunnel):\s*([^)]+)\)\s*$", RegexOptions.IgnoreCase);

            // Fast lookup of Antigravity PIDs once instead of calling GetProcessById 200+ times
            HashSet<uint> agyPids = new HashSet<uint>();
            try
            {
                Process[] agyProcs = Process.GetProcessesByName(PeriConstants.AntigravityProcessToken);
                foreach (Process ap in agyProcs)
                {
                    agyPids.Add((uint)ap.Id);
                    ap.Dispose();
                }
            }
            catch { }

            if (agyPids.Count == 0) return list;

            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                if (!IsWindowVisible(hWnd) && !IsIconic(hWnd)) return true;

                uint pid;
                GetWindowThreadProcessId(hWnd, out pid);
                if (!agyPids.Contains(pid)) return true;

                try
                {
                    StringBuilder cls = new StringBuilder(128);
                    GetClassName(hWnd, cls, cls.Capacity);
                    if (!string.Equals(cls.ToString(), PeriConstants.AntigravityWindowClass, StringComparison.OrdinalIgnoreCase))
                    {
                        return true;
                    }

                    StringBuilder titleSb = new StringBuilder(512);
                    GetWindowText(hWnd, titleSb, titleSb.Capacity);
                    string rawTitle = titleSb.ToString().Trim();
                    if (rawTitle.Length == 0) return true;

                    string hostType = "local";
                    string hostName = "";
                    string displayTitle = rawTitle;

                    Match m = remoteRx.Match(rawTitle);
                    if (m.Success)
                    {
                        hostType = m.Groups[1].Value.ToLowerInvariant();
                        hostName = m.Groups[2].Value.Trim();
                        displayTitle = rawTitle.Substring(0, m.Index).Trim();
                        if (displayTitle.EndsWith("-")) displayTitle = displayTitle.TrimEnd('-', ' ');
                    }

                    bool isMin = IsIconic(hWnd);
                    bool isActive = (hWnd == fg) && !isMin;

                    Dictionary<string, object> item = new Dictionary<string, object>();
                    item["hwnd"] = hWnd.ToInt64();
                    item["rawTitle"] = rawTitle;
                    item["title"] = displayTitle.Length > 0 ? displayTitle : rawTitle;
                    item["hostType"] = hostType;
                    item["hostName"] = hostName;
                    item["minimized"] = isMin;
                    item["active"] = isActive;
                    list.Add(item);
                }
                catch { }
                return true;
            }, IntPtr.Zero);

            return list;
        }

        private static string BuildWindowsSignature(List<Dictionary<string, object>> wins)
        {
            StringBuilder sb = new StringBuilder();
            foreach (Dictionary<string, object> w in wins)
            {
                sb.Append(w["hwnd"]).Append('|')
                  .Append(w["rawTitle"]).Append('|')
                  .Append(w["minimized"]).Append('|')
                  .Append(w["active"]).Append(';');
            }
            return sb.ToString();
        }

        private void RebuildWindowsTraySubmenu()
        {
            if (_focusItem == null) return;
            Action update = delegate
            {
                _focusItem.DropDownItems.Clear();
                if (_agyWindows.Count <= 1) return;

                foreach (Dictionary<string, object> w in _agyWindows)
                {
                    long hwndVal = Convert.ToInt64(w["hwnd"]);
                    string hostType = w["hostType"].ToString();
                    string hostName = w["hostName"].ToString();
                    string title = w["title"].ToString();
                    if (title.Length > 34) title = title.Substring(0, 31) + "...";

                    string tag = hostType == "local"
                        ? T("winLocal", "LOCAL")
                        : (hostType.ToUpperInvariant() + ": " + hostName);
                    bool isMin = Convert.ToBoolean(w["minimized"]);
                    bool isAct = Convert.ToBoolean(w["active"]);
                    string stateTxt = isAct ? T("winActive", "Active") : (isMin ? T("winMinimized", "Minimized") : T("winBg", "Background"));

                    Forms.ToolStripMenuItem sub = new Forms.ToolStripMenuItem(
                        string.Format("[{0}] {1} ({2})", tag, title, stateTxt));
                    sub.Checked = isAct;
                    long captured = hwndVal;
                    sub.Click += delegate { FocusAntigravityWindow(captured); };
                    _focusItem.DropDownItems.Add(sub);
                }
            };
            if (Dispatcher.CheckAccess()) update();
            else Dispatcher.BeginInvoke(update);
        }

        private void FocusAntigravityWindow(long specificHwnd)
        {
            IntPtr target = IntPtr.Zero;

            if (specificHwnd != 0)
            {
                IntPtr req = new IntPtr(specificHwnd);
                if (IsWindow(req))
                {
                    target = req;
                }
            }

            if (target == IntPtr.Zero && _lastAgyHwnd != IntPtr.Zero && IsWindow(_lastAgyHwnd))
            {
                target = _lastAgyHwnd;
            }

            if (target == IntPtr.Zero && _agyWindows.Count > 0)
            {
                target = new IntPtr(Convert.ToInt64(_agyWindows[0]["hwnd"]));
            }

            if (target == IntPtr.Zero)
            {
                Process[] procs = Process.GetProcesses();
                foreach (Process p in procs)
                {
                    try
                    {
                        if (target == IntPtr.Zero && IsAntigravityProcessName(p.ProcessName) && p.MainWindowHandle != IntPtr.Zero)
                        {
                            target = p.MainWindowHandle;
                        }
                    }
                    catch { }
                    finally
                    {
                        p.Dispose();
                    }
                }
            }

            if (target == IntPtr.Zero)
            {
                // Fallback: enumerate top-level windows belonging to Antigravity
                EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
                {
                    if (!IsWindowVisible(hWnd) && !IsIconic(hWnd)) return true;
                    uint pid;
                    GetWindowThreadProcessId(hWnd, out pid);
                    try
                    {
                        using (Process p = Process.GetProcessById((int)pid))
                        {
                            if (IsAntigravityProcessName(p.ProcessName))
                            {
                                StringBuilder sb = new StringBuilder(256);
                                GetWindowText(hWnd, sb, sb.Capacity);
                                if (sb.Length > 0)
                                {
                                    target = hWnd;
                                    return false;
                                }
                            }
                        }
                    }
                    catch { }
                    return true;
                }, IntPtr.Zero);
            }

            if (target != IntPtr.Zero)
            {
                if (IsIconic(target))
                {
                    ShowWindow(target, SW_RESTORE);
                }
                else
                {
                    ShowWindow(target, SW_SHOW);
                }

                IntPtr fg = GetForegroundWindow();
                uint unusedPid;
                uint fgThread = fg != IntPtr.Zero ? GetWindowThreadProcessId(fg, out unusedPid) : 0;
                uint curThread = GetCurrentThreadId();
                uint targetThread = GetWindowThreadProcessId(target, out unusedPid);

                if (fgThread != 0 && fgThread != curThread) AttachThreadInput(curThread, fgThread, true);
                if (targetThread != 0 && targetThread != curThread) AttachThreadInput(curThread, targetThread, true);

                BringWindowToTop(target);
                SetForegroundWindow(target);

                if (fgThread != 0 && fgThread != curThread) AttachThreadInput(curThread, fgThread, false);
                if (targetThread != 0 && targetThread != curThread) AttachThreadInput(curThread, targetThread, false);
            }
        }

        private void StartLoopbackHttpServer()
        {
            int port = (_config.HttpPort > 1024 && _config.HttpPort <= 65535)
                ? _config.HttpPort
                : PeriConstants.DefaultHttpPort;

            Task.Run(delegate
            {
                try
                {
                    _loopbackListener = new TcpListener(IPAddress.Loopback, port);
                    _loopbackListener.Start();
                    while (!_pipeCts.IsCancellationRequested)
                    {
                        TcpClient client = _loopbackListener.AcceptTcpClient();
                        Task.Run(delegate { HandleLoopbackHttpClient(client); });
                    }
                }
                catch (Exception ex)
                {
                    if (!_pipeCts.IsCancellationRequested)
                    {
                        LogError(string.Format("Loopback HTTP bridge on 127.0.0.1:{0} unavailable (local Named Pipe still active): {1}", port, ex.Message));
                    }
                }
            });
        }

        private void HandleLoopbackHttpClient(TcpClient client)
        {
            try
            {
                using (client)
                {
                    client.ReceiveTimeout = 1500;
                    using (NetworkStream ns = client.GetStream())
                    {
                        byte[] buf = new byte[65536];
                        MemoryStream ms = new MemoryStream();
                        int read;
                        int headerEnd = -1;
                        int contentLength = 0;
                        string requestLine = "";
                        bool sentContinue = false;

                        while ((read = ns.Read(buf, 0, buf.Length)) > 0)
                        {
                            ms.Write(buf, 0, read);
                            byte[] all = ms.ToArray();
                            if (headerEnd < 0)
                            {
                                string headStr = Encoding.ASCII.GetString(all);
                                int idx = headStr.IndexOf("\r\n\r\n", StringComparison.Ordinal);
                                if (idx >= 0)
                                {
                                    headerEnd = idx + 4;
                                    string headersPart = headStr.Substring(0, idx);
                                    int firstCrLf = headersPart.IndexOf("\r\n", StringComparison.Ordinal);
                                    requestLine = firstCrLf > 0 ? headersPart.Substring(0, firstCrLf) : headersPart;

                                    Match m = Regex.Match(headersPart, @"Content-Length:\s*(\d+)", RegexOptions.IgnoreCase);
                                    if (m.Success) int.TryParse(m.Groups[1].Value, out contentLength);

                                    if (!sentContinue && Regex.IsMatch(headersPart, @"Expect:\s*100-continue", RegexOptions.IgnoreCase))
                                    {
                                        sentContinue = true;
                                        byte[] cont = Encoding.ASCII.GetBytes("HTTP/1.1 100 Continue\r\n\r\n");
                                        ns.Write(cont, 0, cont.Length);
                                    }
                                }
                            }
                            if (headerEnd >= 0 && (all.Length - headerEnd) >= contentLength)
                            {
                                break;
                            }
                            if (ms.Length > 256 * 1024) break;
                        }

                        int port = (_config.HttpPort > 1024 && _config.HttpPort <= 65535)
                            ? _config.HttpPort
                            : PeriConstants.DefaultHttpPort;

                        string method = "";
                        string reqPath = "";
                        if (!string.IsNullOrEmpty(requestLine))
                        {
                            string[] parts = requestLine.Split(' ');
                            if (parts.Length >= 2)
                            {
                                method = parts[0].Trim().ToUpperInvariant();
                                reqPath = parts[1].Trim();
                                int qIdx = reqPath.IndexOf('?');
                                if (qIdx >= 0) reqPath = reqPath.Substring(0, qIdx);
                            }
                        }

                        if (method == "GET" && (reqPath == "/health" || reqPath == "/"))
                        {
                            string healthJson = string.Format("{{\"ok\":true,\"app\":\"agy-peri\",\"port\":{0}}}", port);
                            WriteHttpJsonResponse(ns, "200 OK", healthJson);
                            return;
                        }

                        if (method == "POST" && (reqPath == "/event" || reqPath == "/"))
                        {
                            if (headerEnd >= 0)
                            {
                                byte[] all = ms.ToArray();
                                int available = Math.Max(0, all.Length - headerEnd);
                                int bodyLen = contentLength > 0 ? Math.Min(available, contentLength) : available;
                                string body = Encoding.UTF8.GetString(all, headerEnd, bodyLen).Trim();
                                if (body.StartsWith("{"))
                                {
                                    HandleIncomingHookJson(body, false);
                                    WriteHttpJsonResponse(ns, "200 OK", "{}");
                                    return;
                                }
                            }
                            WriteHttpJsonResponse(ns, "400 Bad Request", "{\"error\":\"invalid_json\"}");
                            return;
                        }

                        WriteHttpJsonResponse(ns, "404 Not Found", "{\"error\":\"not_found\"}");
                    }
                }
            }
            catch { }
        }

        private static void WriteHttpJsonResponse(NetworkStream ns, string status, string jsonBody)
        {
            byte[] bodyBytes = Encoding.UTF8.GetBytes(jsonBody);
            string header = string.Format(
                "HTTP/1.1 {0}\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {1}\r\nConnection: close\r\n\r\n",
                status,
                bodyBytes.Length);
            byte[] headerBytes = Encoding.ASCII.GetBytes(header);
            ns.Write(headerBytes, 0, headerBytes.Length);
            ns.Write(bodyBytes, 0, bodyBytes.Length);
        }

        private void StartPipeServer()
        {
            Task.Run(delegate
            {
                while (!_pipeCts.IsCancellationRequested)
                {
                    try
                    {
                        using (NamedPipeServerStream server = new NamedPipeServerStream(
                            PeriConstants.PipeName,
                            PipeDirection.In,
                            NamedPipeServerStream.MaxAllowedServerInstances,
                            PipeTransmissionMode.Byte,
                            PipeOptions.Asynchronous))
                        {
                            server.WaitForConnection();
                            using (StreamReader reader = new StreamReader(server, Encoding.UTF8))
                            {
                                string line;
                                while ((line = reader.ReadLine()) != null)
                                {
                                    string trimmed = line.Trim();
                                    if (trimmed.Length > 0)
                                    {
                                        HandleIncomingHookJson(trimmed);
                                    }
                                }
                            }
                        }
                    }
                    catch (Exception ex)
                    {
                        if (!_pipeCts.IsCancellationRequested)
                        {
                            LogError("Pipe server error: " + ex.Message);
                        }
                        Thread.Sleep(120);
                    }
                }
            });
        }

        private void DrainPendingEventsFile()
        {
            try
            {
                string path = Path.Combine(_dataDir, PeriConstants.PendingEventsFileName);
                if (!File.Exists(path)) return;
                // Atomic rename before reading eliminates race with concurrent hook appends
                string drainingPath = path + ".draining";
                if (File.Exists(drainingPath)) File.Delete(drainingPath);
                File.Move(path, drainingPath);
                string[] lines = File.ReadAllLines(drainingPath, Encoding.UTF8);
                File.Delete(drainingPath);
                foreach (string line in lines)
                {
                    string trimmed = line.Trim();
                    if (trimmed.Length > 0)
                    {
                        HandleIncomingHookJson(trimmed);
                    }
                }
            }
            catch (Exception ex)
            {
                LogError("DrainPendingEventsFile error: " + ex.Message);
            }
        }

        private void HandleIncomingHookJson(string rawJson)
        {
            HandleIncomingHookJson(rawJson, true);
        }

        private void HandleIncomingHookJson(string rawJson, bool allowControlCommands)
        {
            // Parse & strip private local-pipe LS credentials off the UI thread,
            // and enrich with cached/live ConversationService tree metadata when available.
            Dictionary<string, object> parsed = null;
            try
            {
                JavaScriptSerializer localSer = new JavaScriptSerializer();
                localSer.MaxJsonLength = 1024 * 1024 * 4;
                parsed = localSer.Deserialize<Dictionary<string, object>>(rawJson);
            }
            catch (Exception ex)
            {
                LogError("Malformed incoming hook JSON: " + ex.Message);
                return;
            }

            if (parsed == null) return;

            bool hasLsCreds = false;
            string lsAddr = null;
            string lsToken = null;
            if (parsed.ContainsKey("_lsAddr"))
            {
                if (allowControlCommands && parsed["_lsAddr"] != null) lsAddr = parsed["_lsAddr"].ToString();
                parsed.Remove("_lsAddr");
            }
            if (parsed.ContainsKey("_lsToken"))
            {
                if (allowControlCommands && parsed["_lsToken"] != null) lsToken = parsed["_lsToken"].ToString();
                parsed.Remove("_lsToken");
            }
            if (allowControlCommands && !string.IsNullOrEmpty(lsAddr) && !string.IsNullOrEmpty(lsToken))
            {
                hasLsCreds = true;
                string cidForEp = parsed.ContainsKey("conversationId") && parsed["conversationId"] != null
                    ? parsed["conversationId"].ToString()
                    : "";
                RegisterLsEndpoint(cidForEp, lsAddr, lsToken);
            }

            if (parsed.ContainsKey("_cmd") && parsed["_cmd"] != null)
            {
                if (!allowControlCommands) return;
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    string cmd = parsed["_cmd"].ToString();
                    if (cmd == "show")
                    {
                        _forceHidden = false;
                        _previewForced = true;
                        UpdateOverlayVisibility(false);
                        return;
                    }
                    if (cmd == "demo")
                    {
                        string phase = parsed.ContainsKey("phase") && parsed["phase"] != null ? parsed["phase"].ToString() : "working";
                        SendDemoEvent(phase);
                        return;
                    }
                    if (cmd == "mode" && parsed.ContainsKey("value") && parsed["value"] != null)
                    {
                        _config.VisibilityMode = parsed["value"].ToString();
                        SaveConfig();
                        SyncTrayModeChecks();
                        PushInitPayload();
                        UpdateOverlayVisibility(false);
                        return;
                    }
                }));
                return;
            }

            // Enrich local hook events with authoritative ConversationService metadata
            // (off UI thread so WPF stays 60fps; zero latency added to Antigravity hook process).
            if (allowControlCommands && !Dispatcher.CheckAccess())
            {
                TryEnrichEventWithConversationService(parsed, hasLsCreds);
            }

            string sanitizedJson;
            try
            {
                JavaScriptSerializer outSer = new JavaScriptSerializer();
                outSer.MaxJsonLength = 1024 * 1024 * 4;
                sanitizedJson = outSer.Serialize(parsed);
            }
            catch (Exception ex)
            {
                LogError("Failed to serialize sanitized hook JSON: " + ex.Message);
                return;
            }

            Dispatcher.BeginInvoke(new Action(delegate
            {
                _hasActivity = true;
                _forceHidden = false;

                string envelope = "{\"type\":\"hookEvent\",\"event\":" + sanitizedJson + "}";
                if (_webReady)
                {
                    PostToJs(envelope);
                }
                else
                {
                    _queuedEvents.Enqueue(envelope);
                }

                UpdateOverlayVisibility(false);
            }));
        }

        private void RegisterLsEndpoint(string conversationId, string addr, string token)
        {
            if (string.IsNullOrEmpty(addr) || string.IsNullOrEmpty(token)) return;
            LsEndpoint ep = new LsEndpoint { Address = addr.Trim(), Token = token.Trim() };
            if (string.IsNullOrEmpty(ep.Address) || string.IsNullOrEmpty(ep.Token)) return;
            lock (_lsLock)
            {
                _defaultLsEndpoint = ep;
                if (!string.IsNullOrEmpty(conversationId))
                {
                    _convLsEndpoints[conversationId] = ep;
                }
            }
        }

        private LsEndpoint GetLsEndpoint(string conversationId)
        {
            lock (_lsLock)
            {
                LsEndpoint ep;
                if (!string.IsNullOrEmpty(conversationId) && _convLsEndpoints.TryGetValue(conversationId, out ep))
                {
                    return ep;
                }
                return _defaultLsEndpoint;
            }
        }

        private void TryEnrichEventWithConversationService(Dictionary<string, object> ev, bool hasDirectCreds)
        {
            try
            {
                string cid = ev.ContainsKey("conversationId") && ev["conversationId"] != null
                    ? ev["conversationId"].ToString().Trim()
                    : "";
                if (string.IsNullOrEmpty(cid)) return;

                LsEndpoint ep = GetLsEndpoint(cid);
                if (ep == null) return;

                ConvMeta meta = null;
                lock (_lsLock)
                {
                    _convMetaCache.TryGetValue(cid, out meta);
                }

                if (meta == null)
                {
                    meta = QueryGetConversation(ep, cid, 280);
                    if (meta != null)
                    {
                        lock (_lsLock)
                        {
                            _convMetaCache[cid] = meta;
                            if (!string.IsNullOrEmpty(meta.RootId))
                            {
                                _convLsEndpoints[meta.RootId] = ep;
                            }
                        }
                    }
                }

                if (meta != null)
                {
                    if (!string.IsNullOrEmpty(meta.ParentId)) ev["parentConversationId"] = meta.ParentId;
                    if (!string.IsNullOrEmpty(meta.RootId)) ev["rootConversationId"] = meta.RootId;
                    if (!string.IsNullOrEmpty(meta.Title)) ev["conversationTitle"] = meta.Title;
                }

                string hookName = ev.ContainsKey("hookEventName") && ev["hookEventName"] != null
                    ? ev["hookEventName"].ToString()
                    : "";

                if (string.Equals(hookName, "Stop", StringComparison.OrdinalIgnoreCase))
                {
                    string rootId = (meta != null && !string.IsNullOrEmpty(meta.RootId)) ? meta.RootId : cid;
                    // Only run live tree check when the root conversation itself stops
                    if (string.Equals(rootId, cid, StringComparison.OrdinalIgnoreCase))
                    {
                        string rootRunState;
                        List<string> activeChildren;
                        if (QueryTreeStatus(ep, rootId, 350, out rootRunState, out activeChildren))
                        {
                            ev["lsAvailable"] = true;
                            ev["lsRootRunning"] = IsRunStateActive(rootRunState);
                            ev["lsActiveChildCount"] = activeChildren.Count;
                            if (activeChildren.Count > 0)
                            {
                                ev["lsActiveChildIds"] = activeChildren.ToArray();
                            }
                        }
                    }
                }
            }
            catch { }
        }

        private static bool IsRunStateActive(string runState)
        {
            return string.Equals(runState, "RUN_STATE_RUNNING", StringComparison.OrdinalIgnoreCase) ||
                   string.Equals(runState, "RUN_STATE_CANCELLING", StringComparison.OrdinalIgnoreCase);
        }

        private Dictionary<string, object> CallConversationService(LsEndpoint ep, string method, string jsonBody, int timeoutMs)
        {
            if (ep == null || string.IsNullOrEmpty(ep.Address) || string.IsNullOrEmpty(ep.Token)) return null;
            try
            {
                string url = "http://" + ep.Address + "/product.v1.ConversationService/" + method;
                HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
                req.Method = "POST";
                req.ContentType = "application/json";
                req.Headers["Connect-Protocol-Version"] = "1";
                req.Headers["x-antigravity-csrf-token"] = ep.Token;
                req.Proxy = null; // Never route local loopback calls through Windows system proxy
                req.Timeout = timeoutMs;
                req.ReadWriteTimeout = timeoutMs;

                byte[] bodyBytes = Encoding.UTF8.GetBytes(jsonBody);
                req.ContentLength = bodyBytes.Length;
                using (Stream rs = req.GetRequestStream())
                {
                    rs.Write(bodyBytes, 0, bodyBytes.Length);
                }

                using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
                using (Stream stream = resp.GetResponseStream())
                using (StreamReader reader = new StreamReader(stream, Encoding.UTF8))
                {
                    string txt = reader.ReadToEnd();
                    JavaScriptSerializer ser = new JavaScriptSerializer();
                    ser.MaxJsonLength = 1024 * 1024 * 4;
                    return ser.Deserialize<Dictionary<string, object>>(txt);
                }
            }
            catch
            {
                return null;
            }
        }

        private ConvMeta QueryGetConversation(LsEndpoint ep, string cid, int timeoutMs)
        {
            JavaScriptSerializer ser = new JavaScriptSerializer();
            Dictionary<string, object> body = new Dictionary<string, object>();
            body["conversationId"] = cid;
            Dictionary<string, object> data = CallConversationService(ep, "GetConversation", ser.Serialize(body), timeoutMs);
            if (data == null) return null;

            ConvMeta meta = new ConvMeta { Id = cid, RootId = cid, ParentId = "", Title = "", RunState = "" };
            if (data.ContainsKey("metadata") && data["metadata"] is Dictionary<string, object>)
            {
                Dictionary<string, object> md = (Dictionary<string, object>)data["metadata"];
                if (md.ContainsKey("parentConversationId") && md["parentConversationId"] != null)
                {
                    meta.ParentId = md["parentConversationId"].ToString().Trim();
                }
                if (md.ContainsKey("rootConversationId") && md["rootConversationId"] != null)
                {
                    string rid = md["rootConversationId"].ToString().Trim();
                    if (rid.Length > 0) meta.RootId = rid;
                }
            }
            if (data.ContainsKey("annotations") && data["annotations"] is Dictionary<string, object>)
            {
                Dictionary<string, object> ann = (Dictionary<string, object>)data["annotations"];
                if (ann.ContainsKey("title") && ann["title"] != null)
                {
                    meta.Title = ann["title"].ToString().Trim();
                }
            }
            if (data.ContainsKey("state") && data["state"] is Dictionary<string, object>)
            {
                Dictionary<string, object> st = (Dictionary<string, object>)data["state"];
                if (st.ContainsKey("runState") && st["runState"] != null)
                {
                    meta.RunState = st["runState"].ToString().Trim();
                }
            }
            return meta;
        }

        private bool QueryTreeStatus(LsEndpoint ep, string rootId, int timeoutMs, out string rootRunState, out List<string> activeChildren)
        {
            rootRunState = "";
            activeChildren = new List<string>();
            if (ep == null || string.IsNullOrEmpty(rootId)) return false;

            ConvMeta rootMeta = QueryGetConversation(ep, rootId, timeoutMs);
            if (rootMeta == null) return false;
            rootRunState = rootMeta.RunState ?? "";

            // BFS descendants up to depth 3 to detect nested subagents / swarm helpers
            JavaScriptSerializer ser = new JavaScriptSerializer();
            HashSet<string> visited = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            Queue<KeyValuePair<string, int>> queue = new Queue<KeyValuePair<string, int>>();
            visited.Add(rootId);
            queue.Enqueue(new KeyValuePair<string, int>(rootId, 0));

            int inspected = 0;
            while (queue.Count > 0 && inspected < 30)
            {
                KeyValuePair<string, int> cur = queue.Dequeue();
                if (cur.Value >= 3) continue;

                Dictionary<string, object> reqBody = new Dictionary<string, object>();
                reqBody["parentConversationId"] = cur.Key;
                reqBody["pageSize"] = 25;
                Dictionary<string, object> listResp = CallConversationService(ep, "ListConversations", ser.Serialize(reqBody), timeoutMs);
                if (listResp == null || !listResp.ContainsKey("conversations")) continue;

                System.Collections.ArrayList convs = listResp["conversations"] as System.Collections.ArrayList;
                if (convs == null) continue;

                foreach (object item in convs)
                {
                    Dictionary<string, object> c = item as Dictionary<string, object>;
                    if (c == null || !c.ContainsKey("id") || c["id"] == null) continue;
                    string childId = c["id"].ToString().Trim();
                    if (childId.Length == 0 || !visited.Add(childId)) continue;
                    inspected++;

                    string childRunState = "";
                    if (c.ContainsKey("state") && c["state"] is Dictionary<string, object>)
                    {
                        Dictionary<string, object> st = (Dictionary<string, object>)c["state"];
                        if (st.ContainsKey("runState") && st["runState"] != null)
                        {
                            childRunState = st["runState"].ToString().Trim();
                        }
                    }

                    // Cache parent/root relationship for child so future hook events resolve immediately
                    lock (_lsLock)
                    {
                        if (!_convMetaCache.ContainsKey(childId))
                        {
                            _convMetaCache[childId] = new ConvMeta
                            {
                                Id = childId,
                                ParentId = cur.Key,
                                RootId = rootId,
                                Title = "",
                                RunState = childRunState
                            };
                        }
                        _convLsEndpoints[childId] = ep;
                    }

                    if (IsRunStateActive(childRunState))
                    {
                        activeChildren.Add(childId);
                    }

                    if (cur.Value + 1 < 3)
                    {
                        queue.Enqueue(new KeyValuePair<string, int>(childId, cur.Value + 1));
                    }
                }
            }

            return true;
        }

        private void HandleVerifyIdleRequest(string rootId, long verifySeq)
        {
            if (string.IsNullOrEmpty(rootId)) return;
            Task.Run(delegate
            {
                LsEndpoint ep = GetLsEndpoint(rootId);
                Dictionary<string, object> reply = new Dictionary<string, object>();
                reply["type"] = "sessionTreeStatus";
                reply["rootId"] = rootId;
                reply["verifySeq"] = verifySeq;

                string rootRunState;
                List<string> activeChildren;
                if (ep != null && QueryTreeStatus(ep, rootId, 400, out rootRunState, out activeChildren))
                {
                    reply["lsAvailable"] = true;
                    reply["rootRunState"] = rootRunState;
                    reply["activeChildCount"] = activeChildren.Count;
                    reply["activeChildIds"] = activeChildren.ToArray();
                }
                else
                {
                    reply["lsAvailable"] = false;
                }

                string json = new JavaScriptSerializer().Serialize(reply);
                Dispatcher.BeginInvoke(new Action(delegate { PostToJs(json); }));
            });
        }

        private void UpdateWatchedRoots(List<string> roots)
        {
            bool hasAny;
            lock (_lsLock)
            {
                _watchedRootIds.Clear();
                foreach (string r in roots)
                {
                    _watchedRootIds.Add(r);
                }
                hasAny = _watchedRootIds.Count > 0;
            }
            if (_bgTreePollTimer != null)
            {
                if (hasAny && !_bgTreePollTimer.IsEnabled) _bgTreePollTimer.Start();
                else if (!hasAny && _bgTreePollTimer.IsEnabled) _bgTreePollTimer.Stop();
            }
        }

        private void InitBgTreePollTimer()
        {
            _bgTreePollTimer = new DispatcherTimer();
            _bgTreePollTimer.Interval = TimeSpan.FromMilliseconds(2000);
            _bgTreePollTimer.Tick += delegate
            {
                if (_isShuttingDown) return;
                List<string> snapshot;
                lock (_lsLock)
                {
                    if (_watchedRootIds.Count == 0)
                    {
                        _bgTreePollTimer.Stop();
                        return;
                    }
                    snapshot = new List<string>(_watchedRootIds);
                }
                if (Interlocked.CompareExchange(ref _bgTreePollInFlight, 1, 0) != 0) return;

                Task.Run(delegate
                {
                    try
                    {
                        JavaScriptSerializer ser = new JavaScriptSerializer();
                        foreach (string rootId in snapshot)
                        {
                            LsEndpoint ep = GetLsEndpoint(rootId);
                            if (ep == null) continue;
                            string rootRunState;
                            List<string> activeChildren;
                            if (QueryTreeStatus(ep, rootId, 400, out rootRunState, out activeChildren))
                            {
                                Dictionary<string, object> msg = new Dictionary<string, object>();
                                msg["type"] = "sessionTreeStatus";
                                msg["rootId"] = rootId;
                                msg["lsAvailable"] = true;
                                msg["rootRunState"] = rootRunState;
                                msg["activeChildCount"] = activeChildren.Count;
                                msg["activeChildIds"] = activeChildren.ToArray();
                                string json = ser.Serialize(msg);
                                Dispatcher.BeginInvoke(new Action(delegate { PostToJs(json); }));
                            }
                        }
                    }
                    catch { }
                    finally
                    {
                        Interlocked.Exchange(ref _bgTreePollInFlight, 0);
                    }
                });
            };
        }

        private void SendDemoEvent(string demoPhase)
        {
            _hasActivity = true;
            _forceHidden = false;
            _previewForced = true;

            Dictionary<string, object> msg = new Dictionary<string, object>();
            msg["type"] = "demo";
            msg["phase"] = demoPhase;
            PostToJs(_json.Serialize(msg));
            UpdateOverlayVisibility(false);
        }

        private void PostToJs(string json)
        {
            if (!_webReady || _webView == null || _webView.CoreWebView2 == null)
            {
                return;
            }
            try
            {
                _webView.CoreWebView2.PostWebMessageAsJson(json);
            }
            catch
            {
            }
        }

        private void InitTrayIcon()
        {
            _trayIcon = new Forms.NotifyIcon();
            _trayIcon.Text = "Peri — Antigravity Floating Companion";
            _trayIcon.Icon = CreatePeriIcon();
            _trayIcon.Visible = true;

            Forms.ContextMenuStrip menu = new Forms.ContextMenuStrip();

            _toggleItem = new Forms.ToolStripMenuItem();
            _toggleItem.Click += delegate
            {
                if (_isOverlayShown)
                {
                    _forceHidden = true;
                    _previewForced = false;
                }
                else
                {
                    _forceHidden = false;
                    _previewForced = true;
                }
                UpdateOverlayVisibility(false);
            };
            menu.Items.Add(_toggleItem);

            _focusItem = new Forms.ToolStripMenuItem();
            _focusItem.Click += delegate
            {
                if (_focusItem.DropDownItems.Count == 0)
                {
                    FocusAntigravityWindow(0);
                }
            };
            menu.Items.Add(_focusItem);

            menu.Items.Add(new Forms.ToolStripSeparator());

            _modeAutoItem = new Forms.ToolStripMenuItem();
            _modeAutoItem.Click += delegate
            {
                _config.VisibilityMode = "auto";
                _previewForced = false;
                SaveConfig();
                SyncTrayModeChecks();
                PushInitPayload();
                UpdateOverlayVisibility(false);
            };
            menu.Items.Add(_modeAutoItem);

            _modeAlwaysItem = new Forms.ToolStripMenuItem();
            _modeAlwaysItem.Click += delegate
            {
                _config.VisibilityMode = "always";
                _forceHidden = false;
                SaveConfig();
                SyncTrayModeChecks();
                PushInitPayload();
                UpdateOverlayVisibility(false);
            };
            menu.Items.Add(_modeAlwaysItem);
            SyncTrayModeChecks();

            menu.Items.Add(new Forms.ToolStripSeparator());

            _skinsMenu = new Forms.ToolStripMenuItem();
            menu.Items.Add(_skinsMenu);

            _openSkinsItem = new Forms.ToolStripMenuItem();
            _openSkinsItem.Click += delegate { OpenSkinsFolder(); };
            menu.Items.Add(_openSkinsItem);

            _langMenu = new Forms.ToolStripMenuItem();
            menu.Items.Add(_langMenu);

            _demoMenu = new Forms.ToolStripMenuItem();
            _demoWorkItem = new Forms.ToolStripMenuItem();
            _demoWorkItem.Click += delegate { SendDemoEvent("working"); };
            _demoDoneItem = new Forms.ToolStripMenuItem();
            _demoDoneItem.Click += delegate { SendDemoEvent("done"); };
            _demoWait5Item = new Forms.ToolStripMenuItem();
            _demoWait5Item.Click += delegate { SendDemoEvent("wait5"); };
            _demoErrItem = new Forms.ToolStripMenuItem();
            _demoErrItem.Click += delegate { SendDemoEvent("error"); };
            _demoMenu.DropDownItems.Add(_demoWorkItem);
            _demoMenu.DropDownItems.Add(_demoDoneItem);
            _demoMenu.DropDownItems.Add(_demoWait5Item);
            _demoMenu.DropDownItems.Add(_demoErrItem);
            menu.Items.Add(_demoMenu);

            menu.Items.Add(new Forms.ToolStripSeparator());

            _startupItem = new Forms.ToolStripMenuItem();
            _startupItem.Checked = IsLaunchAtStartupEnabled();
            _startupItem.Click += delegate
            {
                bool next = !IsLaunchAtStartupEnabled();
                SetLaunchAtStartup(next);
                _startupItem.Checked = IsLaunchAtStartupEnabled();
            };
            menu.Items.Add(_startupItem);

            _quitItem = new Forms.ToolStripMenuItem();
            _quitItem.Click += delegate
            {
                ShutdownPeri();
            };
            menu.Items.Add(_quitItem);

            ApplyTrayLocale();

            _trayIcon.ContextMenuStrip = menu;
            _trayIcon.MouseClick += delegate(object s, Forms.MouseEventArgs args)
            {
                if (args.Button == Forms.MouseButtons.Left)
                {
                    if (_isOverlayShown)
                    {
                        _forceHidden = true;
                        _previewForced = false;
                    }
                    else
                    {
                        _forceHidden = false;
                        _previewForced = true;
                    }
                    UpdateOverlayVisibility(false);
                }
            };
        }

        private void ApplyTrayLocale()
        {
            if (_toggleItem == null) return;
            Action apply = delegate
            {
                _toggleItem.Text = T("trayToggle", "Show / Hide Peri");
                _focusItem.Text = T("trayFocusAgy", "Focus Antigravity Window");
                _modeAutoItem.Text = T("trayModeAuto", "Auto Mode");
                _modeAlwaysItem.Text = T("trayModeAlways", "Always On Top");
                _skinsMenu.Text = T("traySkins", "Switch Skin");
                _openSkinsItem.Text = T("trayOpenSkins", "Open Skins Folder");
                _langMenu.Text = T("trayLanguage", "Language");
                _demoMenu.Text = T("trayDemo", "Preview States");
                _demoWorkItem.Text = T("trayDemoWorking", "Working");
                _demoDoneItem.Text = T("trayDemoDone", "Just Finished");
                _demoWait5Item.Text = T("trayDemoWait5", "Waiting 5m");
                _demoErrItem.Text = T("trayDemoError", "Tool Error");
                if (_startupItem != null)
                {
                    _startupItem.Text = T("trayStartup", "Launch at Windows Startup");
                    _startupItem.Checked = IsLaunchAtStartupEnabled();
                }
                _quitItem.Text = T("trayQuit", "Quit Peri");

                _langMenu.DropDownItems.Clear();
                foreach (Dictionary<string, object> loc in _locales)
                {
                    string id = loc.ContainsKey("id") && loc["id"] != null ? loc["id"].ToString() : "";
                    string name = loc.ContainsKey("name") && loc["name"] != null ? loc["name"].ToString() : id;
                    Forms.ToolStripMenuItem item = new Forms.ToolStripMenuItem(name);
                    item.Checked = string.Equals(id, _config.Language, StringComparison.OrdinalIgnoreCase);
                    string capturedId = id;
                    item.Click += delegate
                    {
                        _config.Language = capturedId;
                        SaveConfig();
                        PushInitPayload();
                    };
                    _langMenu.DropDownItems.Add(item);
                }
            };
            if (Dispatcher.CheckAccess()) apply();
            else Dispatcher.BeginInvoke(apply);
        }

        private void SyncTrayModeChecks()
        {
            if (_modeAutoItem != null) _modeAutoItem.Checked = (_config.VisibilityMode == "auto");
            if (_modeAlwaysItem != null) _modeAlwaysItem.Checked = (_config.VisibilityMode == "always");
        }

        private void OpenSkinsFolder()
        {
            try
            {
                string skinsDir = Path.Combine(_pluginRoot, "skins");
                if (Directory.Exists(skinsDir))
                {
                    Process.Start("explorer.exe", skinsDir);
                }
            }
            catch { }
        }

        private static System.Drawing.Icon CreatePeriIcon()
        {
            Bitmap bmp = new Bitmap(32, 32);
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(System.Drawing.Color.Transparent);

                using (SolidBrush bg = new SolidBrush(System.Drawing.Color.FromArgb(240, 12, 18, 34)))
                {
                    g.FillEllipse(bg, 2, 2, 28, 28);
                }
                using (System.Drawing.Pen ring = new System.Drawing.Pen(System.Drawing.Color.FromArgb(230, 56, 189, 248), 2.2f))
                {
                    g.TranslateTransform(16, 16);
                    g.RotateTransform(-26f);
                    g.DrawEllipse(ring, -11, -5, 22, 10);
                    g.ResetTransform();
                }
                using (SolidBrush core = new SolidBrush(System.Drawing.Color.FromArgb(255, 125, 211, 252)))
                {
                    g.FillEllipse(core, 11, 11, 10, 10);
                }
                using (SolidBrush sat = new SolidBrush(System.Drawing.Color.FromArgb(255, 52, 211, 153)))
                {
                    g.FillEllipse(sat, 22, 9, 5, 5);
                }
            }
            IntPtr hIcon = bmp.GetHicon();
            System.Drawing.Icon icon = (System.Drawing.Icon)System.Drawing.Icon.FromHandle(hIcon).Clone();
            DestroyIcon(hIcon);
            bmp.Dispose();
            return icon;
        }

        private bool IsLaunchAtStartupEnabled()
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(PeriConstants.StartupRegistryRunKey, false))
                {
                    if (key == null) return false;
                    object val = key.GetValue(PeriConstants.StartupRegistryValueName);
                    return val != null && !string.IsNullOrEmpty(val.ToString());
                }
            }
            catch
            {
                return false;
            }
        }

        private void SetLaunchAtStartup(bool enable)
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(PeriConstants.StartupRegistryRunKey, true))
                {
                    if (key == null) return;
                    if (enable)
                    {
                        string exePath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, PeriConstants.HostExeName);
                        key.SetValue(PeriConstants.StartupRegistryValueName, "\"" + exePath + "\"");
                    }
                    else
                    {
                        key.DeleteValue(PeriConstants.StartupRegistryValueName, false);
                    }
                }
            }
            catch (Exception ex)
            {
                LogError("SetLaunchAtStartup error: " + ex.Message);
            }
        }

        private PeriConfig LoadConfig()
        {
            try
            {
                if (File.Exists(_configPath))
                {
                    string txt = File.ReadAllText(_configPath, Encoding.UTF8);
                    PeriConfig cfg = _json.Deserialize<PeriConfig>(txt);
                    if (cfg != null)
                    {
                        if (string.IsNullOrEmpty(cfg.VisibilityMode)) cfg.VisibilityMode = PeriConstants.DefaultVisibilityMode;
                        if (string.IsNullOrEmpty(cfg.SkinId)) cfg.SkinId = PeriConstants.DefaultSkinId;
                        if (cfg.Milestones == null || cfg.Milestones.Length == 0) cfg.Milestones = new int[] { 5, 10, 20 };
                        if (cfg.HttpPort <= 1024 || cfg.HttpPort > 65535) cfg.HttpPort = PeriConstants.DefaultHttpPort;
                        return cfg;
                    }
                }
            }
            catch (Exception ex)
            {
                LogError("LoadConfig error: " + ex.Message);
            }
            return new PeriConfig();
        }

        private void SaveConfig()
        {
            try
            {
                string tmp = _configPath + ".tmp";
                File.WriteAllText(tmp, _json.Serialize(_config), new UTF8Encoding(false));
                if (File.Exists(_configPath))
                {
                    File.Replace(tmp, _configPath, null);
                }
                else
                {
                    File.Move(tmp, _configPath);
                }
            }
            catch (Exception ex)
            {
                LogError("SaveConfig error: " + ex.Message);
            }
        }

        private void LogError(string msg)
        {
            try
            {
                string logPath = Path.Combine(_dataDir, PeriConstants.LogFileName);
                if (File.Exists(logPath))
                {
                    FileInfo fi = new FileInfo(logPath);
                    if (fi.Length > PeriConstants.MaxLogBytes)
                    {
                        File.WriteAllText(logPath, "", new UTF8Encoding(false));
                    }
                }
                File.AppendAllText(logPath, DateTime.Now.ToString("s") + " [host] " + msg + Environment.NewLine, new UTF8Encoding(false));
            }
            catch { }
        }

        private void ShutdownPeri()
        {
            if (_isShuttingDown) return;
            _isShuttingDown = true;
            if (_trayIcon != null)
            {
                _trayIcon.Visible = false;
            }
            Close();
            if (Application.Current != null)
            {
                Application.Current.Shutdown();
            }
        }

        private void OnWindowClosing(object sender, System.ComponentModel.CancelEventArgs e)
        {
            _pipeCts.Cancel();
            if (_loopbackListener != null)
            {
                try { _loopbackListener.Stop(); } catch { }
            }
            if (_focusPollTimer != null) _focusPollTimer.Stop();
            if (_bgTreePollTimer != null) _bgTreePollTimer.Stop();
            if (_isDragging) CompositionTarget.Rendering -= OnDragRendering;
            if (_hoverGuardTimer != null) _hoverGuardTimer.Stop();
            if (_trayIcon != null)
            {
                _trayIcon.Visible = false;
                _trayIcon.Dispose();
            }
        }

        private static double Clamp(double val, double min, double max)
        {
            if (val < min) return min;
            if (val > max) return max;
            return val;
        }

        #region Win32 Interop
        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_TOOLWINDOW = 0x00000080;
        private const int WS_EX_NOACTIVATE = 0x08000000;
        private const int WM_MOUSEACTIVATE = 0x0021;
        private const int WM_NCHITTEST = 0x0084;
        private const int HTTRANSPARENT = -1;
        private const int MA_NOACTIVATE = 3;
        private const int SW_SHOW = 5;
        private const int SW_RESTORE = 9;
        private const int VK_LBUTTON = 0x01;
        private const uint SWP_NOSIZE = 0x0001;
        private const uint SWP_NOZORDER = 0x0004;
        private const uint SWP_NOACTIVATE = 0x0010;

        [StructLayout(LayoutKind.Sequential)]
        private struct POINT { public int X; public int Y; }

        private delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern int GetWindowLong(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll")]
        private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool IsWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool BringWindowToTop(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

        [DllImport("kernel32.dll")]
        private static extern uint GetCurrentThreadId();

        [DllImport("user32.dll")]
        private static extern bool GetCursorPos(out POINT lpPoint);

        [DllImport("user32.dll")]
        private static extern short GetAsyncKeyState(int vKey);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool DestroyIcon(IntPtr hIcon);
        #endregion
    }

    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            bool showNow = false;
            bool debugMode = false;
            if (args != null)
            {
                foreach (string a in args)
                {
                    if (string.Equals(a, "--show", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(a, "--demo", StringComparison.OrdinalIgnoreCase))
                    {
                        showNow = true;
                    }
                    else if (string.Equals(a, "--debug", StringComparison.OrdinalIgnoreCase))
                    {
                        debugMode = true;
                    }
                }
            }

            bool createdNew;
            using (Mutex mutex = new Mutex(true, PeriConstants.MutexName, out createdNew))
            {
                if (!createdNew)
                {
                    // Signal existing instance to surface immediately
                    try
                    {
                        using (NamedPipeClientStream pipe = new NamedPipeClientStream(".", PeriConstants.PipeName, PipeDirection.Out))
                        {
                            pipe.Connect(300);
                            byte[] bytes = Encoding.UTF8.GetBytes("{\"_cmd\":\"show\"}\n");
                            pipe.Write(bytes, 0, bytes.Length);
                            pipe.Flush();
                        }
                    }
                    catch { }
                    return;
                }

                string exeDir = AppDomain.CurrentDomain.BaseDirectory;
                string pluginRoot = Path.GetFullPath(Path.Combine(exeDir, ".."));
                if (!Directory.Exists(Path.Combine(pluginRoot, "ui")))
                {
                    pluginRoot = exeDir;
                }

                Application app = new Application();
                app.ShutdownMode = ShutdownMode.OnExplicitShutdown;
                PeriWindow win = new PeriWindow(pluginRoot, showNow, debugMode);
                app.Run(win);
            }
        }
    }
}
