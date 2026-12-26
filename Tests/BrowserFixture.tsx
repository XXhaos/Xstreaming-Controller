// This offline React page has no network, account, Xbox or OS input access.
// A generated video track lets the production bridge extract real pixels.
import { useState } from "react";
import { createRoot } from "react-dom/client";
import { flushSync } from "react-dom";
declare const __REAL_BUTTON__: boolean;

function LocalButton({children}: any) { return <button>{children}</button>; }
const Button = __REAL_BUTTON__ ? require("@heroui/button").Button : LocalButton;
const noop = () => {};
const counters = { starts: 0, prefs: 0, disconnect: 0, fallback: 0, power: 0 };
const state = { A: 0 };
const input = { _state: "connected", queueGamepadState: noop, mergeState: () => state };
const player = {
  _elementHolder: "videoHolder", _webrtcClient: { connectionState: "connected" },
  _config: {input_legacykeyboard: true}, _gamepad_kernal: "Web",
  getChannelProcessor: () => input, getChannel: () => ({readyState:"open"}),
  _inputDriver: { requestStates: () => [] },
  _keyboardDriver: { _mouseKeyboardConfig: { "fixture-key": "A" }, requestState: () => state, onKeyUp: noop, onKeyDown: noop },
};
function Home() {
  return <div><button>Unrelated action</button><div>
    <Button color="primary" fullWidth size="sm" onPress={() => counters.starts++}>Start stream</Button>
    <Button color="default" fullWidth size="sm" onPress={() => counters.prefs++}>Enable auto-connect</Button>
  </div></div>;
}
function ActionBar(_: any) { return <div id="actionBar">Menu</div>; }
function components_FailedModal(_: any) { return null; }
const FailedModal = components_FailedModal;
function MockPlayer({bar}: {bar: boolean}) {
  const [current] = useState(player);
  return <>
    {bar && <ActionBar connectState="connected" onDisconnect={() => counters.disconnect++}
      onDisconnectPowerOff={() => counters.power++} onPressNexus={noop} setDrawerOpen={noop} />}
    <FailedModal show={false} content="" confirmText="Confirm" onCancel={() => counters.fallback++} />
    <div id={current._elementHolder}><video muted autoPlay playsInline /></div>
    <div style={{position:"fixed",inset:0,background:"#00ff00"}}>Opaque toolbar covering the game</div>
  </>;
}
const root = createRoot(document.getElementById("root")!);
const home = !location.pathname.includes("stream");
flushSync(() => root.render(home ? <Home/> : <MockPlayer bar={location.search.includes("bar")} />));
Object.assign(window, { counters });
if (!home) {
  const canvas = document.createElement("canvas");
  const dense = location.search.includes("dense");
  canvas.width = dense ? 1920 : 320;
  canvas.height = dense ? 1080 : 180;
  const ctx = canvas.getContext("2d")!;
  if (dense) {
    // A repeatable high-entropy frame needs many real PNG transport parts.
    const pixels = ctx.createImageData(canvas.width, canvas.height);
    let state = 1337;
    for (let i = 0; i < pixels.data.length; i += 4) {
      state ^= state << 13; state ^= state >>> 17; state ^= state << 5;
      pixels.data[i] = state & 255;
      pixels.data[i + 1] = (state >>> 8) & 255;
      pixels.data[i + 2] = (state >>> 16) & 255;
      pixels.data[i + 3] = 255;
    }
    ctx.putImageData(pixels, 0, 0);
  }
  let marker = -1;
  const draw = () => {
    if (marker >= 0) {
      ctx.fillStyle = ["#ee1122", "#1155ee", "#f0ce12"][marker];
      ctx.fillRect(0, 0, canvas.width, canvas.height);
      return;
    }
    if (dense) {
      ctx.fillStyle = "#ee1122";
      ctx.fillRect(0, 0, 100, 100);
      return;
    }
    ctx.fillStyle = "#ee1122";
    ctx.fillRect(0,0,160,180);
    ctx.fillStyle = "#2211ee";
    ctx.fillRect(160,0,160,180);
  };
  draw();
  const video = document.querySelector("video")!;
  video.muted = true;
  const track = canvas.captureStream(15);
  const drawImage = CanvasRenderingContext2D.prototype.drawImage;
  let drawCount = 0;
  Object.assign(window, { shutter: { draws: 0, delay: 0, started: 0 } });
  CanvasRenderingContext2D.prototype.drawImage = function(this: CanvasRenderingContext2D, ...args: any[]) {
    if (args[0] === video) {
      const shutter = (window as any).shutter;
      shutter.draws = ++drawCount;
      shutter.delay = performance.now() - shutter.started;
    }
    return (drawImage as any).apply(this, args);
  } as typeof drawImage;
  video.srcObject = track;
  Object.assign(window, {
    mark(index: number) { marker = index; draw(); },
    markerReady() {
      const probe = document.createElement("canvas").getContext("2d")!;
      drawImage.call(probe, video, 0, 0, 1, 1);
      const [r, g, b] = probe.getImageData(0, 0, 1, 1).data;
      return [r > 170 && g < 80, b > 170 && r < 80, r > 170 && g > 160][marker];
    },
    gap() {
      // Simulate two unavailable media observations without relying on a
      // particular platform decoder's buffering and timer scheduling.
      let misses = 2;
      Object.defineProperty(video, "readyState", { configurable: true, get() {
        if (misses-- > 0) return 1;
        Reflect.deleteProperty(video, "readyState");
        return video.readyState;
      } });
    },
  });
  void video.play();
  setInterval(draw, 60);
}
