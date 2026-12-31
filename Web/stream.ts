import type xStreamingPlayer from "xstreaming-player";
import type { InputFrame } from "xstreaming-player/dist/Channel/Input";
import type { Pressures } from "./lib/virtualKeyboard";
import { copyVideoFrame, exitActions } from "./lib/streamTools";
import { accountActions } from "./lib/account";
import { ownerCaptureGuard } from "./lib/ownerCapture";
import { connectVirtualKeyboard } from "./lib/playerBridge";

type Player = xStreamingPlayer;
type Hook = { memoizedState: unknown; next?: Hook };
type Fiber = { return?: Fiber; memoizedState?: Hook; alternate?: Fiber };

function isStream() {
  return window.top === window && location.protocol === "app:" && location.hostname === "." &&
    !location.port && location.href.startsWith("app://./") &&
    /^\/(en|zh|zht|pt|jp)\/stream\/?$/.test(location.pathname);
}

// 1.13.0 keeps xPlayer in a React state hook owned by the stream page. Look
// only on the video holder's ancestor chain. Do not traverse the user store,
// account information, browser tabs, or any other process.
function livePlayer(holder: HTMLElement): Player | undefined {
  const ref = Object.keys(holder).find(key => key.startsWith("__reactFiber$"));
  if (!ref) return;
  let node = (holder as unknown as Record<string, Fiber>)[ref] as Fiber | undefined;
  for (let depth = 0; node && depth < 24; depth++, node = node.return) {
    for (const fiber of [node, node.alternate]) {
      let hook = fiber?.memoizedState;
      for (let index = 0; hook && index < 96; index++, hook = hook.next) {
        const p = hook.memoizedState as Player | undefined;
        if (p?._elementHolder === "videoHolder" && p._config && p._webrtcClient?.connectionState === "connected" &&
            typeof p.getChannelProcessor === "function" && p.getChannelProcessor("input")?._state === "connected" &&
            p._keyboardDriver?._mouseKeyboardConfig && typeof p._keyboardDriver?.onKeyDown === "function" &&
            typeof p._keyboardDriver?.onKeyUp === "function" && typeof p._keyboardDriver?.requestState === "function" &&
            typeof p._inputDriver?.requestStates === "function" &&
            typeof p.getChannelProcessor("input")?.queueGamepadState === "function" &&
            typeof p.getChannelProcessor("input")?.mergeState === "function" &&
            p.getChannel?.("input")?.readyState === "open") return p;
      }
    }
  }
}

