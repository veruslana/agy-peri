(() => {
  const TOOL_BADGES = {
    run_command: "CMD",
    edit_file: "EDIT",
    write_file: "WRITE",
    read_file: "READ",
    search_web: "WEB",
    invoke_subagent: "AGENT",
    run_workflow: "FLOW",
    ask_question: "ASK",
    browser: "WEB",
    update_focus: "PLAN",
    update_steps: "STEP"
  };

  const MILESTONE_CHOICES = [3, 5, 10, 15, 20];
  const MAX_WAIT_DISPLAY_MIN = 30;

  const state = {
    config: {
      VisibilityMode: "auto",
      SkinId: "peri-obsidian",
      Language: "zh-CN",
      Muted: false,
      Milestones: [5, 10, 20]
    },
    skins: [],
    locales: [],
    agyWindows: [],
    activeSkin: null,
    agyForeground: false,
    overlayVisible: true,
    sessions: new Map(),
    selectedSessionId: null,
    userPinnedSessionId: null,
    morphPhase: "collapsed", // collapsed | expanded | collapsing
    settingsOpen: false,
    lastCharAssetKey: "",
    lastWindowsRenderSig: "",
    lastTasksRenderSig: "",
    spriteAnimTimer: null,
    spriteAnimFn: null,
    spriteAnimIntervalMs: 220,
    lastActivityReported: null,
    audioCtx: null
  };

  // DOM refs
  const $ = (id) => document.getElementById(id);
  const elShell = $("periShell");
  const elCapsule = $("capsule");
  const elCapsuleRipple = $("capsuleRipple");
  const elCapsuleLabel = $("capsuleLabel");
  const elCapsuleTimer = $("capsuleTimer");
  const elCapsuleSub = $("capsuleSub");
  const elMultiBadge = $("multiBadge");
  const elWaveBars = $("waveBars");
  const elQuickReturn = $("quickReturnBtn");

  const elCharStage = $("characterStage");
  const elCharVisual = $("charVisual");
  const elCharPill = $("charPill");
  const elCharSpeech = $("charSpeech");
  const elCharLabel = $("charLabel");
  const elCharTimer = $("charTimer");

  const elCard = $("card");
  const elMainView = $("mainView");
  const elSettingsView = $("settingsView");
  const elCardStatePill = $("cardStatePill");
  const elBtnMute = $("btnMute");
  const elBtnMode = $("btnMode");
  const elBtnSettings = $("btnSettings");
  const elBtnHide = $("btnHide");
  const elBtnBackMain = $("btnBackMain");
  const elBtnHideSettings = $("btnHideSettings");
  const elSettingsBackText = $("settingsBackText");
  const elSettingsTitleText = $("settingsTitleText");
  const elTileWork = $("tileWork");
  const elTileWait = $("tileWait");
  const elTileWorkLabel = $("tileWorkLabel");
  const elTileWaitLabel = $("tileWaitLabel");
  const elWorkTimerVal = $("workTimerVal");
  const elWorkTimerSub = $("workTimerSub");
  const elWaitTimerVal = $("waitTimerVal");
  const elWaitTimerSub = $("waitTimerSub");
  const elActivityBadge = $("activityBadge");
  const elActivityText = $("activityText");
  const elStepBarWrap = $("stepBarWrap");
  const elStepBarFill = $("stepBarFill");
  const elHistoryRow = $("historyRow");
  const elTasksBox = $("tasksBox");
  const elTasksHeader = $("tasksHeader");
  const elTasksList = $("tasksList");
  const elWindowsBox = $("windowsBox");
  const elWindowsHeader = $("windowsHeader");
  const elWindowsList = $("windowsList");
  const elCtrlSkinTag = $("ctrlSkinTag");
  const elCtrlRemindTag = $("ctrlRemindTag");
  const elCtrlLangTag = $("ctrlLangTag");
  const elCtrlModeTag = $("ctrlModeTag");
  const elSkinPills = $("skinPills");
  const elMilestonePills = $("milestonePills");
  const elLangPills = $("langPills");
  const elBtnModeAutoOpt = $("btnModeAutoOpt");
  const elBtnModeAlwaysOpt = $("btnModeAlwaysOpt");
  const elBtnSkinsDir = $("btnSkinsDir");
  const elBtnFocusAgy = $("btnFocusAgy");
  const elBtnFocusAgyText = $("btnFocusAgyText");

  function postHost(payload) {
    if (window.chrome && window.chrome.webview) {
      window.chrome.webview.postMessage(payload);
    }
  }

  // ================= I18N ENGINE =================
  function getActiveLocaleObj() {
    const lang = state.config.Language || "zh-CN";
    return (
      state.locales.find((l) => l.id === lang) ||
      state.locales.find((l) => l.id === "zh-CN") ||
      state.locales[0] ||
      null
    );
  }

  function getFallbackLocaleObj() {
    return state.locales.find((l) => l.id === "en") || state.locales[0] || null;
  }

  function t(key, vars) {
    const active = getActiveLocaleObj();
    const fallback = getFallbackLocaleObj();
    let str =
      (active && active.strings && active.strings[key]) ||
      (fallback && fallback.strings && fallback.strings[key]) ||
      key;
    if (vars) {
      for (const k of Object.keys(vars)) {
        str = str.replace(new RegExp("\\{" + k + "\\}", "g"), String(vars[k]));
      }
    }
    return str;
  }

  function getToolLabel(toolName) {
    if (!toolName) return "";
    const k = "tool_" + toolName;
    const translated = t(k);
    return translated === k ? toolName : translated;
  }

  function getSkinDisplayName(skin) {
    const lang = state.config.Language || "zh-CN";
    if (skin.names && typeof skin.names === "object") {
      if (skin.names[lang]) return skin.names[lang];
      const baseLang = lang.split("-")[0];
      if (skin.names[baseLang]) return skin.names[baseLang];
      if (skin.names.en) return skin.names.en;
    }
    return skin.name || skin.id;
  }

  function setIconTip(el, text) {
    el.setAttribute("aria-label", text);
    el.setAttribute("data-tip", text);
  }

  function applyStaticLocale() {
    // Avoid native HTML `title` tooltips inside a WS_EX_NOACTIVATE WebView2 overlay:
    // Chromium OS tooltips can miss mouseleave on click-through/hide and linger on desktop.
    setIconTip(elBtnMute, t("btnMuteTitle"));
    setIconTip(elBtnMode, t("btnModeTitle"));
    setIconTip(elBtnSettings, t("btnSettingsTitle"));
    setIconTip(elBtnHide, t("btnHideTitle"));
    setIconTip(elBtnHideSettings, t("btnHideTitle"));
    elCapsule.setAttribute("aria-label", t("capsuleTooltip"));
    elCharStage.setAttribute("aria-label", t("capsuleTooltip"));
    elQuickReturn.setAttribute("aria-label", t("btnFocusAgy"));
    elTileWorkLabel.textContent = t("tileWorkLabel");
    elTileWaitLabel.textContent = t("tileWaitLabel");
    elSettingsBackText.textContent = t("settingsBack");
    elSettingsTitleText.textContent = t("settingsTitle");
    elCtrlSkinTag.textContent = t("ctrlSkin");
    elCtrlRemindTag.textContent = t("ctrlRemind");
    elCtrlLangTag.textContent = t("ctrlLang");
    elCtrlModeTag.textContent = t("ctrlMode");
    elBtnModeAutoOpt.textContent = t("modeAutoDesc");
    elBtnModeAlwaysOpt.textContent = t("modeAlwaysDesc");
    elBtnSkinsDir.textContent = t("btnCustomChar");
    elBtnSkinsDir.setAttribute("aria-label", t("btnCustomCharTitle"));
    elBtnFocusAgyText.textContent = t("btnFocusAgy");
    renderSkinPills();
    renderLangPills();
    renderTasksBox(true);
    renderWindowsBox(true);
  }

  function setSettingsOpen(open) {
    state.settingsOpen = !!open;
    elMainView.classList.toggle("hidden", state.settingsOpen);
    elSettingsView.classList.toggle("hidden", !state.settingsOpen);
    elBtnSettings.classList.toggle("active", state.settingsOpen);
    if (state.morphPhase === "expanded") {
      requestAnimationFrame(() => reportHitRect(true));
    }
  }

  function renderLangPills() {
    elLangPills.innerHTML = "";
    for (const loc of state.locales) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "mini-pill" + (state.config.Language === loc.id ? " active" : "");
      btn.textContent = loc.name || loc.id;
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        state.config.Language = loc.id;
        applyStaticLocale();
        renderAll();
        postHost({ type: "updateConfig", language: loc.id });
      });
      elLangPills.appendChild(btn);
    }
  }

  function formatDuration(ms) {
    const totalSec = Math.max(0, Math.floor(ms / 1000));
    const h = Math.floor(totalSec / 3600);
    const m = Math.floor((totalSec % 3600) / 60);
    const s = totalSec % 60;
    const pad = (n) => (n < 10 ? "0" + n : "" + n);
    if (h > 0) return `${h}:${pad(m)}:${pad(s)}`;
    return `${pad(m)}:${pad(s)}`;
  }

  function playChime(kind) {
    if (state.config.Muted) return;
    try {
      if (!state.audioCtx) {
        const Ctx = window.AudioContext || window.webkitAudioContext;
        state.audioCtx = new Ctx();
      }
      const ctx = state.audioCtx;
      if (ctx.state === "suspended") ctx.resume();

      const now = ctx.currentTime;
      const notes =
        kind === "done"
          ? [
              { f: 587.33, t: 0, d: 0.42, g: 0.08 },
              { f: 880.0, t: 0.09, d: 0.55, g: 0.075 }
            ]
          : [
              { f: 523.25, t: 0, d: 0.25, g: 0.06 },
              { f: 659.25, t: 0.14, d: 0.35, g: 0.06 }
            ];

      for (const n of notes) {
        const osc = ctx.createOscillator();
        const gain = ctx.createGain();
        osc.type = "sine";
        osc.frequency.setValueAtTime(n.f, now + n.t);
        gain.gain.setValueAtTime(0.0001, now + n.t);
        gain.gain.exponentialRampToValueAtTime(n.g, now + n.t + 0.018);
        gain.gain.exponentialRampToValueAtTime(0.0001, now + n.t + n.d);
        osc.connect(gain);
        gain.connect(ctx.destination);
        osc.start(now + n.t);
        osc.stop(now + n.t + n.d + 0.02);
      }
    } catch (_) {}
  }

  function triggerRippleAndNudge() {
    elCapsuleRipple.classList.remove("burst");
    void elCapsuleRipple.offsetWidth;
    elCapsuleRipple.classList.add("burst");

    elShell.classList.remove("nudge");
    void elShell.offsetWidth;
    elShell.classList.add("nudge");
  }

  function getOrCreateSession(id, host) {
    const sid = id || "default";
    if (!state.sessions.has(sid)) {
      state.sessions.set(sid, {
        id: sid,
        host: host || "local",
        phase: "idle",
        prompt: "",
        focusText: "",
        responsePreview: "",
        stepsDone: 0,
        stepsTotal: 0,
        currentStep: "",
        toolName: "",
        toolDetail: "",
        detailKind: "",
        invocationNum: 0,
        errorText: "",
        stepCount: 0,
        workStartMs: 0,
        lastWorkMs: 0,
        doneAtMs: 0,
        seen: true,
        firedMilestones: new Set(),
        history: [],
        updatedAt: Date.now()
      });
    }
    const s = state.sessions.get(sid);
    if (host) s.host = host;
    return s;
  }

  function cleanSingleLine(raw, maxLen) {
    if (!raw) return "";
    const s = String(raw).replace(/\s+/g, " ").trim();
    return s.length > maxLen ? s.slice(0, maxLen - 1).trimEnd() + "…" : s;
  }

  function normalizeHookEvent(rawEv) {
    if (!rawEv || typeof rawEv !== "object") return rawEv;
    const ev = Object.assign({}, rawEv);

    if (ev.lastUserInput) {
      ev.lastUserInput = cleanSingleLine(ev.lastUserInput, 120);
    }

    // Fallback parsing when a raw Antigravity hook payload arrives (e.g. remote POSIX sh without python3)
    const tc = ev.toolCall && typeof ev.toolCall === "object" ? ev.toolCall : null;
    if (tc) {
      if (!ev.toolName && tc.name) {
        ev.toolName = String(tc.name);
      }
      const args = tc.args && typeof tc.args === "object" ? tc.args : null;
      if (args) {
        if (!ev.toolDetail) {
          const priorityKeys = [
            "focus",
            "toolSummary",
            "Path",
            "CommandLine",
            "query",
            "Description",
            "Role",
            "Action"
          ];
          for (const key of priorityKeys) {
            if (args[key] !== undefined && args[key] !== null) {
              let val = cleanSingleLine(args[key], 68);
              if (!val) continue;
              if (key === "Path") {
                const segs = val.replace(/\\/g, "/").split("/");
                val = segs[segs.length - 1] || val;
              }
              ev.toolDetail = val;
              break;
            }
          }
        }
        if (!ev.focusText && ev.toolName === "update_focus" && args.focus) {
          ev.focusText = cleanSingleLine(args.focus, 90);
        }
        if (!ev.stepsTotal && ev.toolName === "update_steps" && Array.isArray(args.steps)) {
          let total = 0;
          let done = 0;
          let currentTitle = "";
          for (const st of args.steps) {
            if (!st || typeof st !== "object") continue;
            total++;
            const status = st.status ? String(st.status) : "";
            const title = st.title ? String(st.title) : "";
            if (status === "done" || status === "skipped") done++;
            else if (status === "in_progress" && !currentTitle) currentTitle = cleanSingleLine(title, 64);
          }
          if (total > 0) {
            ev.stepsTotal = total;
            ev.stepsDone = done;
            if (currentTitle) ev.currentStep = currentTitle;
          }
        }
      }
    }
    return ev;
  }

  function handleHookEvent(rawEv) {
    if (!rawEv) return;
    const ev = normalizeHookEvent(rawEv);
    const now = Date.now();
    const host = ev.host ? String(ev.host).trim() : "local";
    const s = getOrCreateSession(ev.conversationId, host);
    s.updatedAt = now;

    if (ev.lastUserInput) {
      s.prompt = ev.lastUserInput;
    }
    if (ev.focusText) {
      s.focusText = ev.focusText;
    }
    if (ev.responsePreview) {
      s.responsePreview = ev.responsePreview;
    }
    if (ev.stepsTotal) {
      s.stepsTotal = Number(ev.stepsTotal) || 0;
      s.stepsDone = Number(ev.stepsDone) || 0;
      if (ev.currentStep) s.currentStep = ev.currentStep;
    }

    const name = ev.hookEventName || "";

    if (name === "SessionStart") {
      s.phase = "idle";
      s.detailKind = "ready";
    } else if (name === "PreInvocation") {
      const invNum = Number(ev.invocationNum || 0);
      if (s.phase !== "thinking" && s.phase !== "working" || invNum === 0) {
        s.workStartMs = now;
        s.stepCount = 0;
        s.history = [];
        s.focusText = "";
        s.responsePreview = "";
        s.stepsDone = 0;
        s.stepsTotal = 0;
        s.currentStep = "";
      }
      s.phase = "thinking";
      s.doneAtMs = 0;
      s.seen = false;
      s.firedMilestones.clear();
      s.invocationNum = invNum;
      // Preserve last meaningful focus/step/response instead of overwriting with generic noise!
      s.detailKind = "";
    } else if (name === "PreToolUse") {
      if (!s.workStartMs) s.workStartMs = now;
      const tName = ev.toolName || "tool";
      s.phase = tName === "ask_question" ? "waiting_input" : "working";
      s.doneAtMs = 0;
      s.seen = false;
      s.stepCount += 1;
      if (tName !== "update_focus" && tName !== "update_steps") {
        s.toolName = tName;
        s.toolDetail = ev.toolDetail || "";
        s.history.unshift({ toolName: s.toolName, detail: s.toolDetail });
        if (s.history.length > 4) s.history.pop();
      }
      s.detailKind = "";
      if (tName === "ask_question" && !state.agyForeground) {
        playChime("milestone");
        triggerRippleAndNudge();
      }
    } else if (name === "PostToolUse") {
      if (ev.error) {
        s.phase = "error";
        s.errorText = String(ev.error);
        s.detailKind = "error";
      } else if (s.phase === "working" || s.phase === "waiting_input") {
        s.phase = "thinking";
        s.detailKind = "";
      }
    } else if (name === "Stop") {
      const wasActive = s.phase === "thinking" || s.phase === "working" || s.phase === "error";
      if (s.workStartMs > 0) {
        s.lastWorkMs = Math.max(1000, now - s.workStartMs);
      }
      s.phase = "done";
      s.doneAtMs = now;
      s.firedMilestones.clear();
      // Only mark seen if the matching window is currently active in foreground
      const matchingWin = findMatchingWindowForHost(s.host);
      s.seen = matchingWin ? !!matchingWin.active : state.agyForeground;
      s.toolName = "";
      s.detailKind = "";

      if (wasActive && !s.seen) {
        playChime("done");
        triggerRippleAndNudge();
      }
    }

    // Auto-focus newly urgent events (finished or asking for input), otherwise keep user's active pick
    const isUrgent = name === "Stop" || (name === "PreToolUse" && (ev.toolName === "ask_question"));
    if (isUrgent || !state.userPinnedSessionId || !isSessionActive(state.sessions.get(state.userPinnedSessionId), now)) {
      state.selectedSessionId = s.id;
    }
    renderAll();
  }

  function findMatchingWindowForHost(host) {
    if (!Array.isArray(state.agyWindows) || state.agyWindows.length === 0) return null;
    const h = (host || "local").toLowerCase();
    if (h === "local") {
      return state.agyWindows.find((w) => !w.hostType || w.hostType === "local") || null;
    }
    return (
      state.agyWindows.find(
        (w) => w.hostName && String(w.hostName).toLowerCase() === h
      ) || null
    );
  }

  function findBestSessionForWindow(w) {
    const isRemote = w.hostType && w.hostType !== "local";
    const targetHost = isRemote ? String(w.hostName || "").toLowerCase() : "local";
    let best = null;
    for (const s of state.sessions.values()) {
      const sh = (s.host || "local").toLowerCase();
      if (sh !== targetHost) continue;
      if (!best || s.updatedAt > best.updatedAt) best = s;
    }
    return best;
  }

  function runDemo(phase) {
    const now = Date.now();
    const s = getOrCreateSession("demo-session", "local");
    s.updatedAt = now;
    s.prompt =
      state.config.Language === "en"
        ? "Polish Peri morph animation & multi-UI view"
        : "优化 Peri 悬浮胶囊展开动效与多窗口计时";

    if (phase === "thinking") {
      s.phase = "thinking";
      s.workStartMs = now - 16000;
      s.doneAtMs = 0;
      s.seen = false;
      s.stepCount = 1;
      s.toolName = "";
      s.toolDetail = "";
      s.detailKind = "";
    } else if (phase === "working") {
      s.phase = "working";
      s.workStartMs = now - 42000;
      s.doneAtMs = 0;
      s.seen = false;
      s.stepCount = 4;
      s.toolName = "edit_file";
      s.toolDetail = "ui/styles.css";
      s.detailKind = "";
      s.history = [
        { toolName: "edit_file", detail: "ui/styles.css" },
        { toolName: "read_file", detail: "Program.cs" },
        { toolName: "run_command", detail: "build.ps1" }
      ];
    } else if (phase === "done") {
      s.phase = "done";
      s.workStartMs = now - 86000;
      s.lastWorkMs = 86000;
      s.doneAtMs = now;
      s.seen = false;
      s.firedMilestones.clear();
      s.detailKind = "";
      playChime("done");
      triggerRippleAndNudge();
    } else if (phase === "wait5") {
      s.phase = "done";
      s.workStartMs = now - 410000;
      s.lastWorkMs = 104000;
      s.doneAtMs = now - 305000;
      s.seen = false;
      s.firedMilestones = new Set([5]);
      s.detailKind = "";
      playChime("milestone");
      triggerRippleAndNudge();
    } else if (phase === "error") {
      s.phase = "error";
      s.workStartMs = now - 28000;
      s.doneAtMs = 0;
      s.seen = false;
      s.toolName = "run_command";
      s.errorText = "exit status 1 (npm test)";
      s.detailKind = "error";
      triggerRippleAndNudge();
    }
    state.selectedSessionId = s.id;
    state.userPinnedSessionId = null;
    renderAll();
  }

  function isSessionActive(s, now) {
    if (!s) return false;
    if (s.phase === "thinking" || s.phase === "working" || s.phase === "waiting_input" || s.phase === "error") {
      return true;
    }
    if (s.phase === "done" && !s.seen && s.doneAtMs > 0 && now - s.doneAtMs < MAX_WAIT_DISPLAY_MIN * 60000) {
      return true;
    }
    return false;
  }

  function getActiveSessions(now) {
    const arr = [];
    for (const s of state.sessions.values()) {
      if (isSessionActive(s, now)) arr.push(s);
    }
    arr.sort((a, b) => {
      const score = (x) =>
        x.phase === "waiting_input" ? 400 :
        (x.phase === "done" && !x.seen) ? 320 :
        (x.phase === "working" || x.phase === "thinking") ? 280 :
        x.phase === "error" ? 250 : 100;
      const diff = score(b) - score(a);
      return diff !== 0 ? diff : b.updatedAt - a.updatedAt;
    });
    return arr;
  }

  function pickPrimarySession() {
    if (state.sessions.size === 0) return null;
    const now = Date.now();
    // Respect explicit user selection while that session is still active
    if (state.userPinnedSessionId && state.sessions.has(state.userPinnedSessionId)) {
      const pinned = state.sessions.get(state.userPinnedSessionId);
      if (isSessionActive(pinned, now)) return pinned;
      state.userPinnedSessionId = null;
    }
    const active = getActiveSessions(now);
    if (active.length > 0) {
      if (state.selectedSessionId) {
        const sel = active.find((x) => x.id === state.selectedSessionId);
        if (sel) return sel;
      }
      return active[0];
    }
    if (state.selectedSessionId && state.sessions.has(state.selectedSessionId)) {
      return state.sessions.get(state.selectedSessionId);
    }
    let latest = null;
    for (const s of state.sessions.values()) {
      if (!latest || s.updatedAt > latest.updatedAt) latest = s;
    }
    return latest;
  }

  function getVisualState(session, now) {
    if (!session || session.phase === "idle") return "idle";
    if (session.phase === "error") return "error";
    if (session.phase === "waiting_input") return "wait-warm";
    if (session.phase === "thinking") return "thinking";
    if (session.phase === "working") return "working";
    if (session.phase === "done") {
      const waitMin = session.doneAtMs ? (now - session.doneAtMs) / 60000 : 0;
      if (waitMin >= MAX_WAIT_DISPLAY_MIN) return "idle";
      const msList = (state.config.Milestones || [5, 10, 20]).slice().sort((a, b) => a - b);
      const warmAt = msList[0] || 5;
      const hotAt = msList[1] || warmAt * 2;
      if (waitMin >= hotAt) return "wait-hot";
      if (waitMin >= warmAt) return "wait-warm";
      return "done";
    }
    return "idle";
  }

  function reportHitRect(expanded) {
    const isChar = state.activeSkin && state.activeSkin.type === "character";
    const targetEl = expanded ? elShell : isChar ? elCharStage : elShell;
    if (!targetEl) return;
    const r = targetEl.getBoundingClientRect();
    if (r.width > 10 && r.height > 10) {
      postHost({
        type: "hitRect",
        x: Math.round(r.left),
        y: Math.round(r.top),
        w: Math.round(r.width),
        h: Math.round(r.height),
        expanded: !!expanded
      });
    }
  }

  function syncCollapsedHostSize() {
    requestAnimationFrame(() => reportHitRect(state.morphPhase === "expanded"));
  }

  function applySkin(skinId) {
    const found = state.skins.find((x) => x.id === skinId) || state.skins[0] || null;
    state.activeSkin = found;
    if (!found) return;

    const theme = found.theme === "light" ? "light" : "dark";
    const mode = found.type === "character" ? "character" : "capsule";
    document.body.setAttribute("data-theme", theme);
    document.body.setAttribute("data-mode", mode);

    if (mode === "character") {
      elCharStage.classList.remove("hidden");
      if (state.morphPhase === "expanded") elCharStage.classList.add("is-faded");
      else elCharStage.classList.remove("is-faded");
    } else {
      elCharStage.classList.add("hidden");
      elCharStage.classList.remove("is-faded");
    }

    syncCollapsedHostSize();
    state.lastCharAssetKey = "";
    stopSpriteAnimation();
    renderSkinPills();
    renderAll();
  }

  function stopSpriteAnimation() {
    if (state.spriteAnimTimer) {
      clearInterval(state.spriteAnimTimer);
      state.spriteAnimTimer = null;
    }
  }

  function resumeSpriteAnimationIfVisible() {
    if (!state.overlayVisible) {
      stopSpriteAnimation();
      return;
    }
    if (state.spriteAnimFn && !state.spriteAnimTimer) {
      state.spriteAnimTimer = setInterval(state.spriteAnimFn, state.spriteAnimIntervalMs);
    }
  }

  function updateCharacterVisual(visualState) {
    const skin = state.activeSkin;
    if (!skin || skin.type !== "character") {
      stopSpriteAnimation();
      return;
    }

    const map = skin.states || {};
    let entry = map[visualState];
    if (!entry) {
      if (visualState === "wait-warm" || visualState === "wait-hot") entry = map.waiting || map.done || map.idle;
      else if (visualState === "thinking") entry = map.thinking || map.working || map.idle;
      else entry = map.idle;
    }
    if (!entry) return;

    const key = typeof entry === "string"
      ? skin.baseUrl + entry
      : skin.baseUrl + entry.sheet + "|" + (entry.fps || 4) + "|" + JSON.stringify(entry.pattern || []);
    if (key === state.lastCharAssetKey) return;
    state.lastCharAssetKey = key;

    stopSpriteAnimation();
    elCharVisual.innerHTML = "";

    // Animated sprite-strip object: { sheet: "working_strip.png", frames: 4, fps: 5, pattern: [0,1,2,3] }
    if (typeof entry === "object" && entry.sheet) {
      const frames = Math.max(1, Number(entry.frames || 4));
      const fps = Math.max(0.5, Number(entry.fps || 4));
      const pattern = Array.isArray(entry.pattern) && entry.pattern.length > 0
        ? entry.pattern
        : Array.from({ length: frames }, (_, i) => i);

      const viewport = document.createElement("div");
      viewport.className = "sprite-viewport";
      const strip = document.createElement("img");
      strip.className = "sprite-strip";
      strip.src = skin.baseUrl + entry.sheet;
      strip.style.width = `${frames * 148}px`;
      strip.alt = getSkinDisplayName(skin);
      viewport.appendChild(strip);
      elCharVisual.appendChild(viewport);

      let stepIdx = 0;
      const paintFrame = () => {
        const frame = pattern[stepIdx % pattern.length] % frames;
        strip.style.transform = `translate3d(${-frame * 148}px, 0, 0)`;
        stepIdx = (stepIdx + 1) % pattern.length;
      };
      state.spriteAnimFn = paintFrame;
      state.spriteAnimIntervalMs = Math.round(1000 / fps);
      paintFrame();
      resumeSpriteAnimationIfVisible();
      return;
    }

    state.spriteAnimFn = null;

    // Standard single image / GIF / SVG / transparent WebM video
    const file = String(entry);
    const url = skin.baseUrl + file;
    if (/\.webm$/i.test(file) || /\.mp4$/i.test(file)) {
      const vid = document.createElement("video");
      vid.src = url;
      vid.autoplay = true;
      vid.loop = true;
      vid.muted = true;
      vid.playsInline = true;
      elCharVisual.appendChild(vid);
    } else {
      const img = document.createElement("img");
      img.src = url;
      img.alt = getSkinDisplayName(skin);
      elCharVisual.appendChild(img);
    }
  }

  function renderSkinPills() {
    elSkinPills.innerHTML = "";
    for (const skin of state.skins) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "mini-pill" + (state.activeSkin && state.activeSkin.id === skin.id ? " active" : "");
      btn.textContent = getSkinDisplayName(skin);
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        state.config.SkinId = skin.id;
        applySkin(skin.id);
        postHost({ type: "updateConfig", skinId: skin.id });
      });
      elSkinPills.appendChild(btn);
    }
  }

  function renderMilestonePills() {
    elMilestonePills.innerHTML = "";
    const activeSet = new Set(state.config.Milestones || [5, 10, 20]);
    for (const m of MILESTONE_CHOICES) {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "mini-pill" + (activeSet.has(m) ? " active" : "");
      btn.textContent = `${m}m`;
      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        if (activeSet.has(m)) activeSet.delete(m);
        else activeSet.add(m);
        const arr = Array.from(activeSet).sort((a, b) => a - b);
        state.config.Milestones = arr;
        renderMilestonePills();
        postHost({ type: "updateConfig", milestones: arr });
      });
      elMilestonePills.appendChild(btn);
    }
  }

  function renderWindowsBox(force) {
    if (!Array.isArray(state.agyWindows) || state.agyWindows.length <= 1) {
      elWindowsBox.classList.add("hidden");
      state.lastWindowsRenderSig = "";
      return;
    }

    const now = Date.now();
    // Skip expensive DOM rebuild if visible window chips haven't changed
    let sig = state.config.Language + "|" + state.agyWindows.length;
    for (const w of state.agyWindows) {
      const linked = findBestSessionForWindow(w);
      const isWorking = linked && (linked.phase === "thinking" || linked.phase === "working" || linked.phase === "waiting_input");
      const isDone =
        linked &&
        linked.phase === "done" &&
        linked.doneAtMs > 0 &&
        now - linked.doneAtMs < MAX_WAIT_DISPLAY_MIN * 60000;
      const tVal = isWorking
        ? formatDuration(linked.workStartMs ? now - linked.workStartMs : 0)
        : isDone
        ? "+" + formatDuration(now - linked.doneAtMs)
        : "";
      sig += `;${w.hwnd}:${w.active}:${w.minimized}:${w.title}:${tVal}`;
    }
    if (!force && sig === state.lastWindowsRenderSig) return;
    state.lastWindowsRenderSig = sig;

    elWindowsBox.classList.remove("hidden");
    elWindowsHeader.textContent = t("winSection", { n: state.agyWindows.length });
    elWindowsList.innerHTML = "";

    for (const w of state.agyWindows) {
      const linked = findBestSessionForWindow(w);
      const isWorking = linked && (linked.phase === "thinking" || linked.phase === "working");
      const isDone =
        linked &&
        linked.phase === "done" &&
        linked.doneAtMs > 0 &&
        now - linked.doneAtMs < MAX_WAIT_DISPLAY_MIN * 60000;

      const btn = document.createElement("button");
      btn.type = "button";
      btn.className =
        "win-item" +
        (w.active ? " is-active" : w.minimized ? " is-min" : "") +
        (isWorking ? " has-working" : isDone ? " has-done" : "");

      const dot = document.createElement("span");
      dot.className = "win-dot";

      const host = document.createElement("span");
      const isRemote = w.hostType && w.hostType !== "local";
      host.className = "win-host" + (isRemote ? " remote" : "");
      host.textContent = isRemote
        ? `${String(w.hostType).toUpperCase()}: ${w.hostName || "remote"}`
        : t("winLocal");

      const title = document.createElement("span");
      title.className = "win-title";
      title.textContent = w.title || w.rawTitle || "Antigravity";

      const st = document.createElement("span");
      st.className = "win-state";
      if (isWorking) {
        st.classList.add("pill-work");
        st.textContent = formatDuration(linked.workStartMs ? now - linked.workStartMs : 0);
      } else if (isDone) {
        st.classList.add("pill-done");
        st.textContent = "+" + formatDuration(now - linked.doneAtMs);
      } else {
        st.textContent = w.active ? t("winActive") : w.minimized ? t("winMinimized") : t("winBg");
      }

      btn.appendChild(dot);
      btn.appendChild(host);
      btn.appendChild(title);
      btn.appendChild(st);

      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        if (linked) {
          state.selectedSessionId = linked.id;
          renderAll();
        }
        postHost({ type: "focusAgy", hwnd: w.hwnd });
      });

      elWindowsList.appendChild(btn);
    }
  }

  function renderTasksBox(force) {
    const now = Date.now();
    const active = getActiveSessions(now);
    if (active.length < 2) {
      elTasksBox.classList.add("hidden");
      state.lastTasksRenderSig = "";
      return;
    }

    const primary = pickPrimarySession();
    let sig = state.config.Language + "|" + (primary ? primary.id : "");
    for (const s of active) {
      const tVal =
        s.phase === "done"
          ? "+" + formatDuration(now - s.doneAtMs)
          : formatDuration(s.workStartMs ? now - s.workStartMs : 0);
      sig += `;${s.id}:${s.phase}:${tVal}:${s.prompt}`;
    }
    if (!force && sig === state.lastTasksRenderSig) return;
    state.lastTasksRenderSig = sig;

    elTasksBox.classList.remove("hidden");
    elTasksHeader.textContent = t("tasksSection", { n: active.length });
    elTasksList.innerHTML = "";

    let idx = 1;
    for (const s of active) {
      const isSel = primary && primary.id === s.id;
      const isWork = s.phase === "working" || s.phase === "thinking";
      const isDone = s.phase === "done";
      const isAsk = s.phase === "waiting_input";
      const isErr = s.phase === "error";

      const btn = document.createElement("button");
      btn.type = "button";
      btn.className =
        "win-item" +
        (isSel ? " is-selected" : "") +
        (isWork ? " has-working" : isDone ? " has-done" : isAsk ? " has-ask" : isErr ? " has-err" : "");

      const dot = document.createElement("span");
      dot.className = "win-dot";

      const title = document.createElement("span");
      title.className = "win-title";
      const hostTag = s.host && s.host !== "local" ? `[${s.host}] ` : "";
      title.textContent = hostTag + (s.currentStep || s.prompt || s.toolDetail || t("sessionFallback", { n: idx }));

      const st = document.createElement("span");
      st.className = "win-state " + (isDone ? "pill-done" : "pill-work");
      st.textContent = isDone
        ? "+" + formatDuration(now - s.doneAtMs)
        : formatDuration(s.workStartMs ? now - s.workStartMs : 0);

      btn.appendChild(dot);
      btn.appendChild(title);
      btn.appendChild(st);

      btn.addEventListener("click", (e) => {
        e.stopPropagation();
        state.selectedSessionId = s.id;
        state.userPinnedSessionId = s.id;
        renderAll();
      });

      elTasksList.appendChild(btn);
      idx++;
    }
  }

  function renderMultiBadge() {
    const activeCount = getActiveSessions(Date.now()).length;
    if (activeCount >= 2) {
      elMultiBadge.textContent = t("tasksBadge", { n: activeCount });
      elMultiBadge.classList.remove("hidden");
    } else if (state.agyWindows.length > 1) {
      elMultiBadge.textContent = `${state.agyWindows.length}UI`;
      elMultiBadge.classList.remove("hidden");
    } else {
      elMultiBadge.classList.add("hidden");
    }
  }

  function formatHistoryItem(item) {
    const lbl = getToolLabel(item.toolName);
    return item.detail ? `${lbl} · ${item.detail}` : lbl;
  }

  function resolveLiveDetail(s) {
    if (s.detailKind === "error") return t("errorPrefix", { err: s.errorText });
    if (s.detailKind === "ready") return t("sessionReady");
    // Priority: AGY's real stage response > current step > update_focus > tool detail > prompt
    if (s.responsePreview) return s.responsePreview;
    if (s.focusText) return s.focusText;
    if (s.currentStep) return s.currentStep;
    if (s.toolDetail) return s.toolDetail;
    return s.prompt || t("thinkingDetail");
  }

  function renderAll() {
    const now = Date.now();
    const s = pickPrimarySession();
    const visualState = getVisualState(s, now);
    document.body.setAttribute("data-state", visualState);

    if (s && s.phase === "done" && s.doneAtMs > 0 && !s.seen) {
      const waitMin = Math.floor((now - s.doneAtMs) / 60000);
      if (waitMin < MAX_WAIT_DISPLAY_MIN) {
        const milestones = state.config.Milestones || [5, 10, 20];
        for (const m of milestones) {
          if (waitMin >= m && !s.firedMilestones.has(m)) {
            s.firedMilestones.add(m);
            playChime("milestone");
            triggerRippleAndNudge();
          }
        }
      }
    }

    elBtnMute.textContent = state.config.Muted ? "🔇" : "🔊";
    elBtnMute.classList.toggle("active", !state.config.Muted);
    const isAlways = state.config.VisibilityMode === "always";
    elBtnMode.textContent = isAlways ? t("modeAlwaysShort") : t("modeAutoShort");
    elBtnMode.classList.toggle("active", isAlways);
    elBtnModeAutoOpt.classList.toggle("active", !isAlways);
    elBtnModeAlwaysOpt.classList.toggle("active", isAlways);

    const hostPrefix = s && s.host && s.host !== "local" ? `[${s.host}] ` : "";

    if (!s || s.phase === "idle") {
      elCapsuleLabel.textContent = t("idleLabel");
      elCapsuleTimer.textContent = "00:00";
      elCapsuleSub.textContent = t("idleSub");
      elWaveBars.classList.add("hidden");
      elQuickReturn.classList.remove("hidden");

      elCharLabel.textContent = t("idleShort");
      elCharTimer.textContent = "00:00";
      elCharSpeech.classList.add("hidden");

      elCardStatePill.textContent = t("idleShort");
      elTileWork.classList.remove("active");
      elTileWait.classList.remove("active");
      elWorkTimerVal.textContent = "00:00";
      elWorkTimerSub.textContent = t("tileWorkIdle");
      elWaitTimerVal.textContent = "--:--";
      elWaitTimerVal.classList.add("muted");
      elWaitTimerSub.textContent = t("tileWaitIdle");
      elActivityBadge.textContent = "IDLE";
      elActivityText.textContent = t("idleActivity");
      elStepBarWrap.classList.add("hidden");
      elHistoryRow.classList.add("hidden");
    } else if (s.phase === "thinking" || s.phase === "working" || s.phase === "waiting_input" || s.phase === "error") {
      const elapsed = s.workStartMs ? now - s.workStartMs : 0;
      const isAsk = s.phase === "waiting_input";
      const badge =
        s.phase === "error"
          ? "ERR"
          : isAsk
          ? "ASK"
          : s.stepsTotal > 0
          ? `${s.stepsDone}/${s.stepsTotal}`
          : s.responsePreview
          ? "SYNC"
          : TOOL_BADGES[s.toolName] || "WORK";

      const label =
        s.phase === "error"
          ? t("errorLabel")
          : isAsk
          ? t("askPill")
          : s.currentStep
          ? `${s.stepsDone}/${s.stepsTotal} ${s.currentStep}`
          : s.toolName
          ? getToolLabel(s.toolName)
          : t("thinkingLabel");

      const detail = resolveLiveDetail(s);

      elCapsuleLabel.textContent = hostPrefix + label;
      elCapsuleTimer.textContent = formatDuration(elapsed);
      elCapsuleSub.textContent = detail || t("workingSub");
      elWaveBars.classList.toggle("hidden", isAsk);
      elQuickReturn.classList.toggle("hidden", !isAsk);

      elCharLabel.textContent = hostPrefix + label;
      elCharTimer.textContent = formatDuration(elapsed);
      if (isAsk) {
        elCharSpeech.textContent = t("charSpeechAsk");
        elCharSpeech.classList.remove("hidden");
      } else {
        elCharSpeech.classList.add("hidden");
      }

      elCardStatePill.textContent = hostPrefix + (s.phase === "error" ? t("errorPill") : isAsk ? t("askPill") : t("workingPill"));
      elTileWork.classList.add("active");
      elTileWait.classList.remove("active");
      elWorkTimerVal.textContent = formatDuration(elapsed);
      elWorkTimerSub.textContent = t("tileWorkSteps", { n: s.stepCount });
      elWaitTimerVal.textContent = "--:--";
      elWaitTimerVal.classList.add("muted");
      elWaitTimerSub.textContent = t("tileWaitWorking");
      elActivityBadge.textContent = badge;
      elActivityText.textContent = detail;

      if (s.stepsTotal > 0) {
        const pct = Math.min(100, Math.round((s.stepsDone / s.stepsTotal) * 100));
        elStepBarFill.style.width = pct + "%";
        elStepBarWrap.classList.remove("hidden");
      } else {
        elStepBarWrap.classList.add("hidden");
      }

      if (s.history.length > 0) {
        const recent = s.history.slice(0, 2).map(formatHistoryItem).join("  ·  ");
        elHistoryRow.textContent = t("historyRecent", { items: recent });
        elHistoryRow.classList.remove("hidden");
      } else {
        elHistoryRow.classList.add("hidden");
      }
    } else if (s.phase === "done") {
      const waitMs = s.doneAtMs ? now - s.doneAtMs : 0;
      const waitMin = Math.floor(waitMs / 60000);
      const overCap = waitMin >= MAX_WAIT_DISPLAY_MIN;
      const doneTitle = !overCap && waitMin >= 5 ? t("doneTitleMin", { m: waitMin }) : t("doneTitle");

      elCapsuleLabel.textContent = hostPrefix + doneTitle;
      elCapsuleTimer.textContent = overCap ? "" : "+" + formatDuration(waitMs);
      elCapsuleSub.textContent = s.responsePreview || t("doneWorkCost", { t: formatDuration(s.lastWorkMs) });
      elWaveBars.classList.add("hidden");
      elQuickReturn.classList.remove("hidden");

      elCharLabel.textContent = hostPrefix + t("doneShort");
      elCharTimer.textContent = overCap ? "" : "+" + formatDuration(waitMs);
      if (overCap) {
        elCharSpeech.classList.add("hidden");
      } else {
        elCharSpeech.textContent = waitMin >= 5 ? t("charSpeechWait", { m: waitMin }) : t("charSpeechDone");
        elCharSpeech.classList.remove("hidden");
      }

      elCardStatePill.textContent = hostPrefix + (!overCap && waitMin >= 5 ? t("doneWaitPill", { m: waitMin }) : t("donePill"));
      elTileWork.classList.remove("active");
      elTileWait.classList.toggle("active", !overCap);
      elWorkTimerVal.textContent = formatDuration(s.lastWorkMs);
      elWorkTimerSub.textContent = t("tileWorkDoneSteps", { n: s.stepCount });
      if (overCap) {
        elWaitTimerVal.textContent = "--:--";
        elWaitTimerVal.classList.add("muted");
        elWaitTimerSub.textContent = t("tileWaitIdle");
      } else {
        elWaitTimerVal.textContent = "+" + formatDuration(waitMs);
        elWaitTimerVal.classList.remove("muted");
        const nextMs = (state.config.Milestones || []).find((m) => m > waitMin);
        elWaitTimerSub.textContent = nextMs ? t("tileWaitNext", { m: nextMs }) : t("tileWaitClear");
      }
      elActivityBadge.textContent = "DONE";
      elActivityText.textContent = s.responsePreview || s.prompt || t("doneDetailFallback");
      elStepBarWrap.classList.add("hidden");

      if (s.history.length > 0) {
        elHistoryRow.textContent = t("historyLast", { item: formatHistoryItem(s.history[0]) });
        elHistoryRow.classList.remove("hidden");
      } else {
        elHistoryRow.classList.add("hidden");
      }
    }

    updateCharacterVisual(visualState);
    renderTasksBox(false);
    renderWindowsBox(false);
    renderMultiBadge();

    // Keep hitRect synced when card height changes while expanded
    if (state.morphPhase === "expanded") {
      reportHitRect(true);
    }

    let needsWatch = false;
    for (const sess of state.sessions.values()) {
      if (sess.phase === "thinking" || sess.phase === "working" || sess.phase === "error") {
        needsWatch = true;
        break;
      }
      if (sess.phase === "done" && !sess.seen) {
        needsWatch = true;
        break;
      }
    }
    if (needsWatch !== state.lastActivityReported) {
      state.lastActivityReported = needsWatch;
      postHost({ type: "activityState", active: needsWatch });
    }
  }

  // ================= ZERO-RESIZE INSTANT GPU EXPAND / COLLAPSE =================
  let hoverOpenTimer = null;
  let collapseFinishTimer = null;
  let isPointerDragging = false;

  function requestExpand() {
    clearTimeout(collapseFinishTimer);
    if (isPointerDragging) return;
    if (state.morphPhase === "expanded") return;

    state.morphPhase = "expanded";
    elShell.classList.remove("is-closing", "capsule-in");
    elShell.classList.add("is-expanded");
    if (state.activeSkin && state.activeSkin.type === "character") {
      elCharStage.classList.add("is-faded");
    }
    requestAnimationFrame(() => reportHitRect(true));
  }

  function beginSmoothCollapse() {
    clearTimeout(hoverOpenTimer);
    if (isPointerDragging) return;
    if (state.morphPhase === "collapsed" || state.morphPhase === "collapsing") return;

    state.morphPhase = "collapsing";
    elShell.classList.remove("is-expanded");
    elShell.classList.add("is-closing");

    clearTimeout(collapseFinishTimer);
    collapseFinishTimer = setTimeout(() => {
      if (state.morphPhase !== "collapsing") return;
      state.morphPhase = "collapsed";
      elShell.classList.remove("is-closing");
      elShell.classList.add("capsule-in");
      if (state.settingsOpen) setSettingsOpen(false);
      if (state.activeSkin && state.activeSkin.type === "character") {
        elCharStage.classList.remove("is-faded");
      }
      requestAnimationFrame(() => reportHitRect(false));
    }, 140);
  }

  function cancelSmoothCollapse() {
    if (state.morphPhase !== "collapsing") return;
    clearTimeout(collapseFinishTimer);
    state.morphPhase = "expanded";
    elShell.classList.remove("is-closing");
    elShell.classList.add("is-expanded");
    if (state.activeSkin && state.activeSkin.type === "character") {
      elCharStage.classList.add("is-faded");
    }
    requestAnimationFrame(() => reportHitRect(true));
  }

  function immediateCollapse() {
    clearTimeout(hoverOpenTimer);
    clearTimeout(collapseFinishTimer);
    state.morphPhase = "collapsed";
    elShell.classList.remove("is-expanded", "is-closing", "capsule-in");
    if (state.activeSkin && state.activeSkin.type === "character") {
      elCharStage.classList.remove("is-faded");
    }
    requestAnimationFrame(() => reportHitRect(false));
  }

  function scheduleOpen() {
    clearTimeout(collapseFinishTimer);
    if (isPointerDragging) return;
    if (state.morphPhase === "collapsing") {
      cancelSmoothCollapse();
      return;
    }
    if (state.morphPhase !== "collapsed") return;
    clearTimeout(hoverOpenTimer);
    hoverOpenTimer = setTimeout(() => {
      if (!isPointerDragging) requestExpand();
    }, 180);
  }

  elCapsule.addEventListener("mouseenter", scheduleOpen);
  elCapsule.addEventListener("mouseleave", () => clearTimeout(hoverOpenTimer));

  // In character mode: ONLY hovering the foot mini-pill expands the detail card!
  // Hovering the character herself plays a lively interactive pet animation & allows easy dragging.
  elCharPill.addEventListener("mouseenter", scheduleOpen);
  elCharPill.addEventListener("mouseleave", () => clearTimeout(hoverOpenTimer));

  elCharVisual.addEventListener("mouseenter", () => {
    clearTimeout(hoverOpenTimer);
    elCharStage.classList.add("is-petted");
  });
  elCharVisual.addEventListener("mouseleave", () => {
    elCharStage.classList.remove("is-petted");
  });

  elShell.addEventListener("mouseenter", () => {
    if (state.morphPhase === "collapsing") cancelSmoothCollapse();
  });

  // ================= DRAG vs CLICK =================
  function attachDragAndClick(el, onClickAction) {
    let downX = 0;
    let downY = 0;
    let moved = false;

    el.addEventListener("mousedown", (e) => {
      if (e.button !== 0) return;
      if (e.target.closest("button")) return;

      clearTimeout(hoverOpenTimer);
      downX = e.screenX;
      downY = e.screenY;
      moved = false;
      isPointerDragging = true;
      postHost({ type: "dragStart" });

      const onMove = (me) => {
        if (Math.abs(me.screenX - downX) > 4 || Math.abs(me.screenY - downY) > 4) {
          moved = true;
        }
      };

      const onUp = () => {
        window.removeEventListener("mousemove", onMove);
        window.removeEventListener("mouseup", onUp);
        isPointerDragging = false;
        postHost({ type: "dragEnd" });
        if (!moved && onClickAction) {
          onClickAction();
        }
      };

      window.addEventListener("mousemove", onMove);
      window.addEventListener("mouseup", onUp);
    });
  }

  function focusPrimaryWindow() {
    const s = pickPrimarySession();
    const w = s ? findMatchingWindowForHost(s.host) : null;
    postHost({ type: "focusAgy", hwnd: w ? w.hwnd : 0 });
  }

  attachDragAndClick(elCapsule, focusPrimaryWindow);
  attachDragAndClick(elCharStage, focusPrimaryWindow);
  document.querySelectorAll(".card-header").forEach((hdr) => attachDragAndClick(hdr, null));

  // ================= BUTTON HANDLERS =================
  elQuickReturn.addEventListener("click", (e) => {
    e.stopPropagation();
    focusPrimaryWindow();
  });

  elBtnFocusAgy.addEventListener("click", (e) => {
    e.stopPropagation();
    focusPrimaryWindow();
  });

  elBtnSkinsDir.addEventListener("click", (e) => {
    e.stopPropagation();
    postHost({ type: "openSkinsFolder" });
  });

  elBtnSettings.addEventListener("click", (e) => {
    e.stopPropagation();
    setSettingsOpen(true);
    // Hot-reload skins/ and locales/ when opening settings so new skin packs appear immediately!
    postHost({ type: "reloadAssets" });
  });

  elBtnBackMain.addEventListener("click", (e) => {
    e.stopPropagation();
    setSettingsOpen(false);
  });

  elBtnModeAutoOpt.addEventListener("click", (e) => {
    e.stopPropagation();
    state.config.VisibilityMode = "auto";
    postHost({ type: "updateConfig", visibilityMode: "auto" });
    renderAll();
  });

  elBtnModeAlwaysOpt.addEventListener("click", (e) => {
    e.stopPropagation();
    state.config.VisibilityMode = "always";
    postHost({ type: "updateConfig", visibilityMode: "always" });
    renderAll();
  });

  elBtnMute.addEventListener("click", (e) => {
    e.stopPropagation();
    state.config.Muted = !state.config.Muted;
    postHost({ type: "updateConfig", muted: state.config.Muted });
    renderAll();
  });

  elBtnMode.addEventListener("click", (e) => {
    e.stopPropagation();
    state.config.VisibilityMode = state.config.VisibilityMode === "always" ? "auto" : "always";
    postHost({ type: "updateConfig", visibilityMode: state.config.VisibilityMode });
    renderAll();
  });

  elBtnHide.addEventListener("click", (e) => {
    e.stopPropagation();
    immediateCollapse();
    postHost({ type: "hideNow" });
  });

  elBtnHideSettings.addEventListener("click", (e) => {
    e.stopPropagation();
    setSettingsOpen(false);
    immediateCollapse();
    postHost({ type: "hideNow" });
  });

  // ================= HOST MESSAGE RECEIVER =================
  if (window.chrome && window.chrome.webview) {
    window.chrome.webview.addEventListener("message", (event) => {
      const msg = event.data;
      if (!msg || !msg.type) return;

      if (msg.type === "init") {
        if (msg.config) state.config = msg.config;
        if (Array.isArray(msg.skins)) state.skins = msg.skins;
        if (Array.isArray(msg.locales)) state.locales = msg.locales;
        if (Array.isArray(msg.agyWindows)) state.agyWindows = msg.agyWindows;
        if (typeof msg.anchorRight === "boolean") {
          document.body.classList.toggle("anchor-right", msg.anchorRight);
          document.body.classList.toggle("anchor-left", !msg.anchorRight);
        }
        if (typeof msg.anchorBottom === "boolean") {
          document.body.classList.toggle("anchor-bottom", msg.anchorBottom);
          document.body.classList.toggle("anchor-top", !msg.anchorBottom);
        }
        state.agyForeground = !!msg.agyForeground;
        applyStaticLocale();
        renderMilestonePills();
        applySkin(state.config.SkinId);
      } else if (msg.type === "agyWindows") {
        state.agyWindows = Array.isArray(msg.windows) ? msg.windows : [];
        for (const w of state.agyWindows) {
          if (w.active) {
            const linked = findBestSessionForWindow(w);
            if (linked && linked.phase === "done") linked.seen = true;
          }
        }
        renderWindowsBox();
        renderAll();
      } else if (msg.type === "hookEvent") {
        handleHookEvent(msg.event);
      } else if (msg.type === "agyFocus") {
        state.agyForeground = !!msg.foreground;
        if (state.agyForeground) {
          for (const s of state.sessions.values()) {
            const w = findMatchingWindowForHost(s.host);
            if (s.phase === "done" && (!w || w.active)) {
              s.seen = true;
            }
          }
          beginSmoothCollapse();
        }
        renderAll();
      } else if (msg.type === "anchor") {
        document.body.classList.toggle("anchor-right", !!msg.anchorRight);
        document.body.classList.toggle("anchor-left", !msg.anchorRight);
        document.body.classList.toggle("anchor-bottom", !!msg.anchorBottom);
        document.body.classList.toggle("anchor-top", !msg.anchorBottom);
        requestAnimationFrame(() => reportHitRect(state.morphPhase === "expanded"));
      } else if (msg.type === "demo") {
        runDemo(msg.phase);
      } else if (msg.type === "visibility") {
        state.overlayVisible = !!msg.visible;
        if (state.overlayVisible) {
          renderAll();
          resumeSpriteAnimationIfVisible();
        } else {
          stopSpriteAnimation();
        }
      } else if (msg.type === "dragEnded") {
        isPointerDragging = false;
      } else if (msg.type === "beginCollapse") {
        beginSmoothCollapse();
      } else if (msg.type === "cancelCollapse") {
        cancelSmoothCollapse();
      } else if (msg.type === "forceCollapse") {
        immediateCollapse();
      }
    });
  }

  setInterval(() => {
    // Pause DOM churn when overlay is hidden; still check milestone chimes quietly
    if (state.overlayVisible) {
      renderAll();
    } else {
      const now = Date.now();
      const s = pickPrimarySession();
      if (s && s.phase === "done" && s.doneAtMs > 0 && !s.seen) {
        const waitMin = Math.floor((now - s.doneAtMs) / 60000);
        if (waitMin < MAX_WAIT_DISPLAY_MIN) {
          for (const m of state.config.Milestones || [5, 10, 20]) {
            if (waitMin >= m && !s.firedMilestones.has(m)) {
              s.firedMilestones.add(m);
              playChime("milestone");
            }
          }
        }
      }
    }
  }, 1000);
})();
