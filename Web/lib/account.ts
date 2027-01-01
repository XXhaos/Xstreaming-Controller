import type xStreamingPlayer from "xstreaming-player";
import { ApexGate, apexKeys, apexTitle, sameApexFrame } from "./apex";
import type { InputFrame } from "xstreaming-player/dist/Channel/Input";
import { axes, buttons, type ButtonName } from "./virtualKeyboard";
import type { connectVirtualKeyboard } from "./playerBridge";

export function consoleID(search: string) {
  if (!search) return;
  const ids = new URLSearchParams(search).getAll("serverid");
  return ids.length === 1 && /^[a-f\d]{12,16}$/i.test(ids[0]) ? ids[0].toUpperCase() : undefined;
}

type Hook = { memoizedState: unknown; next?: Hook };
type Fiber = { return?: Fiber; memoizedState?: Hook; alternate?: Fiber };

// 1.13.0 stores its connection status and session ID immediately after the
// xPlayer state. Read only this holder's own player, never the account store.
export function sessionOnPage(holder: HTMLElement, player: xStreamingPlayer) {
  const key = Object.keys(holder).find(k => k.startsWith("__reactFiber$"));
  if (!key) return;
  let node = (holder as unknown as Record<string, Fiber>)[key] as Fiber | undefined;
  for (let depth = 0; node && depth < 24; depth++, node = node.return) {
    for (const fiber of [node, node.alternate]) {
      let hook = fiber?.memoizedState;
      for (let i = 0; hook && i < 96; i++, hook = hook.next) {
        if (hook.memoizedState !== player || hook.next?.memoizedState !== "connected") continue;
        const id = hook.next.next?.memoizedState;
        if (typeof id === "string" && /^[a-zA-Z0-9_-]{8,128}$/.test(id)) return id;
      }
    }
  }
}

type LocalSession = { id?: string; target?: string; playerState?: string; type?: string };
export type IPC = { XStreaming?: { send: (channel: "streaming", action: "getPlayerState",
  data: { sessionId: string }) => Promise<LocalSession | undefined> } };
type Pad = ReturnType<typeof connectVirtualKeyboard>;
// Mirrors GuideStep. The overlay is never given access to these primitives.
const steps: ButtonName[] = ["Nexus", "RightShoulder", "DPadDown", "DPadUp", "A"];

// Separate action indices for GameStep. The only confirmation is explicit
// Quit on a verified central context menu. Other A actions are undefined.
const gameSteps: ButtonName[] = [
  "Nexus", "Menu", "DPadDown", "DPadUp", "A", "B", "DPadDown", "DPadUp", "B", "B", "B", "Nexus",
];

// Profile actions are scoped to one verified player. A read-only request can
// open Settings and the accounts list but cannot select an account or remove it.
const profileSteps: ButtonName[] = ["Nexus", "RightShoulder", "DPadUp", "DPadDown", "DPadLeft", "DPadRight",
  "A", "A", "A", "DPadLeft", "A", "B"];

export function sameProfileFrame(a?: Uint8ClampedArray, b?: Uint8ClampedArray, action = 0, row = 0) {
  if (!a || !b || a.length !== 320 * 180 * 4 || b.length !== a.length) return false;
  function equal(left: number, top: number, width: number, height: number, ratio: number) {
    let changed = 0;
    const max = width * height * ratio;
    for (let y=top; y<top+height; y++) for (let x=left; x<left+width; x++) {
      const i = (y*320+x)*4;
      if (Math.abs(a![i]-b![i])+Math.abs(a![i+1]-b![i+1])+Math.abs(a![i+2]-b![i+2]) > 100 &&
          ++changed > max) return false;
    }
    return true;
  }
  if (action === 9 || action === 10)
    return equal(20,37,280,16,0.001) && equal(20,116,115,27,0.003) && equal(20,55,280,21,0.004);
  if (action === 8)
    return equal(120,122,80,12,0.0015) && equal(126,56,68,68,0.003) && equal(95,20,130,20,0.003);
  if (action === 7) return equal(165,101,85,33,0.004) && equal(5,43,235,90,0.009);
  if (action === 6 || action === 1 || ((action === 2 || action === 3) && row > 0))
    return equal(15,Math.max(18, Math.min(136,Math.floor(row/4)-12)),86,24,0.012);
  return equal(5,26,300,119,0.015);
}

