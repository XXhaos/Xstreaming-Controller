// No screen or window capture. A detached canvas receives one decoded media
// frame, excluding all Electron UI, the desktop and the companion panel.
export function copyVideoFrame(holder: HTMLElement): Promise<string> | undefined {
  const clips = holder.querySelectorAll("video");
  if (clips.length !== 1) return;
  const video = clips[0];
  const stream = video.srcObject;
  if (!video.isConnected || video.readyState < 2 || video.ended || video.error ||
      !(stream instanceof MediaStream) || !stream.active ||
      !stream.getVideoTracks().some(track => track.readyState === "live" && !track.muted)) return;
  const w = video.videoWidth, h = video.videoHeight;
  if (w < 2 || h < 2 || w > 8192 || h > 8192 || w * h > 4096 * 2304) return;
  const canvas = document.createElement("canvas");
  canvas.width = w;
  canvas.height = h;
  try {
    const ctx = canvas.getContext("2d", { alpha: false });
    if (!ctx) return;
    // Freeze now. toBlob snapshots these pixels before returning, then the
    // browser can encode them without holding up the player or the controls.
    ctx.drawImage(video, 0, 0, w, h);
    return new Promise<string>(resolve => {
      canvas.toBlob(blob => {
        if (!blob || blob.type !== "image/png" || blob.size > 39 * 1024 * 1024) { resolve(""); return; }
        const reader = new FileReader();
        reader.onloadend = () => {
          const url = reader.result;
          const prefix = "data:image/png;base64,";
          resolve(typeof url === "string" && url.startsWith(prefix) ? url.slice(prefix.length) : "");
        };
        try { reader.readAsDataURL(blob); } catch { resolve(""); }
      }, "image/png");
    });
  } finally { canvas.width = canvas.height = 0; }
}

type Hook = { memoizedState: unknown; next?: Hook };
type Fiber = {
  return?: Fiber; alternate?: Fiber; child?: Fiber; sibling?: Fiber;
  type?: { name?: string }; memoizedState?: Hook; memoizedProps?: Record<string, unknown>;
};

// Only the direct children of the Stream component owning this exact player.
// The action bar unmounts when the pointer is idle. The same page also supplies
// a guarded close/stopStream/back callback to its permanent failure dialog.
export function exitActions(holder: HTMLElement, player: unknown) {
  const key = Object.keys(holder).find(k => k.startsWith("__reactFiber$"));
  if (!key) return {};
  let node = (holder as unknown as Record<string, Fiber>)[key] as Fiber | undefined;
  let disconnect: (() => void) | undefined;
  let leave: (() => void) | undefined;
  for (let depth = 0; node && depth < 12; depth++, node = node.return) {
    for (const owner of [node, node.alternate]) {
      let hook = owner?.memoizedState;
      for (let i = 0; hook && i < 96 && hook.memoizedState !== player; i++) hook = hook.next;
      if (hook?.memoizedState !== player) continue;
      let item = owner?.child;
      for (let i = 0; item && i < 48; i++, item = item.sibling) {
        const props = item.memoizedProps;
        if (!props) continue;
        if (props.connectState === "connected" && typeof props.onDisconnect === "function" &&
            typeof props.onPressNexus === "function" && typeof props.setDrawerOpen === "function") {
          disconnect ??= props.onDisconnect as () => void;
        }
        if (item.type?.name === "components_FailedModal" && props.show === false &&
            typeof props.content === "string" && typeof props.confirmText === "string" &&
            typeof props.onCancel === "function") leave ??= props.onCancel as () => void;
      }
    }
    if (disconnect || leave) break;
  }
  return { disconnect, leave };
}
