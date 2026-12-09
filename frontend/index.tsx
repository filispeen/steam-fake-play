import React, { useEffect, useMemo, useState } from "react";
import {
  callable,
  definePlugin,
  DialogButton,
  ErrorBoundary,
  Field,
  TextField,
  ToggleField,
} from "millennium";

// ============================================================================
// Backend RPC bindings
// ============================================================================

const rpcStartSimulation = callable<[{ appid: number; name: string }], string>("start_simulation");
const rpcStopSimulation = callable<[{ appid: number }], string>("stop_simulation");
const rpcStopAll = callable<[], string>("stop_all_simulations");
const rpcGetActive = callable<[], string>("get_active_simulations");
const rpcGetSettings = callable<[], string>("get_settings");
const rpcSetSettings = callable<[PluginSettings], string>("set_settings");

interface SimulatedGame {
  appid: number;
  name: string;
  started_at: number;
  pid: number;
}

interface RpcResponse {
  ok: boolean;
  error?: string;
  active: unknown;
}

interface PluginSettings {
  auto_stop_on_real_launch: boolean;
  block_if_really_running: boolean;
}

interface LibraryGame {
  appid: number;
  name: string;
}

/**
 * Lua's json.encode serializes an empty table `{}` as `{}` (object) instead of `[]`.
 * Always normalize `active` to a real JS Array.
 */
function normalizeActive(val: unknown): SimulatedGame[] {
  if (Array.isArray(val)) {
    return val.filter((g): g is SimulatedGame => Boolean(g && typeof g.appid === "number"));
  }
  if (val && typeof val === "object") {
    return Object.values(val as Record<string, SimulatedGame>).filter(
      (g): g is SimulatedGame => Boolean(g && typeof g.appid === "number")
    );
  }
  return [];
}

// ============================================================================
// Shared reactive store (syncs Settings Panel + Library Page Button + Hooks)
// ============================================================================

type Listener = () => void;

class SimulationStore {
  active: SimulatedGame[] = [];
  settings: PluginSettings = {
    auto_stop_on_real_launch: true,
    block_if_really_running: true,
  };
  lastError: string | null = null;
  busyAppIds = new Set<number>();
  private listeners = new Set<Listener>();

  subscribe(listener: Listener): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  private emit() {
    this.listeners.forEach((fn) => fn());
  }

  isSimulated(appid: number): boolean {
    return this.active.some((g) => g.appid === appid);
  }

  isReallyRunning(appid: number): boolean {
    if (this.isSimulated(appid)) return false;
    const overview = window.appStore?.GetAppOverviewByAppID?.(appid);
    if (!overview) return false;
    // Steam display_status 4 = Running
    return Boolean(overview.running || overview.local_per_client_data?.display_status === 4);
  }

  async refresh() {
    try {
      const raw = await rpcGetActive();
      const parsed: RpcResponse = JSON.parse(raw);
      if (parsed.ok) {
        this.active = normalizeActive(parsed.active);
        this.lastError = null;
        this.emit();
      }
    } catch (e) {
      this.lastError = String(e);
      this.emit();
    }
  }

  async loadSettings() {
    try {
      const raw = await rpcGetSettings();
      const parsed = JSON.parse(raw) as Partial<PluginSettings>;
      this.settings = {
        auto_stop_on_real_launch: parsed.auto_stop_on_real_launch ?? true,
        block_if_really_running: parsed.block_if_really_running ?? true,
      };
      this.emit();
    } catch {
      // keep defaults
    }
  }

  async updateSettings(patch: Partial<PluginSettings>) {
    this.settings = { ...this.settings, ...patch };
    this.emit();
    try {
      const raw = await rpcSetSettings(this.settings);
      const parsed = JSON.parse(raw) as PluginSettings;
      this.settings = parsed;
      this.emit();
    } catch {
      // ignore transient error
    }
  }

