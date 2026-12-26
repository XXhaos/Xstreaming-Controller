import type xStreamingPlayer from "xstreaming-player";
import type { InputFrame } from "xstreaming-player/dist/Channel/Input";
import type { Pressures } from "./lib/virtualKeyboard";
import { copyVideoFrame, exitActions } from "./lib/streamTools";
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
  const frames = new Map<number, { data: string; offset: number; expiry: number }>();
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
  const usable = () => !stopping && attached() && document.hasFocus() && !document.hidden &&
    !document.pointerLockElement &&
    !document.querySelector('[role="dialog"], [data-stream-menu], .loading') &&
    !document.activeElement?.closest('input, textarea, select, [role="textbox"], [contenteditable]:not([contenteditable="false"])');

  const eligible = () => usable() && player._config?.input_legacykeyboard === true;
  const pad = connectVirtualKeyboard(player, {
    eligible, nativeState: () => (window as Window & { gpState?: InputFrame }).gpState,
  });
  const physical = (event: KeyboardEvent) => {
    if (event.isTrusted && !closed) pad.physicalChanged(event.key);
  };
  const release = () => pad.release();
  function dispose() {
    if (closed) return;
    closed = true;
    normalStop = undefined;
    frames.clear();
    clearInterval(timer);
    window.removeEventListener("blur", release);
    window.removeEventListener("pagehide", dispose);
    document.removeEventListener("visibilitychange", release);
    document.removeEventListener("pointerlockchange", release);
    window.removeEventListener("keydown", physical);
    window.removeEventListener("keyup", physical);
    pad.dispose();
  }
  window.addEventListener("blur", release);
  window.addEventListener("pagehide", dispose);
  document.addEventListener("visibilitychange", release);
  document.addEventListener("pointerlockchange", release);
  window.addEventListener("keydown", physical);
  window.addEventListener("keyup", physical);
  const timer = setInterval(() => {
    if (!attached() || !pad.mappingCurrent() || performance.now() - heartbeat > 1200) dispose();
    else if (!eligible()) release();
    if (frames.size && !usable()) frames.clear();
    for (const [id, frame] of frames) if (performance.now() > frame.expiry) forgetFrame(id);
  }, 120);
  return {
    status(holding = true) {
      if (!attached() || !pad.mappingCurrent() || performance.now() - heartbeat > 1200) { dispose(); return null; }
      heartbeat = performance.now();
      const ready = eligible();
      if (document.getElementById("actionBar")) {
        // The original page unmounts its action bar after five idle seconds.
        // Retain only this connected player's normal callback until disposal.
        normalStop = exitActions(holder, player).disconnect ?? normalStop;
      }
      // The host repeats neutral state on every idle heartbeat. This covers
      // a lost release even if later status requests still get through.
      if (!ready || !holding) release();
      return {
        ready, usable: usable(), keys: player._config.input_legacykeyboard === true ? pad.keys : {}, native: player._gamepad_kernal === "Native",
        locked: !!document.pointerLockElement, x: window.screenX,
        y: window.screenY + Math.max(0, window.outerHeight - window.innerHeight),
        width: window.innerWidth, height: window.innerHeight,
      };
    },
    apply(data: Pressures) {
      if (performance.now() - heartbeat > 1200) { dispose(); return false; }
      return pad.apply(data);
    },
    async capture(id: number) {
      if (!Number.isSafeInteger(id) || id < 1 || frames.has(id) || frames.size >= 3) return 0;
      const started = performance.now();
      const frame = { data: "", offset: 0, expiry: started + 7500 };
      frames.set(id, frame);
      const current = () => frames.get(id) === frame && usable() && performance.now() - heartbeat <= 1200;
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
      if (!frame || !frame.data || !usable() || performance.now() > frame.expiry) { forgetFrame(id); return ""; }
      const part = frame.data.slice(frame.offset, frame.offset + 512 * 1024);
      frame.offset += part.length;
      if (frame.offset === frame.data.length) forgetFrame(id);
      return part;
    },
    forgetFrame,
    disconnect() {
      if (!usable() || performance.now() - heartbeat > 1200) return false;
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