// This object stays in a private DevTools object group, never on window.
// Only fixed operations on this player can be requested by the helper.
export function openStream() {
  if (!isStream()) return null;
  const holder = document.getElementById("videoHolder");
  if (!holder) return null;
  const player = livePlayer(holder);
  if (!player) return null;
  const channel = player.getChannelProcessor("input");
  let closed = false;
  type Shot = { data: string; offset: number; expiry: number; owner: boolean; current: () => boolean };
  const frames = new Map<number, Shot>();
  let stopping = false;
  let normalStop: (() => void) | undefined;
  const forgetFrame = (id: number) => { frames.delete(id); };
  let heartbeat = performance.now();
  const attached = () => {
    try {
      return !closed && isStream() && holder.isConnected &&
        player._webrtcClient?.connectionState === "connected" &&
        player.getChannelProcessor("input") === channel && channel._state === "connected" &&
        player.getChannel("input")?.readyState === "open";
    } catch { return false; }
  };
  const unobstructed = () => !stopping && attached() &&
    !document.pointerLockElement &&
    !document.querySelector('[role="dialog"], [data-stream-menu], .loading') &&
    !document.activeElement?.closest('input, textarea, select, [role="textbox"], [contenteditable]:not([contenteditable="false"])');

  const usable = () => document.hasFocus() && !document.hidden && unobstructed();
  const ownerGuard = ownerCaptureGuard(holder, player, () =>
    unobstructed() && performance.now() - heartbeat <= 1200 && livePlayer(holder) === player);
  const eligible = () => usable() && player._config?.input_legacykeyboard === true;
  // Only an explicit, session-verified menu operation may hold one of the
  // fixed navigation buttons when the ordinary overlay is inactive.
  const navigationReady = () => unobstructed() && player._config?.input_legacykeyboard === true &&
    performance.now() - heartbeat <= 1200 && livePlayer(holder) === player;
  let account: ReturnType<typeof accountActions>;
  const pad = connectVirtualKeyboard(player, {
    eligible: () => eligible() || (account.tapping && navigationReady()),
    nativeState: () => (window as Window & { gpState?: InputFrame }).gpState,
  });
  account = accountActions(holder, player, pad, navigationReady);
  const interrupt = (e: Event) => { if (e.isTrusted) account.cancel(); };
  const physical = (event: KeyboardEvent) => {
    if (!event.isTrusted || closed) return;
    // macOS can deliver Command before consuming the app switch shortcut.
    // Still let the original keyboard state veto any actual mapped input.
    if (event.key !== "Meta" && !(event.metaKey && event.key === "Tab")) account.cancel();
    pad.physicalChanged(event.key);
  };
  const release = () => { account.cancel(); pad.release(); };
  const loseFocus = () => {
    for (const [id, frame] of frames) if (!frame.owner) forgetFrame(id);
    if (!account.tapping) pad.release();
    account.check();
  };
  function dispose() {
    if (closed) return;
    closed = true;
    normalStop = undefined;
    frames.clear();
    clearInterval(timer);
    window.removeEventListener("blur", loseFocus);
    window.removeEventListener("pagehide", dispose);
    document.removeEventListener("visibilitychange", loseFocus);
    document.removeEventListener("pointerlockchange", release);
    window.removeEventListener("keydown", physical);
    window.removeEventListener("keyup", physical);
    window.removeEventListener("pointerdown", interrupt, true);
    account.cancel();
    pad.dispose();
  }
  window.addEventListener("pointerdown", interrupt, true);
  window.addEventListener("blur", loseFocus);
  window.addEventListener("pagehide", dispose);
  document.addEventListener("visibilitychange", loseFocus);
  document.addEventListener("pointerlockchange", release);
  window.addEventListener("keydown", physical);
  window.addEventListener("keyup", physical);
  const timer = setInterval(() => {
    if (!attached() || !pad.mappingCurrent() || performance.now() - heartbeat > 1200) dispose();
    else if (!eligible() && !account.tapping) pad.release();
    account.check();
    for (const [id, frame] of frames) if (!frame.current() || performance.now() > frame.expiry) forgetFrame(id);
  }, 120);
  return {
    status(holding = true) {
      if (!attached() || !pad.mappingCurrent() || performance.now() - heartbeat > 1200) { dispose(); return null; }
      heartbeat = performance.now();
      // The input channel may open while XStreaming still covers the player
      // with its loading screen. Background ownership is independent of focus.
      const clear = unobstructed();
      const usableNow = clear && document.hasFocus() && !document.hidden;
      const ready = usableNow && player._config?.input_legacykeyboard === true;
      account.check();
      if (document.getElementById("actionBar")) {
        // The original page unmounts its action bar after five idle seconds.
        // Retain only this connected player's normal callback until disposal.
        normalStop = exitActions(holder, player).disconnect ?? normalStop;
      }
      // The host repeats neutral state on every idle heartbeat. This covers
      // a lost release even if later status requests still get through.
      if (!account.tapping && (!ready || !holding)) pad.release();
      return {
        accountReady: account.isConsole && navigationReady(),
        ready, console: account.isConsole, activeGame: account.isConsole ? account.activeGame : "none", usable: usableNow, keys: player._config.input_legacykeyboard === true ? pad.keys : {}, native: player._gamepad_kernal === "Native",
        ownerStop: clear ? "ready" : document.querySelector(".loading") ? "loading" : "blocked",
        locked: !!document.pointerLockElement, x: window.screenX,
        y: window.screenY + Math.max(0, window.outerHeight - window.innerHeight),
        width: window.innerWidth, height: window.innerHeight,
      };
    },
    apply(data: Pressures) {
      if (performance.now() - heartbeat > 1200) { dispose(); return false; }
      if (!eligible()) { loseFocus(); return false; }
      account.cancel();
      return pad.apply(data);
    },
    beginAccount: account.begin,
    beginGameQuit: account.beginGameQuit,
    beginApex: account.beginApex,
    apexStep: account.apexStep,
    beginProfiles: account.beginProfiles,
    armProfiles: account.armProfiles,
    profileStep: account.profileStep,
    gameStep: account.gameStep,
    accountValid: account.valid,
    accountFrame: account.frame,
    accountStep: account.step,
    endAccount: account.end,
    async capture(id: number, fromOwner = false) {
      if (!Number.isSafeInteger(id) || id < 1 || frames.has(id) || frames.size >= 3) return 0;
      const owner = fromOwner === true;
      // The foreground shutter still draws synchronously on mouse-down.
      // A background request can only read this exact, verified session.
      const allowed = owner ? await ownerGuard() : usable;
      if (allowed === "wait") return -1;
      if (!allowed || !allowed() || frames.has(id) || frames.size >= 3) return 0;
      const started = performance.now();
      const frame: Shot = { data: "", offset: 0, expiry: started + 7500, owner, current: allowed };
      frames.set(id, frame);
      const current = () => frames.get(id) === frame && allowed() && performance.now() - heartbeat <= 1200;
      try {
        // A decoded image is locked on the first synchronous draw. Only a
        // missing video frame can be retried, never an already captured image.
        for (const delay of [0, 24, 48, 96]) {
          if (delay) await new Promise(resolve => setTimeout(resolve, delay));
          if (!current() || performance.now() - started > 350) break;
          const frozen = copyVideoFrame(holder);
          if (!frozen) continue;
          const data = await frozen;
          if (!current() || !data) break;
          frame.data = data;
          return data.length;
        }
      } catch { /* A tainted or invalid source is never read another way. */ }
      if (frames.get(id) === frame) forgetFrame(id);
      return 0;
    },
    nextFramePart(id: number) {
      const frame = frames.get(id);
      if (!frame || !frame.data || !frame.current() || performance.now() > frame.expiry ||
          performance.now() - heartbeat > 1200) { forgetFrame(id); return ""; }
      const part = frame.data.slice(frame.offset, frame.offset + 512 * 1024);
      frame.offset += part.length;
      if (frame.offset === frame.data.length) forgetFrame(id);
      return part;
    },
    forgetFrame,
    disconnect(fromOwner = false) {
      // Only the fixed, authenticated stop command can end this same live
      // session in the background. Never activate a window or post input.
      if (!(fromOwner === true ? unobstructed() : usable()) || performance.now() - heartbeat > 1200) return false;
      if (fromOwner === true && livePlayer(holder) !== player) return false;
      const actions = exitActions(holder, player);
      const finish = actions.disconnect ?? normalStop ?? actions.leave;
      if (!finish) return false;
      stopping = true;
      release();
      frames.clear();
      try { finish(); return true; }
      catch { stopping = false; return false; }
    },
    release, dispose,
  };
}