  async start(appid: number, name?: string) {
    if (this.busyAppIds.has(appid)) return;
    if (this.settings.block_if_really_running && this.isReallyRunning(appid)) {
      this.lastError = "This game is already running — simulation is blocked.";
      this.emit();
      return;
    }

    const resolvedName =
      name?.trim() ||
      window.appStore?.GetAppOverviewByAppID?.(appid)?.display_name ||
      `App ${appid}`;

    this.busyAppIds.add(appid);
    this.lastError = null;
    this.emit();

    try {
      const raw = await rpcStartSimulation({ appid, name: resolvedName });
      const parsed: RpcResponse = JSON.parse(raw);
      this.active = normalizeActive(parsed.active);
      if (!parsed.ok) {
        this.lastError = parsed.error || "Failed to start simulation.";
      }
    } catch (e) {
      this.lastError = String(e);
    } finally {
      this.busyAppIds.delete(appid);
      this.emit();
    }
  }

  async stop(appid: number) {
    if (this.busyAppIds.has(appid)) return;
    this.busyAppIds.add(appid);
    this.emit();

    try {
      const raw = await rpcStopSimulation({ appid });
      const parsed: RpcResponse = JSON.parse(raw);
      this.active = normalizeActive(parsed.active);
      this.lastError = parsed.ok ? null : parsed.error || null;
    } catch (e) {
      this.lastError = String(e);
    } finally {
      this.busyAppIds.delete(appid);
      this.emit();
    }
  }

  async stopAll() {
    try {
      const raw = await rpcStopAll();
      const parsed: RpcResponse = JSON.parse(raw);
      this.active = normalizeActive(parsed.active);
      this.lastError = null;
      this.emit();
    } catch (e) {
      this.lastError = String(e);
      this.emit();
    }
  }
}

const store = new SimulationStore();

function useSimulationStore() {
  const [, forceUpdate] = useState(0);
  useEffect(() => store.subscribe(() => forceUpdate((n) => n + 1)), []);
  return store;
}

function formatDuration(startedAtSec: number, nowMs: number): string {
  const diff = Math.max(0, Math.floor(nowMs / 1000) - startedAtSec);
  const h = Math.floor(diff / 3600);
  const m = Math.floor((diff % 3600) / 60);
  const s = diff % 60;
  const pad = (v: number) => String(v).padStart(2, "0");
  return `${pad(h)}:${pad(m)}:${pad(s)}`;
}

// ============================================================================
// 1. Auto-stop hook on real Steam game launch
// ============================================================================

function setupRealLaunchGuard(): () => void {
  const unregisters: Array<() => void> = [];

  const reg = window.SteamClient?.Apps?.RegisterForGameActionStart?.(
    (_actionId, gameId, actionName) => {
      if (!store.settings.auto_stop_on_real_launch) return;

      const appId = parseInt(String(gameId), 10);
      if (!Number.isFinite(appId) || appId <= 0) return;

      const lowerAction = (actionName || "").toLowerCase();
      const isLaunch =
        lowerAction === "" ||
        lowerAction.includes("launch") ||
        lowerAction.includes("play") ||
        lowerAction.includes("run");

      if (isLaunch && store.isSimulated(appId)) {
        console.log(
          `[FakePlay] Real launch detected for AppID ${appId}; stopping simulation automatically.`
        );
        void store.stop(appId);
      }
    }
  );

  if (reg?.unregister) {
    unregisters.push(reg.unregister);
  }

  const intervalId = window.setInterval(() => {
    void store.refresh();
  }, 5000);
  unregisters.push(() => window.clearInterval(intervalId));

  return () => {
    unregisters.forEach((fn) => {
      try {
        fn();
      } catch {
        // ignore
      }
    });
  };
}

// ============================================================================
// 2. Steam Library Game Page injected button (class-hash-resilient DOM)
// ============================================================================

const BUTTON_ID = "millennium-fake-play-lib-btn";
const STYLE_ID = "millennium-fake-play-lib-style";

