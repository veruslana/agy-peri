<p align="center">
  <img src="assets/logo.svg" alt="Peri Logo" width="88" height="88" />
</p>

<h1 align="center">Peri (<code>agy-peri</code>)</h1>

<p align="center">
  Google Antigravity 的 Windows / macOS 轻量悬浮伴侣 &amp; 动态桌宠插件
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <sub><strong>极简胶囊形态</strong>（默认提供深色 Obsidian / 浅色 Aurora，纯极简风格）</sub><br/>
  <img src="assets/capsule-demo.gif" alt="Peri Capsule Preview" width="840" />
</p>

<p align="center">
  <sub><strong>动态角色形态</strong>（可选切换，内置 6 态动画角色 Peri，支持自由替换任意皮肤）</sub><br/>
  <img src="assets/peri-demo.gif" alt="Peri Character Preview" width="840" />
</p>

---

## 功能特性

* **自动显隐**：Antigravity 在前台时自动隐身；最小化或切至后台时自动浮出桌面（可在设置中切换为始终置顶）。
* **无焦点穿透**：Windows 基于 Win32 `WS_EX_NOACTIVATE` 与 `WM_NCHITTEST`，macOS 基于原生 `NSPanel (.nonactivatingPanel)` + 动态透明区域穿透，不抢占其他应用输入焦点。
* **二段计时与提醒**：
  * **工作耗时**：任务运行期间实时正计时，结束时定格并播放轻提示音。
  * **完工等待**：任务结束后从 `00:00` 持续累加，随等待时间渐变色温，支持自定义里程碑轻提醒（`3m / 5m / 10m / 15m / 20m`），切回 Antigravity 自动清零。
* **阶段进度与摘要**：读取 Antigravity `hooks.json` 步骤进度（`update_steps` / `update_focus`）、当前工具及本地会话最新回复摘要。
* **多窗口切换**：自动识别所有本机与 SSH / WSL 的 Antigravity UI 窗口，点击一键恢复并置顶。
* **多皮肤与动态角色**：
  * 内置深空胶囊、极光磨砂与 6 态逐帧动画角色 **Peri**（待机 / 思考 / 工作中 / 已完工 / 等待催促 / 报错）；
  * 角色模式下悬停本体触发互动动画并支持跨多屏拖拽，悬停脚下小胶囊（`▴`）展开详情卡片；
  * 皮肤、提醒节点、语言与显隐模式收纳于右上角 `⚙` 设置页。
* **零外部依赖构建**：Windows 使用内置 `.NET Framework 4.x` + `WebView2CompositionControl`，macOS 使用内置 Swift + `AppKit` + `WKWebView`，无需 Node.js、Rust、Python 或 Electron。

---

## 安装

### 方式一：从 Releases 直接下载（推荐，无需编译环境）

