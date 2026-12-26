import type xStreamingPlayer from "xstreaming-player";
import type { InputFrame } from "xstreaming-player/dist/Channel/Input";
import type { Pressures } from "./lib/virtualKeyboard";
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
// The helper can send only validated action strengths or request a release.
export function openStream() {
  if (!isStream()) return null;
  const holder = document.getElementById("videoHolder");
  if (!holder) return null;
  const player = livePlayer(holder);
  if (!player) return null;
  const channel = player.getChannelProcessor("input");
  let closed = false;
  let heartbeat = performance.now();
  const attached = () => {
    try {
      return !closed && isStream() && holder.isConnected &&
        player._webrtcClient?.connectionState === "connected" &&
        player.getChannelProcessor("input") === channel && channel._state === "connected" &&
        player.getChannel("input")?.readyState === "open";
    } catch { return false; }
  };
  const eligible = () => attached() && document.hasFocus() && !document.hidden &&
    player._config?.input_legacykeyboard === true && !document.pointerLockElement &&
    !document.querySelector('[role="dialog"], [data-stream-menu], .loading') &&
    !document.activeElement?.closest('input, textarea, select, [role="textbox"], [contenteditable]:not([contenteditable="false"])');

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
  }, 120);
  return {
    status(holding = true) {
      if (!attached() || !pad.mappingCurrent() || performance.now() - heartbeat > 1200) { dispose(); return null; }
      heartbeat = performance.now();
      const ready = eligible();
      // The host repeats neutral state on every idle heartbeat. This covers
      // a lost release even if later status requests still get through.
      if (!ready || !holding) release();
      return {
        ready, keys: pad.keys, native: player._gamepad_kernal === "Native",
        locked: !!document.pointerLockElement, x: window.screenX,
        y: window.screenY + Math.max(0, window.outerHeight - window.innerHeight),
        width: window.innerWidth, height: window.innerHeight,
      };
    },
    apply(data: Pressures) {
      if (performance.now() - heartbeat > 1200) { dispose(); return false; }
      return pad.apply(data);
    },
    release, dispose,
  };
}
