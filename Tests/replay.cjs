// Offline acceptance test for the actual minified release file. No Electron,
// live account, socket, system keyboard event, physical controller or Xbox.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const Keyboard = require("xstreaming-player/dist/Driver/Keyboard").default;
const Gamepad = require("xstreaming-player/dist/Driver/Gamepad").default;
const Input = require("xstreaming-player/dist/Channel/Input").default;
const Packet = require("xstreaming-player/dist/Channel/Input/Packet").default;
const js = fs.readFileSync(process.argv[2], "utf8");
const frames = JSON.parse(fs.readFileSync(process.argv[3], "utf8"));
assert.ok(frames.length >= 55, "Expected a real WebKit mouse sample file");
assert.ok(frames.at(-1) && !Object.keys(frames.at(-1)).length);
const names = ["A","B","X","Y","View","Nexus","Menu","LeftThumb","RightThumb",
  "DPadUp","DPadRight","DPadDown","DPadLeft","LeftShoulder","RightShoulder","LeftTrigger","RightTrigger"];
for (const side of ["Left","Right"]) for (const dir of ["X","Y"]) for (const sign of ["Plus","Minus"]) {
  names.push(side+"Thumb"+dir+"Axis"+sign);
}
const config = Object.fromEntries(names.map((name,i)=>["test-key-"+i,name]));
Object.defineProperty(globalThis,"navigator",{configurable:true,value:{getGamepads:()=>[]}});
const log = console.log;
console.log = () => {};
const keyboard = new Keyboard(config);
console.log = log;
for (const kernel of ["Web","Native"]) for (const cloud of [false,true]) {
  const gamepad = new Gamepad();
  const player = {
    _elementHolder:"videoHolder", _webrtcClient:{connectionState:"connected"},
    _config:{input_legacykeyboard:true,input_coop:false},_gamepad_index:-1,
    _gamepad_kernal:kernel, _inputDriver:gamepad,_keyboardDriver:keyboard,_polling_rate:250,
    getChannelProcessor: name=>name==="input"?input:null,
    getChannel: name=>name==="input"?{readyState:"open"}:null,
  };
  const input = new Input("input",player);
  input.setState("connected");
  gamepad.setApplication(player);
  const listeners = new Map();
  const events = {addEventListener:(k,v)=>listeners.set(k,v),removeEventListener:k=>listeners.delete(k),
    dispatchEvent:()=>assert.fail("Unexpected DOM event")};
  const videoHolder = {isConnected:true,["__reactFiber$test"]:{return:{memoizedState:{memoizedState:player}}}};
  const window = {...events,innerWidth:1280,innerHeight:720,screenX:40,screenY:60,outerHeight:748};
  window.top=window;
  const document={...events, getElementById:name=>name==="videoHolder"?videoHolder:null,
    querySelector:()=>null, hasFocus:()=>true, hidden:false,activeElement:null,pointerLockElement:null};
  const location=new URL("app://./zh/stream/?serverid="+(cloud?"xcloud_mock":"offline"));
  const context=vm.createContext({window,document,location,URLSearchParams,performance,setInterval,clearInterval,setTimeout});
  const bridge=vm.runInContext(js,context,{timeout:1000});
  assert.ok(bridge && !bridge.diagnose);
  assert.equal(bridge.status(false).ready,true);
  assert.equal(Object.keys(bridge.status().keys).length,25);
  let count=0,diagonals=0,clicks=0,left=false,right=false,prevA=0;
  try {
    for (const desired of frames) {
      assert.equal(bridge.apply(desired),true);
      const state=keyboard.requestState();
      for (const name of names.filter(k=>!k.includes("Axis"))) assert.equal(state[name],desired[name]||0,name);
      for (const side of ["Left","Right"]) for (const axis of ["X","Y"]) {
        const key=side+"Thumb"+axis+"Axis";
        assert.equal(state[key],(desired[key+"Minus"]||0)-(desired[key+"Plus"]||0),key);
      }
      if(state.A&&!prevA)clicks++;
      prevA=state.A;
      if(state.DPadRight&&state.DPadUp)diagonals++;
      if(Math.abs(state.LeftThumbXAxis)>0.25&&Math.abs(state.LeftThumbXAxis)<0.9)left=true;
      if(Math.abs(state.RightThumbXAxis)>0.25&&Math.abs(state.RightThumbXAxis)<0.9)right=true;
      const batch=input.getGamepadQueue();
      if(batch.length) {
        const packet=new Packet(++count);
        packet.setData([],batch,[],[],[]);
        const view=packet.toBuffer();
        assert.equal(view.getUint16(0,true),2);
        assert.equal(view.getUint8(15),0);
        assert.equal(view.getInt16(18,true),Math.trunc(state.LeftThumbXAxis*32767)||0);
        assert.equal(view.getInt16(22,true),Math.trunc(state.RightThumbXAxis*32767)||0);
      }
    }
    assert.ok(count>50&&diagonals>0&&clicks>=2&&left&&right);
    assert.deepEqual([input.getKeyboardQueueLength(),input.getMouseQueueLength(),input.getPointerQueueLength()],[0,0,0]);
    bridge.apply({B:1});assert.equal(keyboard.requestState().B,1);
    bridge.status(false);assert.equal(keyboard.requestState().B,0,"Neutral heartbeat heals a lost up edge");
    bridge.apply({X:1});listeners.get("blur")();assert.equal(keyboard.requestState().X,0);
    assert.equal(gamepad._isVirtualButtonPressing,false);
  } finally {bridge.dispose()}
  assert.equal(listeners.size,0);
  console.log("PASS offline "+kernel+" / "+(cloud?"cloud-shaped route":"console-shaped route")+
    " / "+count+" gamepad packets / 0 keyboard, mouse and pointer frames");
}