function ensureButtonStyles(doc: Document) {
  if (doc.getElementById(STYLE_ID)) return;
  const style = doc.createElement("style");
  style.id = STYLE_ID;
  style.textContent = `
    #${BUTTON_ID} {
      display: inline-flex;
      align-items: center;
      justify-content: center;
      gap: 9px;
      padding: 0 18px;
      margin-left: 10px;
      align-self: center;
      border: none;
      border-radius: 2px;
      font-family: inherit;
      font-size: 15px;
      font-weight: 400;
      letter-spacing: 0.06em;
      text-transform: uppercase;
      color: #dfe3e6;
      background: rgba(103, 112, 123, 0.28);
      cursor: pointer;
      white-space: nowrap;
      flex-shrink: 0;
      box-sizing: border-box;
      transition: background 120ms ease, color 120ms ease, filter 120ms ease;
    }
    #${BUTTON_ID}:hover:not(:disabled) {
      background: rgba(103, 112, 123, 0.48);
      color: #ffffff;
    }
    #${BUTTON_ID}:active:not(:disabled) {
      background: rgba(103, 112, 123, 0.6);
    }
    #${BUTTON_ID}[data-simulating="1"] {
      color: #ffffff;
      background: linear-gradient(90deg, #06bfff 0%, #2d73ff 100%);
      box-shadow: 0 2px 6px rgba(0, 0, 0, 0.25);
    }
    #${BUTTON_ID}[data-simulating="1"]:hover:not(:disabled) {
      filter: brightness(1.1);
    }
    #${BUTTON_ID}:disabled {
      opacity: 0.45;
      cursor: not-allowed;
    }
    #${BUTTON_ID} svg {
      width: 15px;
      height: 15px;
      fill: currentColor;
      flex-shrink: 0;
    }
  `;
  (doc.head || doc.documentElement).appendChild(style);
}