export function sameMenu(before: Uint8ClampedArray, after: Uint8ClampedArray, row = 0, center = false) {
  if (before.length !== 140 * 240 * 4 || before.length !== after.length) return false;
  // The focus frame moves with the highlighted row. Changes in the rest of
  // the game, the Guide clock or a friend's online status shouldn't mask it.
  const y0 = row ? Math.max(0, Math.floor((row - 62) / 3)) : 32;
  const y1 = row ? Math.min(240, Math.ceil((row + 62) / 3)) : 220;
  let changed = 0;
  // Exclude the live game beyond the edges of the narrower context menu.
  const right = center ? 121 : 132;
  for (let y = y0; y < y1; y++) for (let x = 18; x < right; x++) {
    const i = (y * 140 + x) * 4;
    if (Math.abs(before[i] - after[i]) + Math.abs(before[i+1] - after[i+1]) + Math.abs(before[i+2] - after[i+2]) > 105) changed++;
  }
  return changed < (y1 - y0) * (right - 18) * (row ? 0.012 : 0.05);
}

function sample(video: HTMLVideoElement, encode: boolean, frame?: VideoFrame, game = false, profiles = false) {
  if (video.videoWidth < 640 || video.videoHeight < 360 || !Number.isFinite(video.currentTime)) return;
  const canvas = document.createElement("canvas");
  canvas.width = 1280; canvas.height = 720;
  try {
    const ctx = canvas.getContext("2d", { alpha: false, willReadFrequently: true });
    if (!ctx) return;
    ctx.drawImage(frame ?? video, 0, 0, 1280, 720);
    const data = encode ? canvas.toDataURL("image/jpeg", 0.92) : "";
    if (encode && (!data.startsWith("data:image/jpeg;base64,") || data.length > 1700000)) return;
    let proof: Uint8ClampedArray | undefined;
    if (profiles) {
      const small = document.createElement("canvas");
      small.width = 320; small.height = 180;
      const g = small.getContext("2d", { alpha:false, willReadFrequently:true });
      if (!g) return;
      g.drawImage(canvas,0,0,320,180);
      proof = g.getImageData(0,0,320,180).data;
      small.width = small.height = 0;
    }
    ctx.drawImage(canvas, 0, 0, 420, 720, 0, 0, 140, 240);
    const pixels = ctx.getImageData(0, 0, 140, 240).data;
    let center: Uint8ClampedArray | undefined;
    if (game) {
      ctx.drawImage(canvas, 430, 0, 420, 720, 0, 0, 140, 240);
      center = ctx.getImageData(0, 0, 140, 240).data;
    }
    return { data: data.slice(23), pixels, center, proof, time: video.currentTime };
  } finally { canvas.width = canvas.height = 0; }
}

