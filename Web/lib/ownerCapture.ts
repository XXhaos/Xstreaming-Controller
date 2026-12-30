import type xStreamingPlayer from "xstreaming-player";
import { consoleID, sessionOnPage, type IPC } from "./account";

// Only a paired screenshot request uses this read-only path. It must never
// start the account navigator, inject input, inspect the desktop or take focus.
export function ownerCaptureGuard(holder: HTMLElement, player: xStreamingPlayer, clear: () => boolean) {
  const parameters = new URLSearchParams(location.search).getAll("serverid");
  const id = parameters.length === 1 ? parameters[0] : undefined;
  const home = consoleID(location.search);
  const cloud = id?.match(/^xcloud_([A-Za-z0-9.-]{1,128})$/)?.[1];
  const connection = player._webrtcClient;
  const same = () => {
    const ids = new URLSearchParams(location.search).getAll("serverid");
    return !!(home || cloud) && ids.length === 1 && ids[0] === id && !!connection &&
      connection === player._webrtcClient && clear();
  };
  let pinned: string | undefined;
  return async (): Promise<"wait" | false | (() => boolean)> => {
    if (!same()) return false;
    const sessionId = sessionOnPage(holder, player);
    if (pinned && pinned !== sessionId) return false;
    if (!sessionId) return "wait";
    pinned = sessionId;
    const list = holder.querySelectorAll("video");
    if (list.length > 1) return false;
    const video = list[0];
    if (!video || !video.srcObject) return "wait";
    const source = video.srcObject;
    if (!(source instanceof MediaStream) || video.ended || video.error) return false;
    const tracks = source.getVideoTracks();
    if (tracks.length > 1 || tracks[0]?.readyState === "ended") return false;
    const current = () => same() && sessionOnPage(holder, player) === sessionId &&
      holder.querySelectorAll("video").length === 1 && holder.querySelector("video") === video &&
      video.isConnected && !video.error && !video.ended && !video.paused && video.readyState >= 2 &&
      video.videoWidth >= 2 && video.videoHeight >= 2 && video.srcObject === source && source.active &&
      source.getVideoTracks().length === 1 && source.getVideoTracks()[0] === tracks[0] &&
      tracks[0]?.readyState === "live" && !tracks[0].muted;
    if (!current()) return "wait";
    let timeout: ReturnType<typeof setTimeout> | undefined;
    try {
      const read = (window as Window & IPC).XStreaming?.send("streaming", "getPlayerState", { sessionId });
      if (!read) return false;
      const state = await Promise.race([read,
        new Promise<undefined>(resolve => { timeout = setTimeout(() => resolve(undefined), 1000); })]);
      if (!current()) return false;
      if (!state) return "wait";
      if (state.id !== sessionId || typeof state.target !== "string" ||
          (home ? state.type !== "home" || state.target.toUpperCase() !== home
                : state.type !== "cloud" || state.target !== cloud)) return false;
      if (state.playerState === "queued" || state.playerState === "pending") return "wait";
      return state.playerState === "started" ? current : false;
    } catch { return false; }
    finally { if (timeout !== undefined) clearTimeout(timeout); }
  };
}