function extractAppIdFromImgSrc(src: string): number | null {
  const m =
    src.match(/\/(?:assets|apps|librarycache)\/(\d+)[/_.-]/) ||
    src.match(/\/app\/(\d+)\//) ||
    src.match(/[/_](\d+)_(?:library_hero|logo|header|hero)/i);
  if (m) {
    const id = parseInt(m[1], 10);
    if (id > 0) return id;
  }
  return null;
}

function detectViewedAppId(doc: Document): number | null {
  const winAny = window as unknown as Record<string, any>;
  const routePath: string =
    winAny.MainWindowBrowserManager?.m_lastLocation?.pathname ||
    winAny.uiStore?.currentGameListSelection?.nAppId ||
    doc.defaultView?.location?.href ||
    "";

  if (typeof routePath === "number" && routePath > 0) {
    return routePath;
  }
  const urlMatch = String(routePath).match(/\/library\/app\/(\d+)/);
  if (urlMatch) {
    return parseInt(urlMatch[1], 10);
  }

  const imgs = doc.querySelectorAll("img[src]");
  for (let i = 0; i < imgs.length; i++) {
    const img = imgs[i] as HTMLImageElement;
    const rect = img.getBoundingClientRect();
    if (rect.width < 120 || rect.left < 200) continue;
    const id = extractAppIdFromImgSrc(img.getAttribute("src") || "");
    if (id) return id;
  }

  return null;
}

const PLAY_LABELS = /^(play|install|stop|resume|update|download|stream|launch|cancel|pre-load|грати|встановити|зупинити|оновити|завантажити|продовжити|играть|установить|остановить)$/i;

function findPlayButtonAnchor(doc: Document): HTMLElement | null {
  const semantic =
    doc.querySelector<HTMLElement>('[class*="appactionbutton_PlayButtonContainer"]') ||
    doc.querySelector<HTMLElement>('[class*="appdetailsplaysection_ActionSection"]');
  if (semantic) return semantic;

  const candidates = doc.querySelectorAll<HTMLElement>('button, div[role="button"], span');
  for (let i = 0; i < candidates.length; i++) {
    const el = candidates[i];
    if (el.id === BUTTON_ID || el.closest(`#${BUTTON_ID}`)) continue;
    const text = (el.textContent || "").trim();
    if (!PLAY_LABELS.test(text)) continue;

    const rect = el.getBoundingClientRect();
    if (rect.left > 220 && rect.top > 120 && rect.top < 650 && rect.width >= 40 && rect.height >= 24) {
      let cur: HTMLElement | null = el;
      for (let depth = 0; depth < 4 && cur?.parentElement; depth++) {
        const pStyle = (doc.defaultView || window).getComputedStyle(cur.parentElement);
        if (
          (pStyle.display === "flex" || pStyle.display === "inline-flex") &&
          pStyle.flexDirection !== "column" &&
          cur.parentElement.getBoundingClientRect().width > 350
        ) {
          return cur;
        }
        cur = cur.parentElement;
      }
      return el;
    }
  }

  return null;
}

const SVG_NS = "http://www.w3.org/2000/svg";

function createIconSvg(doc: Document, simulating: boolean): SVGSVGElement {
  const svg = doc.createElementNS(SVG_NS, "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  const path = doc.createElementNS(SVG_NS, "path");
  // Crisp square Stop icon when active, clean gamepad icon when idle
  path.setAttribute(
    "d",
    simulating
      ? "M6 6h12v12H6z"
      : "M21 6H3c-1.1 0-2 .9-2 2v8c0 1.1.9 2 2 2h18c1.1 0 2-.9 2-2V8c0-1.1-.9-2-2-2zm-10 7H8v3H6v-3H3v-2h3V8h2v3h3v2zm4.5 2c-.83 0-1.5-.67-1.5-1.5s.67-1.5 1.5-1.5 1.5.67 1.5 1.5-.67 1.5-1.5 1.5zm4-3c-.83 0-1.5-.67-1.5-1.5S18.67 9 19.5 9s1.5.67 1.5 1.5-.67 1.5-1.5 1.5z"
  );
  svg.appendChild(path);
  return svg;
}

function updateDomButton(btn: HTMLButtonElement, appId: number, anchor: HTMLElement) {
  const isSimulating = store.isSimulated(appId);
  const isBusy = store.busyAppIds.has(appId);
  const isReallyRunning = store.isReallyRunning(appId);
  const disabled =
    isBusy || (!isSimulating && store.settings.block_if_really_running && isReallyRunning);

  btn.disabled = disabled;
  btn.dataset.appid = String(appId);
  btn.dataset.simulating = isSimulating ? "1" : "0";

  // Match the exact pixel height of Steam's PLAY / LAUNCH button
  const anchorHeight = Math.round(anchor.getBoundingClientRect().height);
  btn.style.height = anchorHeight >= 34 && anchorHeight <= 56 ? `${anchorHeight}px` : "44px";

  const label = isBusy
    ? "Working..."
    : isSimulating
      ? "Stop Simulating"
      : isReallyRunning && store.settings.block_if_really_running
        ? "Running"
        : "Simulate";

  btn.title = isSimulating
    ? "Stop simulating this game"
    : "Show as In-Game to friends without launching the game";

  const prevState = btn.dataset.iconState;
  const nextState = isSimulating ? "stop" : "idle";
  let text = btn.querySelector<HTMLSpanElement>("[data-fp-label]");

  if (prevState !== nextState || !text) {
    btn.textContent = "";
    btn.dataset.iconState = nextState;
    btn.appendChild(createIconSvg(btn.ownerDocument, isSimulating));
    text = btn.ownerDocument.createElement("span");
    text.setAttribute("data-fp-label", "1");
    btn.appendChild(text);
  }
  text.textContent = label;
}

function attachToDesktopDocument(doc: Document): () => void {
  ensureButtonStyles(doc);
  let scheduled = false;

  const sync = () => {
    scheduled = false;
    const anchor = findPlayButtonAnchor(doc);
    if (!anchor || !anchor.parentElement) {
      doc.getElementById(BUTTON_ID)?.remove();
      return;
    }

    const appId = detectViewedAppId(doc);
    if (!appId) {
      doc.getElementById(BUTTON_ID)?.remove();
      return;
    }

    let btn = doc.getElementById(BUTTON_ID) as HTMLButtonElement | null;
    if (!btn) {
      btn = doc.createElement("button");
      btn.id = BUTTON_ID;
      btn.type = "button";
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        const id = parseInt(btn?.dataset.appid || "0", 10);
        if (!id) return;
        if (store.isSimulated(id)) {
          void store.stop(id);
        } else {
          void store.start(id);
        }
      });
      anchor.parentElement.insertBefore(btn, anchor.nextSibling);
    } else if (btn.parentElement !== anchor.parentElement) {
      anchor.parentElement.insertBefore(btn, anchor.nextSibling);
    }

    updateDomButton(btn, appId, anchor);
  };

  const scheduleSync = () => {
    if (scheduled) return;
    scheduled = true;
    (doc.defaultView || window).requestAnimationFrame(sync);
  };

  const observer = new MutationObserver(scheduleSync);
  if (doc.body) {
    observer.observe(doc.body, { childList: true, subtree: true });
  }
  const unsubStore = store.subscribe(scheduleSync);
  sync();

  return () => {
    observer.disconnect();
    unsubStore();
    doc.getElementById(BUTTON_ID)?.remove();
    doc.getElementById(STYLE_ID)?.remove();
  };
}

