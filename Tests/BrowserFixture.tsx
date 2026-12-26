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
  canvas.width = 320;
  canvas.height = 180;
  const ctx = canvas.getContext("2d")!;
  const draw = () => {
    ctx.fillStyle = "#ee1122";
    ctx.fillRect(0,0,160,180);
    ctx.fillStyle = "#2211ee";
    ctx.fillRect(160,0,160,180);
  };
  draw();
  const video = document.querySelector("video")!;
  video.muted = true;
  video.srcObject = canvas.captureStream(15);
  void video.play();
  setInterval(draw, 60);
}