前往 [Releases](https://github.com/veruslana/agy-peri/releases) 下载对应平台压缩包并解压：

* **macOS (Apple Silicon & Intel 通用包)**：下载 `agy-peri-macos-universal.zip`，解压后双击 `Install-macOS.command`（或在终端运行 `./install-macos.sh --launch`）即可安装并启动，无需 Xcode。
* **Windows (x64)**：下载 `agy-peri-win-x64.zip`，解压后双击 `install.bat` 即可安装并启动。

### 方式二：从源码一键编译安装

#### macOS（Apple Silicon / Intel）

```bash
git clone https://github.com/veruslana/agy-peri.git
cd agy-peri
./install-macos.sh --launch
```

`install-macos.sh` 会自动调用系统 `swiftc` 编译原生二进制 `bin/agy-peri` 与 `bin/agy-peri-hook`，安装插件至 `~/.gemini/config/plugins/agy-peri` 并启动菜单栏与悬浮窗。

#### Windows（Windows 10 / 11）

```powershell
git clone https://github.com/veruslana/agy-peri.git
cd agy-peri
.\install.bat
```

`install.bat` 会自动编译、下载官方 WebView2 托管库、安装插件至 `%USERPROFILE%\.gemini\config\plugins\agy-peri` 并启动。

### 卸载

* **macOS**：双击 `Uninstall-macOS.command`，或运行 `./uninstall-macos.sh`（附加 `--purge-config` 可同时清理 `~/Library/Application Support/AgyPeri`）。
* **Windows**：双击 `uninstall.bat`，或运行 `powershell -ExecutionPolicy Bypass -File .\uninstall-plugin.ps1`（附加 `-PurgeConfig` 可同时清理 `%LOCALAPPDATA%\AgyPeri`）。

---

## 基本操作

* **单击胶囊 / 角色**：恢复并置顶 Antigravity 窗口。
* **拖拽**：支持跨显示器自由停靠，松手自动保存位置并按象限向内展开。
* **悬停展开**：胶囊模式悬停本体展开；角色模式悬停脚下小胶囊（`▴`）展开。
* **系统托盘右键**：显隐切换、多 AGY 窗口跳转、皮肤与语言切换、状态预览。

---

## 自定义皮肤（`skins/`）

在 `skins/` 目录新建子文件夹（如 `skins/my-character/`）并添加 `skin.json` 即可自动加载：

```json
{
  "id": "my-character",
  "name": "My Character",
  "names": {
    "zh-CN": "自定义角色",
    "en": "My Character"
  },
  "author": "YourName",
  "version": "1.0.0",
  "type": "character",
  "theme": "dark",
  "states": {
    "idle": "idle.gif",
    "thinking": "thinking.gif",
    "working": "working.gif",
    "done": "done.gif",
    "waiting": "waiting.gif",
    "error": "error.gif"
  }
}
```

支持 `.png` / `.gif` / `.webp` / `.svg` / 透明 `.webm`，也支持 32 位透明水平精灵图条：

```json
"working": {
  "sheet": "working_strip.png",
  "frames": 4,
  "fps": 6,
  "pattern": [0, 1, 3, 1, 0, 1, 2, 3]
}
```

---

## 多语言扩展（`locales/`）

内置 `zh-CN` 与 `en`，首次启动按系统语言自动选择。复制 `locales/en.json` 为 `locales/<lang>.json` 并翻译 `strings` 即可自动生效，缺漏字段回退英文。

---

## 远程 SSH 进度转发（可选）

无论远程会话在独立 SSH 窗口还是主窗口内运行，都可以通过官方 `hooks.json` + SSH 反向转发将远端 Linux 的实时阶段进度、步骤条与完工提醒同步到本机 Peri：

1. 在本机 `~/.ssh/config` 对应主机添加：
   ```sshconfig
   Host my-server
     RemoteForward 47891 127.0.0.1:47891
   ```
2. 将 `remote/` 上传至远程服务器并执行（安装后会自动探测连通性，如需自定义端口可传入第二个参数）：
   ```sh
   sh install-remote.sh my-server
   ```
3. 随时可在远端验证通道是否打通，或一键卸载：
   ```sh
   curl -s http://127.0.0.1:47891/health
   sh uninstall-remote.sh
   ```

---

## 环境要求

* **Windows**：Windows 10 / 11 (x64)，内置 `.NET Framework 4.7.2+` 与 [Microsoft Edge WebView2 Runtime](https://developer.microsoft.com/en-us/microsoft-edge/webview2/)。
* **macOS**：macOS 13+（Apple Silicon / Intel），需安装 Xcode 或 Xcode Command Line Tools（`xcode-select --install`）；可选授予“辅助功能”权限以启用多窗口标题识别与指定窗口精准置顶。
* 仅使用 Antigravity 官方 `hooks.json` 生命周期接口与本机 IPC（Windows 命名管道 `\\.\pipe\AgyPeriEvents` / macOS Unix Domain Socket）。

## License

[![License: MITNC-1.1](https://img.shields.io/badge/License-MITNC--1.1-red.svg)](LICENSE)

[MIT + No Capture License (MITNC-1.1)](LICENSE)