function setupLibraryButtonInjector(): () => void {
  const attachedDocs = new WeakSet<Document>();
  const cleanups: Array<() => void> = [];

  const tryAttachWindow = (win?: Window | null) => {
    if (!win?.document?.body) return;
    // Skip tiny popups (tooltips, dropdown menus)
    if (win.innerWidth > 0 && win.innerWidth < 500) return;
    const doc = win.document;
    if (attachedDocs.has(doc)) return;
    attachedDocs.add(doc);
    cleanups.push(attachToDesktopDocument(doc));
  };

  const scanPopups = () => {
    const popups = window.g_PopupManager?.GetExistingPopups?.() ?? [];
    for (const p of popups) {
      tryAttachWindow(p.window || p.m_popup);
    }
  };

  scanPopups();

  const popupReg = window.g_PopupManager?.AddPopupCreatedCallback?.((p) => {
    tryAttachWindow(p.window || p.m_popup);
  });
  if (typeof popupReg === "function") {
    cleanups.push(popupReg);
  } else if (popupReg && typeof popupReg.unregister === "function") {
    cleanups.push(() => popupReg.unregister());
  }

  window.Millennium?.AddWindowCreateHook?.((ctx) => {
    tryAttachWindow(ctx.m_popup || ctx.window);
  });

  const scanTimer = window.setInterval(scanPopups, 2000);
  cleanups.push(() => window.clearInterval(scanTimer));

  return () => {
    cleanups.forEach((fn) => {
      try {
        fn();
      } catch {
        // ignore
      }
    });
  };
}

// ============================================================================
// 3. Millennium Settings Panel (Active list + Library search + Quick AppID)
// ============================================================================

function GamepadIcon() {
  return (
    <svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor">
      <path d="M21 6H3c-1.1 0-2 .9-2 2v8c0 1.1.9 2 2 2h18c1.1 0 2-.9 2-2V8c0-1.1-.9-2-2-2zm-10 7H8v3H6v-3H3v-2h3V8h2v3h3v2zm4.5 2c-.83 0-1.5-.67-1.5-1.5s.67-1.5 1.5-1.5 1.5.67 1.5 1.5-.67 1.5-1.5 1.5zm4-3c-.83 0-1.5-.67-1.5-1.5S18.67 9 19.5 9s1.5.67 1.5 1.5-.67 1.5-1.5 1.5z" />
    </svg>
  );
}