export function accountActions(holder: HTMLElement, player: xStreamingPlayer, pad: Pad, eligible: () => boolean) {
  const id = consoleID(location.search);
  const pc = player._webrtcClient;
  let pending = 0, active = 0, until = 0, tapping = false;
  let gameMode = false, inOptions = false, guideSent = false, postGuide = false, sawMenu = false;
  let closedInitialTab = false, movedInGuide = false, recoveredGuide = false;
  let lastCenter: Uint8ClampedArray | undefined;
  let profiles: {write: boolean; armed: boolean; remaining: number; prompt: number; settings: boolean; reviewGuide: boolean} | undefined;
  let proof: Uint8ClampedArray | undefined;
  const currentTitle = () => {
    const t = (window as Window & { _xboxTitleId?: unknown })._xboxTitleId;
    return typeof t === "number" && Number.isSafeInteger(t) && t >= 0 ? t : undefined;
  };
  let initialTitle: number | undefined;
  let apex: ApexGate | undefined;
  let opening: { n: number; session?: string; game: boolean; mode: number } | undefined;
  let retired = 0;
  let stamp = 0, lastTime = -1, taps = 0, selections = 0;
  let last: Uint8ClampedArray | undefined;
  let video: HTMLVideoElement | undefined;
  let source: MediaProvider | null = null;
  let sessionId: string | undefined;
  let lastFrame = -1, decoded = -1;
  let lastTimestamp: number | undefined;
  let callback: number | undefined;
  let finishTap: (() => void) | undefined;
  let releaseAt = 0;
  const neutral = (state?: InputFrame) => !state ||
    (buttons.every(b => !state[b]) && axes.every(a => Math.abs(state[a] || 0) < 0.18));
  function idle() {
    try {
      const native = (window as Window & { gpState?: InputFrame }).gpState;
      return neutral(player._keyboardDriver.requestState()) &&
        (player._gamepad_kernal === "Native" ? neutral(native) : player._inputDriver.requestStates().every(neutral));
    } catch { return false; }
  }
  function cancel() {
    retired = Math.max(retired, opening?.n ?? 0, pending, active);
    opening = undefined;
    if (video && callback !== undefined) video.cancelVideoFrameCallback(callback);
    callback = undefined; decoded = lastFrame = -1;
    lastTimestamp = undefined;
    pending = active = until = taps = selections = 0;
    gameMode = inOptions = guideSent = postGuide = sawMenu = false;
    closedInitialTab = movedInGuide = recoveredGuide = false;
    lastCenter = initialTitle = undefined;
    profiles = proof = undefined;
    apex = undefined;
    last = video = sessionId = undefined; source = null; lastTime = -1;
    if (tapping) { tapping = false; pad.release(); }
    finishTap?.();
  }
  function watchFrame(element: HTMLVideoElement, n: number) {
    if (typeof element.requestVideoFrameCallback !== "function") return;
    callback = element.requestVideoFrameCallback((_, metadata) => {
      if (element !== video || active !== n) return;
      decoded = metadata.presentedFrames;
      watchFrame(element, n);
    });
  }
  function current() {
    const title = currentTitle();
    const titleMatches = initialTitle === title ||
      (apex?.switched && title === apexTitle && (!initialTitle || initialTitle === apexTitle));
    return (!gameMode || selections > 0 || titleMatches) &&
      !!id && consoleID(location.search) === id && pc === player._webrtcClient && eligible() &&
      performance.now() < until && pad.mappingCurrent() && !!video && video.isConnected && video.srcObject === source &&
      source instanceof MediaStream && source.active && source.getVideoTracks().some(t => t.readyState === "live" && !t.muted) &&
      video.readyState >= 2 && !video.paused && !video.ended && !video.error && (tapping || idle());
  }
  // getPlayerState only looks up the original application's in-memory
  // StreamManager session. No independent login or remote HTTP is involved.
  async function verified() {
    if (!sessionId || sessionOnPage(holder, player) !== sessionId) return false;
    const state = await (window as Window & IPC).XStreaming?.send("streaming", "getPlayerState", { sessionId });
    return state?.type === "home" && state.playerState === "started" && state.id === sessionId &&
      typeof state.target === "string" && state.target.toUpperCase() === id;
  }
  function valid(n: number) {
    if (!active || active !== n) return false;
    if (!current()) { cancel(); return false; }
    return true;
  }
  async function validate(n: number) {
    if (!valid(n)) return false;
    try { if (await verified() && valid(n)) return true; } catch { /* lost session */ }
    if (n === active) cancel();
    return false;
  }
  // Input can become ready before the first frame or the in-memory
  // StreamManager record. Only these startup conditions may request a
  // read-only retry. Retire the request ID on cancellation, including
  // during the interval between two probes.
  const stillOpening = () => !!id && consoleID(location.search) === id &&
    pc === player._webrtcClient && eligible() && pad.mappingCurrent() && idle();
  async function begin(n: number, game: boolean, mode = 0): Promise<boolean | "wait"> {
    if (!id || !pc || !Number.isSafeInteger(n) || n <= retired || active || pending ||
        (opening && (opening.n !== n || opening.game !== game || opening.mode !== mode))) return false;
    const attempt = opening ??= {n,game,mode};
    const reject = () => { if (opening === attempt) cancel(); return false; };
    if (!stillOpening()) return reject();
    const session = sessionOnPage(holder, player);
    if (attempt.session && attempt.session !== session) return reject();
    if (session) attempt.session = session;
    const list = holder.querySelectorAll("video");
    if (list.length > 1) return reject();
    const element = list[0];
    if (element && (!element.isConnected || element.ended || element.error)) return reject();
    if (!element?.srcObject || !session) return "wait";
    const media = element.srcObject;
    if (!(media instanceof MediaStream)) return reject();
    const tracks = media.getVideoTracks();
    if (tracks.length > 1 || tracks.some(t => t.readyState === "ended")) return reject();
    if (!media.active || !tracks.length || tracks[0].muted || tracks[0].readyState !== "live" ||
        element.readyState < 2 || element.paused || element.videoWidth < 640 || element.videoHeight < 360 ||
        !Number.isFinite(element.currentTime)) return "wait";
    pending = n;
    let timeout: ReturnType<typeof setTimeout> | undefined;
    try {
      // Keep each IPC read below the native pipe deadline. Late answers
      // are discarded and cannot activate the next request.
      const request = (window as Window & IPC).XStreaming?.send("streaming", "getPlayerState", { sessionId:session });
      if (!request) return reject();
      const state = await Promise.race([
        request.catch(() => undefined),
        new Promise<undefined>(resolve => { timeout = setTimeout(() => resolve(undefined), 1200); }),
      ]);
      if (opening !== attempt || pending !== n || !stillOpening() ||
          sessionOnPage(holder, player) !== session || !element.isConnected ||
          element.srcObject !== media || element.ended || element.error) return reject();
      if (!state) return "wait";
      if ((state.type != null && state.type !== "home") || (state.id != null && state.id !== session) ||
          (state.target != null && (typeof state.target !== "string" || state.target.toUpperCase() !== id)) ||
          (state.playerState && !["pending","queued","started"].includes(state.playerState))) return reject();
      if (state.playerState !== "started" || state.type !== "home" || !state.target || state.id !== session) return "wait";
      video = element; source = media; sessionId = session;
      gameMode = game;
      if (mode === 1 || mode === 2) profiles = {write:mode === 2,armed:false,remaining:0,prompt:0,settings:false,reviewGuide:false};
      if (game) {
        initialTitle = currentTitle();
        if (mode === 3 && initialTitle && initialTitle !== apexTitle) return reject();
        apex = new ApexGate(mode === 3);
      }
      until = performance.now() + 85000;
      if (!current()) return reject();
      opening = undefined; active = n;
      watchFrame(element, n);
      return true;
    } catch { return reject(); }
    finally {
      if (timeout !== undefined) clearTimeout(timeout);
      if (pending === n) pending = 0;
    }
  }
  function frame(n: number) {
    if (!valid(n) || !video || tapping || video.currentTime <= lastTime) return null;
    const presented = callback !== undefined && decoded > lastFrame;
    // When the macOS window is covered, Chromium may stop compositor
    // callbacks even though the stream is decoding. Compare timestamps on
    // the actual image being sampled, never count a ticking clock alone.
    let imageFrame: VideoFrame | undefined;
    if (typeof VideoFrame === "function") {
      try { imageFrame = new VideoFrame(video); } catch { /* require presentation evidence below */ }
    }
    try {
      // Some WebKit MediaStreams expose a constant zero timestamp. For
      // those, require a fresh presentation callback for each observation.
      const timestamp = imageFrame && imageFrame.timestamp > 0 && Number.isFinite(imageFrame.timestamp)
        ? imageFrame.timestamp : undefined;
      if (timestamp !== undefined) {
        if (lastTimestamp === undefined && !presented) { lastTimestamp = timestamp; return null; }
        if (lastTimestamp !== undefined && timestamp <= lastTimestamp) return null;
      } else if (!presented) {
        return null;
      }
      const image = sample(video, true, imageFrame, gameMode, !!profiles || !!apex);
      if (!image || image.time <= lastTime) return null;
      // Preparation is bounded separately. Only the first decoded frame
      // starts the navigation budget. Later reads do not extend it.
      if (lastTime < 0) until = performance.now() + (profiles ? 420000 : gameMode ? 165000 : 85000);
      proof = image.proof;
      last = image.pixels; lastCenter = image.center; lastTime = image.time; lastFrame = decoded; lastTimestamp = timestamp;
      stamp = performance.now();
      return image.data;
    } finally { imageFrame?.close(); }
  }
  async function step(n: number, index: number, row: number, game: boolean, profile = false, special = false) {
    if (profile !== !!profiles) return false;
    const keys = special ? apexKeys : profile ? profileSteps : game ? gameSteps : steps;
    if (!valid(n) || gameMode !== game || !video || tapping || !Number.isInteger(index) || index < 0 ||
        index >= keys.length || !pad.keys[keys[index]] || !last || taps >= (profile ? 500 : game ? 96 : 56) || !Number.isInteger(row)) return false;
    const select = keys[index] === "A";
    const closeInitialOptions = game && index === (special ? 20 : 9);
    const closeInitialTab = game && index === (special ? 21 : 10);
    const recoverGuide = game && !special && index === 11;
    if ((closeInitialOptions || closeInitialTab) &&
        (taps !== 0 || selections || sawMenu || inOptions || keys[index] !== "B" ||
         row < (closeInitialOptions ? 130 : 85) || row > (closeInitialOptions ? 625 : 660))) return false;
    const center = game && !special && index >= 4 && index <= 7;
    const next = special ? apex?.next(index, row, inOptions, currentTitle()) : undefined;
    if (special) {
      if (!next || !apex || selections || (index === 14 && !sawMenu)) return false;
    } else if (profiles) {
      if (row < 0 || row > 660 || (index === 0 && (row !== 0 || (taps !== 0 && !profiles.reviewGuide)))) return false;
      if (index === 6 && (profiles.settings || row < 290 || row > 520)) return false;
      if (index === 7 && row !== 467) return false;
      if (index >= 8 && index <= 10) {
        if (!profiles.armed || profiles.remaining < 1 || profiles.prompt !== index-8 ||
            row !== (index === 8 ? 510 : 518)) return false;
      } else if (profiles.prompt && index !== 11) return false;
    } else if (game) {
      if (!apex?.canInspectGame || (select && (initialTitle === apexTitle || currentTitle() === apexTitle) && apex.phase !== "verified")) return false;
      if (index === 0) {
        const firstGuide = !guideSent && (taps === 0 || (closedInitialTab && taps === 1));
        if (row !== 0 || (selections ? postGuide : !firstGuide)) return false;
      } else if (recoverGuide) {
        if (row !== 0 || !movedInGuide || recoveredGuide || sawMenu || selections ||
            apex.phase !== "exit" || currentTitle() !== apexTitle) return false;
      } else if (row < 85 || row > 660) return false;
      if ((!sawMenu && index === 8) || center !== inOptions || (select && (selections !== 0 || row < 130 || row > 625))) return false;
    } else if ((index === 0 && taps !== 0) || (select ? row < 85 || row > 680 || selections >= 2 : row !== 0)) return false;
    try {
      if (!await verified() || !valid(n) || !last || !video) return false;
      const check = sample(video, false, undefined, game, profile || special);
      if (!check || check.time < lastTime) return false;
      // Only this pre-press branch may ask the host for another observation.
      // A failed/unknown reply after pad.apply is never retried.
      let same: boolean;
      if (center || closeInitialOptions) {
        same = !!lastCenter && !!check.center && sameMenu(lastCenter, check.center, row, true) &&
          sameMenu(lastCenter, check.center, 0, true);
      } else if (closeInitialTab) {
        same = sameMenu(last, check.pixels, row) && sameMenu(last, check.pixels, 120);
      } else if (special) {
        same = sameApexFrame(proof, check.proof, index, row);
      } else if (profile) {
        same = sameProfileFrame(proof, check.proof, index, row);
      } else {
        same = sameMenu(last, check.pixels, row);
      }
      // A post-removal Guide is allowed once and only on an unchanged frame.
      if (performance.now() - stamp > 1350 || ((index !== 0 || (profile && taps > 0)) && !same)) {
        last = undefined;
        return "refresh";
      }
      last = undefined;
      tapping = true; taps++;
      if (closeInitialTab) closedInitialTab = true;
      if (profiles) {
        if (index === 0 || index === 6 || index === 7 || index === 8) profiles.reviewGuide = false;
        if (index === 6) profiles.settings = true;
        if (index === 8 || index === 9) profiles.prompt++;
        if (index === 10) {
          profiles.prompt = 0;
          profiles.remaining--;
          // The console can dismiss Settings on removal. Reopening it
          // never replenishes the original, bounded confirmation count.
          profiles.reviewGuide = true;
          profiles.settings = false;
        }
        if (index === 11) profiles.prompt = 0;
      }
      if (special && apex && next) {
        apex.phase = next;
        if (index === 14) inOptions = false;
        if (index === 19) { inOptions = false; guideSent = true; }
      } else if (game) {
        movedInGuide = index === 2 || index === 3;
        if (recoverGuide) recoveredGuide = guideSent = true;
        if (index === 0) { if (selections) postGuide = true; else guideSent = true; }
        if (index === 1) inOptions = sawMenu = true;
        if (index === 5 || select) inOptions = false;
      }
      if (select && !special) selections++;
      if (!pad.apply({[keys[index]]: 1})) return false;
      // The native status heartbeat also completes the tap if Chromium
      // coalesces this short timer while the window is behind another app.
      releaseAt = performance.now() + 85;
      await new Promise<void>(resolve => {
        const timer = setTimeout(done, 85);
        function done() {
          if (finishTap !== done) return;
          finishTap = undefined;
          clearTimeout(timer);
          resolve();
        }
        finishTap = done;
      });
      return valid(n);
    } catch { return false; }
    finally { if (active === n && tapping) { tapping = false; pad.release(); } }
  }
  return { begin: (n: number) => begin(n, false), beginGameQuit: (n: number) => begin(n, true),
    beginApex: (n: number) => begin(n,true,3),
    apexStep: (n: number, i: number, y: number) => step(n,i,y,true,false,true),
    get activeGame() {
      const title = currentTitle();
      return title === apexTitle ? "apex" : title ? "other" : "none";
    },
    beginProfiles: async (n: number, mode: number) =>
      (mode === 1 || mode === 2) && await begin(n,false,mode) === true ? id : undefined,
    armProfiles: async (n: number, count: number) => {
      if (!Number.isInteger(count) || count < 1 || count > 40 || !await validate(n) ||
          !profiles?.write || profiles.armed || !last) return false;
      profiles.armed = true; profiles.remaining = count;
      last = proof = undefined;
      return true;
    },
    profileStep: (n: number, i: number, y: number) => step(n,i,y,false,true),
    valid: validate, frame,
    step: (n: number, i: number, y: number) => step(n, i, y, false),
    gameStep: (n: number, i: number, y: number) => step(n, i, y, true),
    cancel, get isConsole() { return !!id && consoleID(location.search) === id; },
    get tapping() { return tapping; },
    check: () => {
      if ((active && !current()) || (opening && !stillOpening())) cancel();
      else if (tapping && performance.now() >= releaseAt) finishTap?.();
    },
    end: (n: number) => { if (n === active || n === pending || n === opening?.n) cancel(); } };
}