function SettingsPanel() {
  const state = useSimulationStore();
  const [query, setQuery] = useState("");
  const [nowMs, setNowMs] = useState(() => Date.now());

  useEffect(() => {
    void store.refresh();
    void store.loadSettings();
    const timer = window.setInterval(() => setNowMs(Date.now()), 1000);
    return () => window.clearInterval(timer);
  }, []);

  const activeList = Array.isArray(state.active) ? state.active : [];

  const libraryGames = useMemo<LibraryGame[]>(() => {
    const apps = window.appStore?.allApps ?? [];
    return apps
      .filter((a) => a.appid > 0 && a.display_name && (a.app_type === undefined || a.app_type === 1))
      .map((a) => ({ appid: a.appid, name: a.display_name }))
      .sort((a, b) => a.name.localeCompare(b.name));
  }, [activeList.length]);

  const filteredGames = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return [];
    return libraryGames
      .filter((g) => g.name.toLowerCase().includes(q) || String(g.appid) === q)
      .slice(0, 12);
  }, [libraryGames, query]);

  const directAppId = /^\d+$/.test(query.trim()) ? parseInt(query.trim(), 10) : null;

  return (
    <ErrorBoundary>
      <div style={{ display: "flex", flexDirection: "column", gap: "12px" }}>
        <Field
          label={`Active Simulations (${activeList.length})`}
          description="All games currently shown as In-Game on your Steam profile."
        >
          {activeList.length > 0 && (
            <DialogButton onClick={() => void state.stopAll()}>
              Stop All
            </DialogButton>
          )}
        </Field>

        {state.lastError && (
          <div
            style={{
              padding: "8px 12px",
              borderRadius: "4px",
              background: "rgba(217, 65, 65, 0.2)",
              border: "1px solid rgba(217, 65, 65, 0.5)",
              color: "#ffb4b4",
              fontSize: "12px",
            }}
          >
            {state.lastError}
          </div>
        )}

        {activeList.length === 0 ? (
          <div style={{ opacity: 0.7, fontSize: "13px", padding: "4px 0" }}>
            No games are currently being simulated. Pick a game below or click "Simulate Game" on its Library page.
          </div>
        ) : (
          <div style={{ display: "flex", flexDirection: "column", gap: "8px" }}>
            {activeList.map((game) => (
              <div
                key={game.appid}
                style={{
                  display: "flex",
                  alignItems: "center",
                  justifyContent: "space-between",
                  padding: "10px 12px",
                  borderRadius: "2px",
                  background: "rgba(26, 159, 255, 0.1)",
                  border: "1px solid rgba(26, 159, 255, 0.32)",
                }}
              >
                <div>
                  <div style={{ fontWeight: 600, fontSize: "14px" }}>{game.name}</div>
                  <div style={{ fontSize: "12px", opacity: 0.75 }}>
                    AppID: {game.appid} · Elapsed: {formatDuration(game.started_at, nowMs)}
                  </div>
                </div>
                <DialogButton
                  disabled={state.busyAppIds.has(game.appid)}
                  onClick={() => void state.stop(game.appid)}
                >
                  Stop
                </DialogButton>
              </div>
            ))}
          </div>
        )}

        <TextField
          label="Add game to simulation (library title or AppID)"
          placeholder="e.g. Dota 2, Elite Dangerous, or 570..."
          value={query}
          onChange={(e) => setQuery(e.target.value)}
        />

        {directAppId !== null &&
          directAppId > 0 &&
          !filteredGames.some((g) => g.appid === directAppId) && (
            <Field label={`Simulate by AppID: ${directAppId}`}>
              <DialogButton
                disabled={state.isSimulated(directAppId) || state.busyAppIds.has(directAppId)}
                onClick={() => void state.start(directAppId)}
              >
                {state.isSimulated(directAppId) ? "Already Active" : "Simulate"}
              </DialogButton>
            </Field>
          )}

        {filteredGames.length > 0 && (
          <div style={{ display: "flex", flexDirection: "column", gap: "6px" }}>
            {filteredGames.map((game) => {
              const active = state.isSimulated(game.appid);
              const busy = state.busyAppIds.has(game.appid);
              const real = state.isReallyRunning(game.appid);
              return (
                <div
                  key={game.appid}
                  style={{
                    display: "flex",
                    alignItems: "center",
                    justifyContent: "space-between",
                    padding: "8px 10px",
                    borderRadius: "4px",
                    background: "rgba(255, 255, 255, 0.04)",
                  }}
                >
                  <div>
                    <div style={{ fontSize: "13px", fontWeight: 500 }}>{game.name}</div>
                    <div style={{ fontSize: "11px", opacity: 0.65 }}>AppID: {game.appid}</div>
                  </div>
                  <DialogButton
                    disabled={busy || (!active && state.settings.block_if_really_running && real)}
                    onClick={() =>
                      active
                        ? void state.stop(game.appid)
                        : void state.start(game.appid, game.name)
                    }
                  >
                    {active ? "Stop" : real ? "Running" : "Simulate"}
                  </DialogButton>
                </div>
              );
            })}
          </div>
        )}

        <ToggleField
          label="Auto-stop on real game launch"
          description="Automatically stops the simulation as soon as you launch the same game for real."
          checked={state.settings.auto_stop_on_real_launch}
          onChange={(checked) => void state.updateSettings({ auto_stop_on_real_launch: checked })}
        />

        <ToggleField
          label="Block simulation while game is running"
          description="Prevents starting a simulation for a game that is already genuinely open."
          checked={state.settings.block_if_really_running}
          onChange={(checked) => void state.updateSettings({ block_if_really_running: checked })}
        />
      </div>
    </ErrorBoundary>
  );
}

// ============================================================================
// Plugin Entry Point
// ============================================================================

export default definePlugin(() => {
  void store.loadSettings();
  void store.refresh();

  const cleanupGuard = setupRealLaunchGuard();
  const cleanupLibBtn = setupLibraryButtonInjector();

  return {
    title: "Fake Play",
    icon: <GamepadIcon />,
    content: <SettingsPanel />,
    onDismount() {
      cleanupGuard();
      cleanupLibBtn();
    },
  };
});
