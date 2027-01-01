import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import Keyboard from "xstreaming-player/dist/Driver/Keyboard";
import Gamepad from "xstreaming-player/dist/Driver/Gamepad";
import Input from "xstreaming-player/dist/Channel/Input";
import Packet from "xstreaming-player/dist/Channel/Input/Packet";
import { actions, axes, keysByAction, VirtualKeyboard, stickPressures } from "../Web/lib/virtualKeyboard";
import { connectVirtualKeyboard } from "../Web/lib/playerBridge";
import { GamepadContacts } from "../Web/lib/gamepadContacts";
import { dpadDirections, normalizedStick, layoutFor, gamepadDefaults, normalizePreferences, groups, groupSizes } from "../Web/lib/gamepadLayout";
import { openStream } from "../Web/stream";
import { startForSignIn } from "../Web/signInStart";

// Test fixtures only. The shipped bridge has no default keyboard keys.
const defaults = {
  ArrowLeft:"DPadLeft", ArrowRight:"DPadRight", ArrowUp:"DPadUp", ArrowDown:"DPadDown",
  Enter:"A", k:"A", Backspace:"B", l:"B", j:"X", i:"Y", 1:"LeftTrigger", 2:"LeftShoulder",
  3:"RightShoulder", 4:"RightTrigger", 5:"LeftThumb", 6:"RightThumb", a:"LeftThumbXAxisPlus",
  d:"LeftThumbXAxisMinus", w:"LeftThumbYAxisPlus", s:"LeftThumbYAxisMinus", f:"RightThumbXAxisPlus",
  h:"RightThumbXAxisMinus", t:"RightThumbYAxisPlus", g:"RightThumbYAxisMinus", n:"Nexus", v:"View", m:"Menu",
};
const custom = () => Object.fromEntries(actions.map((a,i) => ["virtual-fixture-" + i, a]));
const zero = { x: 0, y: 0 };
let devices = [];
Object.defineProperty(globalThis, "navigator", { configurable:true, value:{getGamepads:() => devices} });
const frameActive = frame => Object.entries(frame).filter(([k,v]) => k !== "GamepadIndex" && !!v).map(([k]) => k);
function fixture(mapping=custom(), kernel="Web", coop=false) {
  const previous = console.log;
  let keyboard;
  try { console.log = () => {}; keyboard = new Keyboard(mapping); }
  finally { console.log = previous; }
  devices = [];
  const driver = new Gamepad();
  const sent = [];
  const transport = {readyState:"open", send: data => sent.push(data)};
  let native;
  let eligible = true;
  const player = {
    _elementHolder:"videoHolder", _webrtcClient:{connectionState:"connected"},
    _config:{input_legacykeyboard:true, input_coop:coop}, _gamepad_index:-1,
    _gamepad_kernal:kernel, _gamepad_deadzone:0, _edge_compensation:0, _gamepad_mix:false,
    _keyboardDriver:keyboard, _inputDriver:driver, _force_trigger_rumble:"", _polling_rate:250,
    getChannel: name => name==="input" ? transport : undefined,
    getChannelProcessor: name => name==="input" ? input : undefined,
  };
  const input = new Input("input", player);
  input.setState("connected");
  driver.setApplication(player);
  const bridge = connectVirtualKeyboard(player,{eligible:()=>eligible,nativeState:()=>native});
  return {player, keyboard, input, driver, bridge, sent, transport,
    setEligible:v=>{eligible=v}, setNative:v=>{native=v},
    state:()=>({...keyboard.requestState()}),
    drain:()=>input.getGamepadQueue(500),
    verifyClean() {
      assert.deepEqual(frameActive(keyboard.requestState()),[]);
      assert.equal(input.getKeyboardQueueLength(),0);
      assert.equal(input.getMouseQueueLength(),0);
      assert.equal(input.getPointerQueueLength(),0);
      assert.equal(input._isVirtualButtonPressing,false);
      assert.equal(driver._isVirtualButtonPressing,false);
    }
  };
}
function physicalPad(pressed=[],axes=[0,0,0,0]) {
  return {id:"Mock standard USB pad",connected:true,axes,
    buttons:Array.from({length:17},(_,i)=>({value:pressed.includes(i)?1:0}))};
}
function packet(frames) {
  const packet = new Packet(37);
  packet.setData([],frames.slice(),[],[],[]);
  const view = packet.toBuffer();
  assert.equal(view.getUint16(0,true),2,"Only a Gamepad report must be sent");
  assert.equal(view.getUint32(2,true),37);
  assert.equal(view.getUint8(14),frames.length);
  assert.equal(view.byteLength,15+23*frames.length);
  return view;
}
test("Default aliases and a fully remapped keyboard work through the real driver",()=>{
  for (const mapping of [defaults,custom()]) {
    const f=fixture(mapping);
    const calls=[];
    for(const method of ["onKeyDown","onKeyUp"]) {
      const orig=f.keyboard[method].bind(f.keyboard);
      f.keyboard[method]=e=>{calls.push([method,e.key]);orig(e)};
    }
    assert.equal(Object.keys(f.bridge.keys).length,25);
    for (const action of actions) {
      const key=Object.entries(mapping).filter(([,a])=>a===action).at(-1)[0];
      f.bridge.apply({[action]:1});
      const target=action.replace(/(Plus|Minus)$/,"");
      assert.deepEqual(frameActive(f.state()),[target]);
      assert.equal(f.state()[target],action.endsWith("Plus")?-1:1);
      f.bridge.release();
      assert.deepEqual(calls.splice(0),[["onKeyDown",key],["onKeyUp",key]]);
      f.verifyClean();
    }
    f.bridge.dispose();
  }
});
test("Unbound controls, unknown actions, invalid values and special names do not fall back to defaults",()=>{
  const f=fixture({ü:"B",q:"unknown", "":"A", ["a".repeat(100)]:"wrong"});
  assert.deepEqual(f.bridge.keys,{B:"ü"});
  for(const p of [{A:1},{B:NaN},{Z:1},{B:0},{B:Infinity},{B:-1},{constructor:1}])f.bridge.apply(p);
  assert.deepEqual(f.drain(),[]);
  f.verifyClean();
  assert.deepEqual(keysByAction({["z".repeat(65)]:"A","\n":"B",q:"Nexus"}),{Nexus:"q"});
});
test("Remapping a held key cannot release a different physical button",()=>{
  const mapping={x:"A",y:"B"};
  const f=fixture(mapping);
  f.keyboard.onKeyDown({key:"y"});
  f.bridge.apply({A:1});
  mapping.x="B"; mapping.z="A";
  assert.equal(f.bridge.mappingCurrent(),false);
  assert.equal(f.bridge.apply({A:1}),false);
  assert.deepEqual(frameActive(f.state()),["B"]);
  f.keyboard.onKeyUp({key:"y"});
  f.verifyClean();
  const next=fixture(mapping);
  assert.equal(next.bridge.keys.A,"z");
  next.bridge.apply({A:1});assert.equal(next.state().A,1);next.bridge.dispose();next.verifyClean();
});
test("All 15 digital bits and both trigger pressures reach the published player's serializer",()=>{
  const f=fixture();
  const mask={Nexus:2,Menu:4,View:8,A:16,B:32,X:64,Y:128,DPadUp:256,DPadDown:512,
    DPadLeft:1024,DPadRight:2048,LeftShoulder:4096,RightShoulder:8192,LeftThumb:16384,RightThumb:32768};
  for(const [name,value] of Object.entries(mask)){
    f.bridge.apply({[name]:1});f.bridge.release();
    const p=packet(f.drain());
    assert.equal(p.getUint8(15),0);
    assert.equal(p.getUint16(16,true),value,name);
    assert.equal(p.getUint16(39,true),0);
  }
  f.bridge.apply({LeftTrigger:1,RightTrigger:1});f.bridge.release();
  const p=packet(f.drain());
  for(const off of [26,28]){assert.equal(p.getUint16(off,true),65535);assert.equal(p.getUint16(off+23,true),0)}
  f.verifyClean();
});
test("Both analog sticks retain fractional magnitude, invert Y on the wire and recenter",()=>{
  const f=fixture();
  const v={...stickPressures("Left",-0.34,0.65),...stickPressures("Right",0.29,-0.77)};
  f.bridge.apply(v);
  for(const [i,n] of [-0.34,0.65,0.29,-0.77].entries())assert.equal(f.state()[axes[i]],n);
  f.bridge.apply({...stickPressures("Left",0.71,0),...stickPressures("Right",-0.13,0.72)});
  assert.equal(f.state().LeftThumbXAxis,0.71);assert.equal(f.state().LeftThumbYAxis,0);
  f.bridge.release();
  const p=packet(f.drain());
  for (const [i,n] of [-0.34,-0.65,0.29,0.77].entries()) {
    assert.equal(p.getInt16(18+i*2,true),Math.trunc(32767*n));
    assert.equal(p.getInt16(18+i*2+46,true),0);
  }
  f.verifyClean();
});
test("Quick alternating clicks preserve every down/up edge before polling",()=>{
  const f=fixture();
  for(let i=0;i<80;i++){f.bridge.apply({A:1});f.bridge.release()}
  let count=0;
  while(f.input.getGamepadQueueLength()){
    const frames=f.input.getGamepadQueue();
    const p=packet(frames);
    for(let i=0;i<frames.length;i++) assert.equal(p.getUint16(16+i*23,true),count++%2?0:16);
  }
  assert.equal(count,160);f.verifyClean();
});
test("Long mouse holds survive the original input channel's polling loop",()=>{
  const f=fixture();
  const realInterval=globalThis.setInterval,realTimeout=globalThis.setTimeout;
  const timers=[];
  try {
    globalThis.setTimeout=()=>0;
    globalThis.setInterval=(fn,ms)=>{timers.push({fn,ms});return 1};
    f.input.start();
    const poll=timers.find(t=>t.ms===4).fn;
    f.bridge.apply({B:1,RightShoulder:1,RightThumbXAxisMinus:0.68});
    for(let i=0;i<150;i++)poll();
    f.bridge.release();poll();
    assert.equal(f.sent.length,152);
    for(const p of f.sent.slice(1,-1)){
      assert.equal(p.getUint16(0,true),2);
      assert.equal(p.getUint16(16,true),32|8192);
      assert.equal(p.getInt16(22,true),Math.trunc(32767*0.68));
    }
    assert.equal(f.sent.at(-1).getUint16(16,true),0);
    f.verifyClean();
  } finally {globalThis.setInterval=realInterval;globalThis.setTimeout=realTimeout}
});
test("A real keyboard key already held, pressed later, or released during a virtual hold is preserved",()=>{
  const f=fixture(defaults);
  const real=(key,down)=>{f.keyboard[down?"onKeyDown":"onKeyUp"]({key});f.bridge.physicalChanged(key)};
  real("k",true);real("j",true);
  f.bridge.apply({A:1,Y:1});f.bridge.release();
  assert.equal(f.state().A,1);assert.equal(f.state().X,1);
  real("k",false);real("j",false);
  f.bridge.apply({A:1,LeftThumbXAxisMinus:0.4});real("Enter",true);real("a",true);
  assert.equal(f.state().LeftThumbXAxis,-1);
  f.bridge.release();assert.equal(f.state().A,1);assert.equal(f.state().LeftThumbXAxis,-1);
  real("a",false);real("Enter",false);
  f.bridge.apply({B:1});real("l",true);real("l",false);
  assert.equal(f.state().B,1);f.bridge.release();f.verifyClean();
});
test("Web kernel combines a mocked physical pad with the keyboard and preserves it on release",()=>{
  const f=fixture();
  devices=[physicalPad([1,5],[0.73,0,-0.33,0])];
  f.bridge.apply({A:1,LeftThumbXAxisPlus:0.44,RightThumbYAxisMinus:0.23});
  f.bridge.release();const [a,b]=f.drain();
  assert.equal(a.B,1);assert.equal(a.RightShoulder,1);assert.equal(a.A,1);
  assert.equal(a.LeftThumbXAxis,0.73);assert.equal(a.RightThumbYAxis,0.23);
  assert.equal(b.B,1);assert.equal(b.RightShoulder,1);assert.equal(b.A,0);assert.equal(b.RightThumbYAxis,0);
  f.verifyClean();
});
test("Web co-op leaves player 2 and its original mapping alone",()=>{
  const f=fixture(defaults,"Web",true);
  devices=[physicalPad([2]),physicalPad([1,7])];
  f.bridge.apply({A:1,LeftTrigger:1});
  const [one,two]=f.driver.requestStates();
  assert.equal(one.GamepadIndex,0);assert.equal(one.X,1);assert.equal(one.A,1);
  assert.equal(two.GamepadIndex,1);assert.equal(two.A,0);assert.equal(two.LeftTrigger,0);
  assert.equal(two.B,1);assert.equal(two.RightTrigger,1);
  assert.deepEqual(f.drain().map(frame=>frame.GamepadIndex),[0]);
  f.bridge.release();f.verifyClean();
});
test("Loss of a selected physical gamepad slot cannot trap a virtual key",()=>{
  const f=fixture();f.player._gamepad_index=3;
  f.bridge.apply({X:1});f.bridge.release();
  assert.deepEqual(f.drain().map(frame=>frame.X),[1,0]);f.verifyClean();
});
test("Native kernel polls the existing snapshot during holds and restores both gates",async()=>{
  const f=fixture(defaults,"Native");
  f.setNative({...f.state(),B:1,LeftThumbYAxis:0.56});
  f.bridge.apply({X:1,RightTrigger:1});
  assert.ok(f.input._isVirtualButtonPressing && f.driver._isVirtualButtonPressing);
  await new Promise(r=>setTimeout(r,45));
  f.setNative({...f.state(),X:0,RightTrigger:0,Y:1});
  await new Promise(r=>setTimeout(r,30));
  f.bridge.release();
  const frames=f.drain();
  assert.ok(frames.length>2);assert.equal(frames[0].B,1);assert.equal(frames[0].LeftThumbYAxis,0.56);
  assert.ok(frames.slice(0,-1).every(v=>v.X===1&&v.RightTrigger===1));
  assert.equal(frames.at(-1).Y,1);assert.equal(frames.at(-1).X,0);
  f.verifyClean();
  f.driver._isVirtualButtonPressing=true;
  assert.equal(f.bridge.apply({A:1}),false);assert.equal(f.driver._isVirtualButtonPressing,true);
  f.driver._isVirtualButtonPressing=false;f.verifyClean();
});
test("Rejected focus, channel closure and disposal clear held input",()=>{
  for(const mode of ["Web","Native"]){
    const f=fixture(defaults,mode);
    f.bridge.apply({X:1,DPadDown:1,RightThumbYAxisPlus:0.8});
    f.setEligible(false);assert.equal(f.bridge.apply({B:1}),false);f.verifyClean();
    f.setEligible(true);f.bridge.apply({Nexus:1});f.input._state="closed";
    f.bridge.dispose();assert.equal(f.bridge.apply({A:1}),false);f.verifyClean();
  }
});
test("No DOM keyboard dispatch or OS key posting in the bridge",()=>{
  const source=["Web/stream.ts","Web/lib/streamTools.ts","Sources/Capture.swift",
    "Sources/InputSources.swift","Sources/StreamActions.swift","Web/lib/playerBridge.ts","Web/lib/virtualKeyboard.ts",
    "Web/components/VirtualGamepad.tsx","Sources/PrivatePipe.swift","Sources/StreamLink.swift",
    "Sources/AppDelegate.swift","Sources/Windows.swift"].map(p=>readFileSync(p,"utf8")).join("\n");
  assert.doesNotMatch(source,/dispatchEvent\s*\(|new\s+KeyboardEvent|Input\.dispatch|CGEvent|NSEvent\.addGlobal|RegisterEventHotKey|AXUIElement|osascript|NSAppleScript|--remote-debugging-port|\.postToPid|\/dev\/uinput/);
});

test("Eight-way D-pad, center dead zone and stick circular limit",()=>{
  const dirs=[["DPadRight"],["DPadRight","DPadDown"],["DPadDown"],["DPadLeft","DPadDown"],
              ["DPadLeft"],["DPadLeft","DPadUp"],["DPadUp"],["DPadRight","DPadUp"]];
  for(let i=0;i<8;i++){
    const theta=i*Math.PI/4;
    assert.deepEqual(dpadDirections(Math.cos(theta),Math.sin(theta)),dirs[i]);
  }
  assert.deepEqual(dpadDirections(0.08,0.11),[]);
  assert.deepEqual(normalizedStick(0.015,-0.05),zero);
  const v=normalizedStick(3,4);
  assert.ok(Math.abs(Math.hypot(v.x,v.y)-1)<1e-6);
  assert.ok(Math.abs(v.x-0.6)<1e-6);
  assert.ok(normalizedStick(0.3,0).x<normalizedStick(0.7,0).x);
});
test("Independent contact ownership, cancellation and leaving a button",()=>{
  const c=new GamepadContacts();
  c.down(1,"A",zero);c.down(2,"A",zero);c.down(3,"LeftShoulder",zero);
  c.up(1);assert.deepEqual(c.snapshot().pressures,{A:1,LeftShoulder:1});
  c.move(2,{x:0.85,y:0.85});assert.deepEqual(c.snapshot().pressures,{LeftShoulder:1});
  c.move(2,zero);c.up(2);c.up(3);assert.deepEqual(c.snapshot().pressures,{});
  c.down(1,"DPad",{x:0.7,y:-0.5});
  assert.deepEqual(c.snapshot().pressures,{DPadRight:1,DPadUp:1});
  c.move(1,{x:0.3,y:0.8});assert.deepEqual(c.snapshot().pressures,{DPadDown:1});
  c.move(1,{x:1.4,y:0.2});c.up(1);assert.deepEqual(c.snapshot().pressures,{});
  c.down(5,"Y",zero);c.up(5);assert.deepEqual(c.snapshot().pressures,{});
});
test("Simultaneous real contacts work and nothing stays active after release",()=>{
  const c=new GamepadContacts();
  c.down(1,"A",zero);c.down(2,"RightTrigger",zero);
  c.down(3,"LeftStick",zero);c.move(3,{x:0.65,y:0.45});
  const s=c.snapshot();
  assert.equal(s.pressures.A,1);assert.equal(s.pressures.RightTrigger,1);
  assert.ok(s.pressures.LeftThumbXAxisMinus>0.5);assert.ok(s.pressures.LeftThumbYAxisMinus>0.3);
  c.up(3);assert.deepEqual(c.snapshot().left,zero);
  c.up(1);assert.deepEqual(c.snapshot().pressures,{RightTrigger:1});
  c.up(2);assert.deepEqual(c.snapshot().pressures,{});
});
test("A joystick remains captured outside the circle then returns to center",()=>{
  const c=new GamepadContacts();
  c.down(1,"LeftStick",zero);c.down(2,"RightStick",zero);
  c.down(3,"RightStick",{x:1,y:0});assert.equal(c.has(3),false);
  c.move(1,{x:-4,y:0});c.move(2,{x:0,y:5});
  assert.deepEqual(c.snapshot().pressures,{LeftThumbXAxisPlus:1,RightThumbYAxisMinus:1});
  c.up(1);assert.deepEqual(c.snapshot().pressures,{RightThumbYAxisMinus:1});
  c.up(2);assert.deepEqual(c.snapshot().right,zero);assert.deepEqual(c.snapshot().pressures,{});
});
test("Partially bound pads expose only mapped buttons and axis directions to the UI and transport",()=>{
  const c=new GamepadContacts();
  c.down(1,"DPad",{x:0.7,y:-0.7});
  c.down(2,"LeftStick",{x:0.3,y:-0.65});
  c.down(3,"RightStick",{x:-0.73,y:-0.25});
  const r=c.snapshot({DPadRight:"fixture-right",LeftThumbYAxisPlus:"fixture-up"});
  assert.deepEqual(Object.keys(r.pressures),["DPadRight","LeftThumbYAxisPlus"]);
  assert.equal(r.left.x,0);assert.ok(r.left.y<0);assert.deepEqual(r.right,zero);
  assert.deepEqual(c.snapshot({}).pressures,{});
  c.clear();assert.deepEqual(c.snapshot().pressures,{});
});
test("75,000 deterministic mixed events end neutral without stale keys",()=>{
  let seed=90210;
  const random=()=>((seed=(Math.imul(1664525,seed)+1013904223)>>>0)/2**32);
  const c=new GamepadContacts(),f=fixture(defaults);
  const surfaces=["A","B","X","Y","LeftStick","RightStick","DPad","LeftTrigger","RightShoulder","Nexus"];
  for(let i=0;i<75000;i++) {
    const id=Math.floor(random()*5),op=random(),p={x:random()*3-1.5,y:random()*3-1.5};
    if(op<0.31)c.down(id,surfaces[Math.floor(random()*surfaces.length)],p);
    else if(op<0.65)c.move(id,p);
    else if(op<0.96)c.up(id);
    else c.clear();
    const s=c.snapshot();f.bridge.apply(s.pressures);
    if(i%97===0)f.drain();
    if(i%499===0){c.clear();f.bridge.release();f.verifyClean()}
  }
  f.bridge.dispose();f.verifyClean();
});
test("All standard sizes, presets and scales stay inside the window and avoid collisions",()=>{
  const sizes=[[480,320],[640,360],[800,500],[1280,772],[1440,900],[1728,1117],[1920,1080],[2560,1440],
               [3440,1440],[3840,2160],[1024,768],[600,920],[390,850],[720,720],[812,305]];
  for(const [width,height]of sizes)for(const preset of ["standard","raised","inset"])for(const scale of [0.65,1,1.25,1.5]){
    const settings={...gamepadDefaults,virtual_gamepad_scale:scale,virtual_gamepad_position:preset};
    const l=layoutFor(width,height,settings);
    const rects=groups.map(name=>{
      const p=l.position(name);const [w,h]=groupSizes[name];
      const x2=p.x+w*l.scale,y2=p.y+h*l.scale;
      assert.ok(p.x>=-0.01&&p.y>=-0.01&&x2<=width+0.01&&y2<=height+0.01,JSON.stringify({width,height,scale,name,p,x2,y2}));
      return {...p,x2,y2,name};
    });
    for(const [i,a]of rects.entries())for(const b of rects.slice(i+1)){
      const horizontal=Math.min(a.x2,b.x2)-Math.max(a.x,b.x);
      const vertical=Math.min(a.y2,b.y2)-Math.max(a.y,b.y);
      assert.ok(horizontal<=0.01||vertical<=0.01,JSON.stringify({width,height,preset,scale,a:a.name,b:b.name,horizontal,vertical}));
    }
  }
});
test("Dragged positions and invalid preference values are bounded",()=>{
  const p=normalizePreferences({virtual_gamepad_scale:20,virtual_gamepad_opacity:-10,virtual_gamepad_position:"unknown",
    virtual_gamepad_layout:{face:{x:-5,y:23},dpad:{x:NaN,y:0},other:{x:0.3,y:0.3}}});
  assert.equal(p.virtual_gamepad_scale,1.5);assert.equal(p.virtual_gamepad_opacity,0.15);
  assert.equal(p.virtual_gamepad_position,"standard");assert.deepEqual(p.virtual_gamepad_layout,{face:{x:0,y:1}});
  for(const name of groups){
    const layout=layoutFor(1440,900,p);
    const rel=layout.relative(name,{x:1e5,y:-100});
    assert.deepEqual(rel,{x:1,y:0});
    for(const [w,h] of [[1920,1080],[640,480],[430,870]]){
      const next=layoutFor(w,h,{...p,virtual_gamepad_layout:{[name]:rel}});
      assert.ok(next.position(name).x+groupSizes[name][0]*next.scale<=w);
      assert.ok(next.position(name).y>=0);
      assert.ok(Math.abs(next.relative(name,next.position(name)).x-1)<0.0001);
    }
  }
});

function streamPage(mapping = defaults, kernel = "Web"){
  const f=fixture(mapping,kernel);
  let focus=true,modal=false,editing=false;
  const listeners={};
  const eventSource=()=>({
    addEventListener(k,fn){(listeners[k]??=new Set()).add(fn)},
    removeEventListener(k,fn){listeners[k]?.delete(fn)},
    dispatchEvent(){ throw Error("No keyboard or DOM event may be dispatched by the controller"); }
  });
  const holder={isConnected:true,["__reactFiber$owned"]:{return:{
    alternate:{memoizedState:{memoizedState:false,next:{memoizedState:f.player}}}
  }}};
  const win={...eventSource(),screenX:61,screenY:33,innerWidth:1280,innerHeight:772,outerHeight:800};
  win.top=win;
  const doc={...eventSource(),getElementById:id=>id==="videoHolder"?holder:null,hidden:false,pointerLockElement:null,
    activeElement:{closest:()=>editing?{}:null},hasFocus:()=>focus,querySelector:()=>modal?{}:null};
  Object.assign(globalThis,{window:win,document:doc,location:new URL("app://./en/stream/?serverid=test")});
  return {f,win,doc,holder,listeners,
    emit:k=>{for(const fn of listeners[k]||[])fn({})},
    focus:v=>{focus=v},modal:v=>{modal=v},editing:v=>{editing=v}};
}
test("Attaches only to a connected, compatible original player on a permitted main-frame route",()=>{
  const s=streamPage();
  for(const link of ["https://example.com/en/stream/","app://./en/home","app://evil/en/stream/",
      "app://./zh/settings/","app://user@./en/stream/","app://.:8000/en/stream/","app://./en/stream/sub/"]){
    globalThis.location=new URL(link);assert.equal(openStream(),null);
  }
  globalThis.location=new URL("app://./zh/stream/?serverid=xcloud_sample");
  s.win.top={};assert.equal(openStream(),null);s.win.top=s.win;
  s.f.transport.readyState="closed";assert.equal(openStream(),null);s.f.transport.readyState="open";
  s.f.player._webrtcClient.connectionState="connecting";assert.equal(openStream(),null);
  s.f.player._webrtcClient.connectionState="connected";
  const bridge=openStream();
  try {
    const status=bridge.status();assert.equal(status.ready,true);assert.equal(status.y,61);
    assert.equal(status.width,1280);assert.equal(status.height,772);
    assert.equal(Object.keys(status.keys).length,25);assert.equal("diagnose" in bridge,false);
    assert.equal(Object.values(s.win).includes(bridge),false);
  } finally {bridge?.dispose()}
  assert.ok(Object.values(s.listeners).every(set=>set.size===0));
});
test("Blur, modal, text editing, hidden document, pointer lock and closed page all fail neutral",()=>{
  const s=streamPage();const b=openStream();
  try{
    for(const [stop,resume]of [
      [()=>s.focus(false),()=>s.focus(true)], [()=>s.modal(true),()=>s.modal(false)],
      [()=>s.editing(true),()=>s.editing(false)], [()=>s.doc.hidden=true,()=>s.doc.hidden=false],
      [()=>s.doc.pointerLockElement={},()=>s.doc.pointerLockElement=null],
      [()=>s.f.player._config.input_legacykeyboard=false,()=>s.f.player._config.input_legacykeyboard=true]]){
      assert.equal(b.apply({A:1,LeftThumbXAxisMinus:0.55}),true);stop();
      assert.equal(b.status().ready,false);assert.equal(b.apply({X:1}),false);
      s.f.verifyClean();resume();assert.equal(b.status().ready,true);
    }
    for(const event of ["blur","visibilitychange","pointerlockchange"]){
      b.apply({Y:1});s.emit(event);s.f.verifyClean();
    }
    b.apply({B:1});s.emit("pagehide");s.f.verifyClean();assert.equal(b.status(),null);
    assert.ok(Object.values(s.listeners).every(set=>set.size===0));
  }finally{b.dispose()}
});
test("Live remap, navigation, player replacement and disconnect invalidate the previous object",()=>{
  for(const invalidate of [
    s=>{s.f.keyboard._mouseKeyboardConfig={k:"X",r:"A"}},
    s=>{globalThis.location=new URL("app://./en/home/")},
    s=>{s.holder.isConnected=false},s=>{s.f.transport.readyState="closed"},
    s=>{s.f.player._keyboardDriver={}},s=>{s.f.player._webrtcClient.connectionState="disconnected"}]){
    const s=streamPage();const b=openStream();
    try { b.apply({A:1});invalidate(s);assert.equal(b.status(),null);assert.equal(b.apply({A:1}),false);s.f.verifyClean() }
    finally{b.dispose()}
  }
});
test("A crashed helper cannot leave virtual buttons pressed in the player",async()=>{
  const s=streamPage(),b=openStream();
  try{
    assert.equal(b.apply({LeftTrigger:1,Y:1,RightThumbXAxisMinus:0.45}),true);
    await new Promise(r=>setTimeout(r,1530));
    s.f.verifyClean();assert.equal(b.status(),null);
    assert.ok(Object.values(s.listeners).every(set=>set.size===0));
  }finally{b.dispose()}
});

test("Driver errors during a multi-button change or a release always restore the original fields",()=>{
  for (const mode of ["Web","Native"]) for (const method of ["onKeyDown","onKeyUp"]) {
    const f=fixture(defaults,mode);
    f.keyboard.onKeyDown({key:"j"});
    f.bridge.apply({A:1,LeftThumbXAxisMinus:0.55});
    const original=f.keyboard[method].bind(f.keyboard);
    f.keyboard[method]=e=>{original(e);throw Error("offline driver failure")};
    if(method==="onKeyDown") assert.equal(f.bridge.apply({B:1,LeftThumbYAxisPlus:0.72,Y:1}),false);
    else f.bridge.release();
    f.keyboard[method]=original;
    assert.deepEqual(frameActive(f.state()),["X"]);
    f.keyboard.onKeyUp({key:"j"});f.verifyClean();
    assert.equal(f.bridge.apply({Y:1}),true);f.bridge.release();f.verifyClean();
  }
});
test("Replacing the keyboard state retires only the old virtual fields",()=>{
  const f=fixture(defaults,"Native");
  const old=f.keyboard.requestState();
  f.bridge.apply({A:1,RightTrigger:1});
  const next={...f.state(),RightTrigger:0,X:1};
  f.keyboard._keyboardState=next;
  assert.equal(f.bridge.mappingCurrent(),false);
  f.bridge.dispose();
  assert.deepEqual(frameActive(old),[]);
  assert.deepEqual(frameActive(next),["A","X"]);
  assert.equal(f.driver._isVirtualButtonPressing,false);
});
test("A broken player API cannot defeat disconnect cleanup",()=>{
  for(const change of [
    s=>{s.f.keyboard.requestState=()=>{throw Error("already closed")}},
    s=>{s.f.player.getChannel=()=>{throw Error("already closed")}},
    s=>{s.f.player.getChannelProcessor=()=>{throw Error("already closed")}},
  ]) {
    const s=streamPage(),b=openStream(),old=s.f.keyboard.requestState();
    try {
      b.apply({A:1,RightThumbYAxisPlus:0.32});change(s);
      assert.equal(b.status(),null);
      assert.deepEqual(frameActive(old),[]);
      assert.ok(Object.values(s.listeners).every(set=>set.size===0));
    } finally {b.dispose()}
  }
});

test("The controller never opens a console or navigates a library on the user's behalf",()=>{
  for (const entry of ["Web/index.tsx", "Web/stream.ts", "Sources/StreamLink.swift", "Sources/PrivatePipe.swift", "Sources/AppDelegate.swift"]) {
    const implementation = readFileSync(entry,"utf8");
    assert.doesNotMatch(implementation,/--auto-connect|startConsole|requestConsole|location\.assign\(|\.onPress\(|Open app only|Start XStreaming stream|打开 XStreaming 串流/);
  }
});
test("The stream bridge stays inert on every supported console and cloud library route",()=>{
  const s = streamPage();
  for (const lng of ["en","zh","zht","pt","jp"]) for (const path of ["home","xcloud"]) {
    const href = "app://./" + lng + "/" + path + "/";
    globalThis.location = new URL(href);
    assert.equal(openStream(), null);
    assert.equal(globalThis.location.href, href);
    assert.deepEqual(Object.keys(s.listeners), []);
  }
  s.f.verifyClean();
});
test("Disconnect ignores unrelated callbacks, stale players, dialogs and the power-off function",()=>{
  const s=streamPage(), b=openStream(), seen=[];
  const owner=s.holder["__reactFiber$owned"].return.alternate;
  owner.child={type:{name:"DifferentDialog"},memoizedProps:{
    onDisconnectPowerOff:()=>seen.push("unsafe"), onCancel:()=>seen.push("unrelated"),
    show:false,content:"",confirmText:"OK"
  }};
  try {
    assert.equal(b.disconnect(),false);
    owner.child.memoizedProps={connectState:"connected",onDisconnect:()=>seen.push("safe"),
      onPressNexus:()=>{},setDrawerOpen:()=>{},onDisconnectPowerOff:()=>seen.push("unsafe")};
    s.modal(true);assert.equal(b.disconnect(),false);
    s.modal(false);s.focus(false);assert.equal(b.disconnect(),false);
    s.focus(true);assert.equal(b.disconnect(),true);assert.equal(b.disconnect(),false);
    assert.deepEqual(seen,["safe"]);
  } finally { b.dispose() }
});
test("Owner stop waits for the loading screen, including a background cold start",()=>{
  const s=streamPage(), b=openStream(), seen=[];
  s.holder["__reactFiber$owned"].return.alternate.child={memoizedProps:{
    connectState:"connected",onDisconnect:()=>seen.push("disconnect"),onPressNexus:()=>{},setDrawerOpen:()=>{}}};
  try {
    let selector=".loading";
    s.doc.querySelector=(q:string)=>selector && q.includes(selector) ? {} : null;
    s.focus(false);s.doc.hidden=true;
    for (let n=0;n<8;n++) {
      assert.equal(b.status(false).ownerStop,"loading");
      assert.equal(b.disconnect(true),false);
    }
    assert.deepEqual(seen,[]);
    selector='[role="dialog"]';assert.equal(b.status(false).ownerStop,"blocked");
    selector="";s.editing(true);assert.equal(b.status(false).ownerStop,"blocked");s.editing(false);
    s.doc.pointerLockElement={};assert.equal(b.status().ownerStop,"blocked");s.doc.pointerLockElement=null;
    assert.equal(b.status(false).ownerStop,"ready");
    assert.equal(b.status(false).usable,false);
    assert.equal(b.disconnect(true),true);
    assert.equal(b.status(false).ownerStop,"blocked");
    assert.deepEqual(seen,["disconnect"]);
  } finally {b.dispose()}
});
test("Owner stop can disconnect a background player without enabling pad input or powering off",()=>{
  const s=streamPage(), b=openStream(), seen=[];
  s.holder["__reactFiber$owned"].return.alternate.child={memoizedProps:{
    connectState:"connected",onDisconnect:()=>seen.push("disconnect"),onPressNexus:()=>{},
    setDrawerOpen:()=>{},onDisconnectPowerOff:()=>seen.push("unsafe")}};
  try {
    s.focus(false);s.doc.hidden=true;
    assert.equal(b.status().usable,false);
    assert.equal(b.apply({A:1}),false);
    assert.equal(b.disconnect(),false);
    assert.equal(b.disconnect("true" as any),false);
    s.modal(true);assert.equal(b.disconnect(true),false);s.modal(false);
    s.editing(true);assert.equal(b.disconnect(true),false);s.editing(false);
    s.doc.pointerLockElement={};assert.equal(b.disconnect(true),false);s.doc.pointerLockElement=null;
    s.holder.isConnected=false;assert.equal(b.disconnect(true),false);s.holder.isConnected=true;
    const hook=s.holder["__reactFiber$owned"].return.alternate.memoizedState.next;
    hook.memoizedState={...s.f.player};assert.equal(b.disconnect(true),false);hook.memoizedState=s.f.player;
    assert.equal(b.disconnect(true),true);assert.equal(b.disconnect(true),false);
    assert.deepEqual(seen,["disconnect"]);
  } finally { b.dispose() }
});
test("Capture requires a single live media track and fails closed on missing, muted or tainted video",async()=>{
  const s=streamPage(),b=openStream();let draws=0;
  const OldStream=globalThis.MediaStream;
  globalThis.MediaStream=class {
    active=true; track={readyState:"live",muted:false}; getVideoTracks(){return [this.track]}
  };
  const source=new MediaStream();
  const video={isConnected:true,readyState:3,ended:false,error:null,srcObject:source,videoWidth:1920,videoHeight:1080};
  s.doc.createElement=()=>({getContext:()=>({drawImage:()=>draws++}),toBlob:()=>{throw Error("Tainted")}});
  try {
    for(const videos of [[],[video,video],[{...video,ended:true}],[{...video,readyState:1}],
        [{...video,videoWidth:99999}],[{...video,srcObject:null}],[{...video,isConnected:false}]]) {
      s.holder.querySelectorAll=()=>videos;b.status();assert.equal(await b.capture(1),0);
    }
    b.status();s.holder.querySelectorAll=()=>[video];source.track.muted=true;assert.equal(await b.capture(1),0);
    source.track.muted=false;s.focus(false);assert.equal(await b.capture(1),0);
    assert.equal(draws,0);s.focus(true);assert.equal(await b.capture(1),0);assert.equal(draws,1);
    assert.equal(b.nextFramePart(1),"");assert.equal(b.status().ready,true);
  } finally { b.dispose();globalThis.MediaStream=OldStream; }
});

test("Shutter freezes each frame synchronously, before deferred PNG conversion, and isolates overlapping captures",async()=>{
  const s=streamPage(), b=openStream();
  const original=[globalThis.MediaStream,globalThis.FileReader];
  let page=0, draws=0;
  const encoders=[];
  globalThis.MediaStream=class {active=true; getVideoTracks(){return [{readyState:"live",muted:false}]}};
  globalThis.FileReader=class {
    readAsDataURL(blob) {this.result="data:image/png;base64,"+blob.bytes; this.onloadend();}
  };
  const video={isConnected:true,readyState:3,srcObject:new MediaStream(),videoWidth:1280,videoHeight:720};
  s.holder.querySelectorAll=()=>[video];
  s.doc.createElement=()=>{
    let snapshot;
    return {
      getContext:()=>({drawImage:()=>{snapshot=++page;draws++;}}),
      toBlob:cb=>encoders.push(()=>cb({type:"image/png",size:3,bytes:String(snapshot).repeat(4)})),
    };
  };
  try {
    const first=b.capture(1), second=b.capture(2), third=b.capture(3);
    assert.equal(draws,3,"draw happens without awaiting encoding, input source or previous requests");
    assert.equal(await b.capture(4),0);
    assert.equal(await b.capture(3),0);
    assert.equal(draws,3);
    encoders[2]();encoders[0]();encoders[1]();
    assert.deepEqual(await Promise.all([first,second,third]),[4,4,4]);
    assert.equal(b.nextFramePart(2),"2222");assert.equal(b.nextFramePart(1),"1111");
    assert.equal(b.nextFramePart(3),"3333");assert.equal(b.nextFramePart(1),"");
    const late=b.capture(5);
    b.forgetFrame(5);encoders[3]();
    assert.equal(await late,0);assert.equal(b.nextFramePart(5),"");
    const lost=b.capture(6);
    s.focus(false);encoders[4]();assert.equal(await lost,0);
    assert.equal(b.nextFramePart(6),"");
  } finally { b.dispose();[globalThis.MediaStream,globalThis.FileReader]=original; }
});
test("One shutter retries only absent frames and never captures again after a successful draw",async()=>{
  const s=streamPage(),b=openStream();
  const original=[globalThis.MediaStream,globalThis.FileReader];
  globalThis.MediaStream=class {active=true;getVideoTracks(){return [{readyState:"live",muted:false}]}};
  globalThis.FileReader=class {readAsDataURL(){this.result="data:image/png;base64,QQ==";this.onloadend();}};
  const video={isConnected:true,readyState:3,srcObject:new MediaStream(),videoWidth:1280,videoHeight:720};
  let calls=0,draws=0;
  s.holder.querySelectorAll=()=>++calls<3?[]:[video];
  s.doc.createElement=()=>({getContext:()=>({drawImage:()=>draws++}),toBlob:cb=>cb({size:1,type:"image/png"})});
  try {
    assert.equal(await b.capture(1),4);
    assert.equal(calls,3); assert.equal(draws,1); assert.equal(b.nextFramePart(1),"QQ==");
    calls=0; const stopped=b.capture(2); b.forgetFrame(2);
    assert.equal(await stopped,0); assert.equal(calls,1); assert.equal(draws,1);
  } finally { b.dispose();[globalThis.MediaStream,globalThis.FileReader]=original; }
});

// The fake session has one explicitly bound console and a generated video.
// No network, device ID, active account, user frame or system keyboard is used.
function withAccount(kernel="Web", query="?serverid=AAAABBBBCCCCDD") {
  const s=streamPage(custom(),kernel);
  const priorStream=globalThis.MediaStream;
  globalThis.MediaStream=class {
    active=true; muted=false;
    getVideoTracks(){ return [{readyState:"live",muted:this.muted}] }
  };
  const state={id:"offline-session-1",type:"home",playerState:"started",target:"aaaabbbbccccdd"};
  const hook={memoizedState:state.id};
  s.holder["__reactFiber$owned"].return.alternate.memoizedState.next.next={memoizedState:"connected",next:hook};
  globalThis.location=new URL("app://./zh/stream/"+query);
  const calls=[];
  s.win.XStreaming={send:async (...args)=>{ calls.push(args); return state; }};
  let cb, ticket=0, decoded=0, pixels=new Uint8ClampedArray(140*240*4), proof = new Uint8ClampedArray(320*180*4);
  const video={isConnected:true,readyState:4,videoWidth:1280,videoHeight:720,currentTime:1,
    srcObject:new MediaStream(),requestVideoFrameCallback(fn){cb=fn;return ++ticket},
    cancelVideoFrameCallback(id){if(ticket===id)cb=undefined}};
  const advance=()=>{ video.currentTime+=1/30;cb?.(0,{presentedFrames:++decoded}); };
  s.holder.querySelectorAll=k=>k==="video"?[video]:[];
  s.doc.createElement=k=>{
    assert.equal(k,"canvas");
    return {getContext:()=>({drawImage(){},getImageData:(_x,_y,w)=>({data:(w===320?proof:pixels).slice()})}),
      toDataURL:t=>{assert.equal(t,"image/jpeg");return "data:image/jpeg;base64,QUJD"}};
  };
  const bridge=openStream();
  return {...s,video,hook,state,calls,bridge,advance,pixels,proof,stop(){
    bridge.dispose();globalThis.MediaStream=priorStream;
  }};
}
test("Profile scans cannot access login, quit or destructive operations even with an active console",async()=>{
  for (const kernel of ["Web","Native"]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      s.focus(false); s.doc.hidden=true;
      assert.equal(await b.beginProfiles(1,0),undefined);
      assert.equal(await b.beginProfiles(1,1),s.state.target.toUpperCase());
      const step=async (i,y=0)=>{s.advance();b.status(false);assert.ok(b.accountFrame(1));return b.profileStep(1,i,y);};
      assert.equal(await step(0),true);
      assert.equal(await step(0),false);
      assert.equal(await step(1,156),true);
      assert.equal(await step(6,260),false);
      assert.equal(await step(6,400),true);
      assert.equal(await step(6,400),false);
      assert.equal(await step(7,467),true);
      assert.equal(await step(8,510),false);
      assert.equal(await b.armProfiles(1,1),false);
      assert.equal(await step(9,518),false);
      assert.equal(await step(10,518),false);
      assert.equal(await b.accountStep(1,4,400),false);
      assert.equal(await b.gameStep(1,0,0),false);
      b.endAccount(1);assert.equal(await b.beginProfiles(1,2),undefined);
    } finally {s.stop()}
  }
});

test("Removal needs explicit arming, exact steps and an unchanged prompt before each confirmation",async()=>{
  for (const kernel of ["Web","Native"]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      assert.equal(await b.beginProfiles(10,2),s.state.target.toUpperCase());
      const frame=()=>{s.advance();b.status(false);assert.ok(b.accountFrame(10))};
      const step=async(i,y=0)=>{frame();return b.profileStep(10,i,y)};
      assert.equal(await b.armProfiles(10,1),false);
      frame();assert.equal(await b.armProfiles(10,0),false);
      assert.equal(await b.armProfiles(10,1),true);
      assert.equal(await b.armProfiles(10,1),false);
      assert.equal(await b.profileStep(10,8,510),false);
      assert.equal(await step(10,518),false);
      assert.equal(await step(8,510),true);
      assert.equal(await step(8,510),false);
      assert.equal(await step(4),false);
      assert.equal(await step(10,518),false);
      assert.equal(await step(9,518),true);
      frame(); s.proof.fill(255);
      assert.equal(await b.profileStep(10,10,518),"refresh");
      assert.equal(await step(10,518),true);
      assert.equal(await step(10,518),false);
      assert.equal(await step(8,510),false);
    } finally {s.stop()}
  }
});

test("One confirmed removal can reopen Settings for a recount without renewing any deletion",async()=>{
  for (const kernel of ["Web","Native"]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      assert.ok(await b.beginProfiles(10,2));
      const frame=()=>{s.advance();b.status(false);assert.ok(b.accountFrame(10))};
      const step=async(i,y=0)=>{frame();return b.profileStep(10,i,y)};
      assert.equal(await step(0),true);
      assert.equal(await step(6,400),true);
      assert.equal(await step(7,467),true);
      frame();assert.equal(await b.armProfiles(10,1),true);
      assert.equal(await step(0),false);
      assert.equal(await step(6,400),false);
      assert.equal(await step(8,510),true);
      assert.equal(await step(9,518),true);
      assert.equal(await step(0),false);
      assert.equal(await step(10,518),true);
      frame();s.proof.fill(255);
      assert.equal(await b.profileStep(10,0,0),"refresh");
      assert.equal(await step(0),true);
      assert.equal(await step(0),false);
      assert.equal(await step(6,400),true);
      assert.equal(await step(6,400),false);
      assert.equal(await step(7,467),true);
      assert.equal(await step(8,510),false);
      assert.equal(await step(10,518),false);
      frame();assert.equal(await b.armProfiles(10,1),false);
    } finally {s.stop()}
  }
});

test("Changed consoles, untrusted modes and cloud streams never get profile privileges", async()=>{
  for(const mode of [undefined,-1,3,"2",true]){
    const s=withAccount();
    try {assert.equal(await s.bridge.beginProfiles(1,mode),undefined)} finally {s.stop()}
  }
  const cloud=withAccount("Web","?serverid=xcloud_UNKNOWN");
  try {assert.equal(await cloud.bridge.beginProfiles(1,2),undefined)} finally {cloud.stop()}
  const s=withAccount(), b=s.bridge;
  try {
    assert.ok(await b.beginProfiles(10,2));s.advance();b.status(false);assert.ok(b.accountFrame(10));
    s.state.target="123456789ABC";
    assert.equal(await b.armProfiles(10,1),false);
    assert.equal(await b.profileStep(10,8,510),false);
  } finally {s.stop()}
});

test("A game task never grants account actions, requires a current menu, and can confirm only once", async()=>{
  for(const kernel of ["Web","Native"]){
    const s=withAccount(kernel),b=s.bridge;
    try {
      s.focus(false);s.doc.hidden=true;
      assert.equal(await b.beginGameQuit(4),true);
      const act=async(i,y)=>{s.advance();b.status(false);assert.ok(b.accountFrame(4));return b.gameStep(4,i,y)};
      assert.equal(await act(4,457),false,"no A outside an opened game menu");
      assert.equal(await b.accountStep(4,4,457),false);
      assert.equal(await act(0,0),true);
      assert.equal(await act(0,0),false);
      assert.equal(await act(2,157),true);
      assert.equal(await act(1,398),true);
      assert.equal(await act(2,265),false);
      assert.equal(await act(4,0),false);
      assert.equal(await act(6,265),true);
      s.advance();assert.ok(b.accountFrame(4));
      s.pixels.fill(255);
      assert.equal(await b.gameStep(4,4,457),"refresh","changed central selection is rejected");
      assert.equal(await b.gameStep(4,4,457),false,"fresh observations required after a change");
      assert.equal(await act(4,457),true);
      assert.equal(await act(1,398),true);
      assert.equal(await act(4,457),false,"no second confirmation, even for a new menu");
      assert.equal(await act(5,289),true);
      assert.equal(await act(8,398),true);
      b.endAccount(4);
      assert.equal(await b.beginAccount(5),true);
      s.advance();assert.ok(b.accountFrame(5));assert.equal(await b.gameStep(5,1,398),false);
      b.endAccount(5);assert.equal(await b.beginGameQuit(5),false);
    } finally {s.stop()}
  }
});

test("Only a fresh initial tab or menu permits one Back for launch or quit",async()=>{
  for (const kernel of ["Web","Native"]) for (const launch of [true,false]) for (const tab of [true,false]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      const begin=()=>launch?b.beginApex(1):b.beginGameQuit(1);
      s.video.readyState=1;
      assert.equal(await begin(),"wait");
      s.video.readyState=4;
      assert.equal(await begin(),true);
      const act=async(i:number,y:number,change=false)=>{
        s.advance(); b.status(false); assert.ok(b.accountFrame(1));
        if(change)s.pixels.fill(255);
        return launch?b.apexStep(1,i,y):b.gameStep(1,i,y);
      };
      const index=launch?(tab?21:20):(tab?10:9), row=tab?180:265;
      assert.equal(await act(index,0),false);
      assert.equal(await act(index,row,true),"refresh","the menu must still match immediately before Back");
      assert.equal(await act(index,row),true);
      assert.equal(await act(index,row),false,"never repeat an initial Back");
      assert.equal(await act(launch?5:4,457),false,"Back never authorizes A");
      assert.equal(await act(0,0),tab,"Guide may reopen only after a tab, never after a context menu");
      assert.equal(await act(0,0),false,"no second Guide");
      assert.equal(await act(launch?3:1,398),true,"a fresh inspection is required");
      assert.equal(await act(index,row),false,"no recovery inside an inspection");
    } finally {s.stop()}
  }
});

test("Apex can interrupt early Guide movement once, before any menu or selection",async()=>{
  for(const title of [0,175227487,105]) {
    const s=withAccount(), b=s.bridge;
    try {
      s.win._xboxTitleId=title;
      assert.equal(await b.beginGameQuit(1),true);
      const act=async(i:number,y:number)=>{s.advance();b.status(false);assert.ok(b.accountFrame(1));return b.gameStep(1,i,y)};
      assert.equal(await act(11,0),false);
      assert.equal(await act(0,0),true);
      assert.equal(await act(11,0),false);
      assert.equal(await act(2,157),true);
      assert.equal(await act(11,157),false);
      assert.equal(await act(11,0),title===175227487);
      assert.equal(await act(2,229),true);
      assert.equal(await act(11,0),false);
      assert.equal(await act(1,398),true);
      assert.equal(await act(11,0),false);
    } finally {s.stop()}
  }
});

test("A replacement stream, game switch, or manual input revokes game actions",async()=>{
  for (const change of [s=>{s.state.target="CCCCDDDDEEEE"},s=>{s.video.srcObject=null},
                 s=>{s.win._xboxTitleId=12},s=>{for(const fn of s.listeners.pointerdown)fn({isTrusted:true})}]) {
    const s=withAccount(),b=s.bridge;
    try {
      s.win._xboxTitleId=9;
      assert.equal(await b.beginGameQuit(1),true);s.advance();assert.ok(b.accountFrame(1));
      assert.equal(await b.gameStep(1,1,398),true);
      s.advance();assert.ok(b.accountFrame(1));change(s);
      assert.equal(await b.gameStep(1,4,457),false);
    } finally {s.stop()}
  }
  for(const observed of [undefined,0]){
    const s=withAccount(),b=s.bridge;
    try {
      s.win._xboxTitleId=observed;assert.equal(await b.beginGameQuit(1),true);
      s.advance();assert.ok(b.accountFrame(1));s.win._xboxTitleId=21;
      assert.equal(await b.gameStep(1,1,398),false,"new game after request cannot inherit it");
    } finally {s.stop()}
  }
  const s=withAccount("Web","?serverid=xcloud_GAME123");
  try {assert.equal(await s.bridge.beginGameQuit(1),false)} finally {s.stop()}
});

test("APEX launch takes the mapped recent or library route, without granting quit or account actions",async()=>{
  for (const kernel of ["Web","Native"]) for (const library of [false,true]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      s.win._xboxTitleId=0;
      assert.equal(await b.beginApex(1),true);
      const frame=()=>{s.advance();b.status(false);assert.ok(b.accountFrame(1))};
      const act=async(i,y)=>{frame();return await b.apexStep(1,i,y)};
      frame();
      assert.equal(await b.gameStep(1,1,398),false);
      assert.equal(await b.accountStep(1,4,398),false);
      assert.equal(await b.profileStep(1,8,510),false);
      assert.equal(await act(5,398),false);
      assert.equal(await act(18,360),false);
      assert.equal(await act(13,613),false);
      const route=library ? [[0,0],[1,157],[6,229],[7,94],[8,146],[9,270],[12,270],[13,613]] :
                            [[0,0],[1,157],[3,398],[4,289],[5,398]];
      for(const [i,y] of route)assert.equal(await act(i,y),true);
      s.win._xboxTitleId=175227487;
      assert.equal(b.status(false).activeGame,"apex");
      assert.equal(await act(5,398),false,"no second tile press after launch");
      assert.equal(await act(18,360),false);
      assert.equal(await b.gameStep(1,4,457),false);
      b.endAccount(1);
    } finally {s.stop()}
  }
});

test("APEX exit requires a fresh frame at each stage and consumes one sign-out and one console quit",async()=>{
  for(const kernel of ["Web","Native"]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      s.focus(false);s.doc.hidden=true;s.win._xboxTitleId=175227487;
      assert.equal(await b.beginGameQuit(1),true);
      const frame=()=>{s.advance();b.status(false);assert.ok(b.accountFrame(1))};
      const act=async(i,y)=>{frame();return await b.apexStep(1,i,y)};
      const game=async(i,y)=>{frame();return await b.gameStep(1,i,y)};
      assert.equal(await act(14,265),false,"no back from an unseen menu");
      assert.equal(await game(1,398),true);
      assert.equal(await game(4,457),false,"no direct quit before sign-out");
      assert.equal(await act(14,265),true);
      assert.equal(await act(16,0),false);
      assert.equal(await act(15,398),true);
      assert.equal(await act(16,0),true);
      assert.equal(await act(18,360),false,"no confirmation before View");
      assert.equal(await act(17,0),true);
      assert.equal(await act(18,0),false);
      frame();s.proof.fill(228);
      assert.equal(await b.apexStep(1,18,360),"refresh","a changed dialog is re-read");
      assert.equal(await b.apexStep(1,18,360),false);
      assert.equal(await act(18,360),true);
      assert.equal(await act(18,360),false);
      assert.equal(await game(1,398),false);
      assert.equal(await act(19,0),true);
      assert.equal(await game(1,398),true);
      assert.equal(await game(4,457),true);
      s.win._xboxTitleId=0;
      assert.equal(await game(1,398),true);
      assert.equal(await game(4,457),false);
      assert.equal(await act(14,265),false);
      assert.equal(await game(5,289),true);
      b.endAccount(1);
      assert.equal(await b.apexStep(1,18,360),false);
    } finally {s.stop()}
  }
});

test("APEX refuses cloud, replacement games and stale observations",async()=>{
  for(const opts of ["cloud","other","changed","takeover","source"]) {
    const s=withAccount("Web",opts==="cloud"?"?serverid=xcloud_GAME":undefined);
    try {
      s.win._xboxTitleId=opts==="other"?77:0;
      const b=s.bridge;
      if(opts==="cloud" || opts==="other"){
        assert.equal(await b.beginApex(3),false);
        continue;
      }
      assert.equal(await b.beginApex(3),true);
      s.advance();assert.ok(b.accountFrame(3));
      if(opts==="changed")s.win._xboxTitleId=77;
      if(opts==="takeover")for(const fn of s.listeners.pointerdown)fn({isTrusted:true});
      if(opts==="source")s.video.srcObject=null;
      assert.equal(await b.apexStep(3,3,398),false);
    } finally {s.stop()}
  }
});

function withShot(query="?serverid=AAAABBBBCCCCDD") {
  const s=withAccount("Web",query);
  const oldReader=globalThis.FileReader;
  const track={readyState:"live",muted:false};
  s.video.srcObject.getVideoTracks=()=>[track];
  s.holder.querySelector=key=>key==="video"?s.video:null;
  globalThis.FileReader=class {readAsDataURL(){this.result="data:image/png;base64,UE5H";this.onloadend();}};
  let draws=0;
  s.doc.createElement=()=>({getContext:()=>({drawImage(value){assert.equal(value,s.video);draws++}}),
    toBlob:cb=>cb({size:3,type:"image/png"})});
  s.focus(false);s.doc.hidden=true;
  return {...s,track,draws:()=>draws,stop(){globalThis.FileReader=oldReader;s.stop()}};
}
test("Authenticated screenshot reads only the existing hidden player, with no mapping or input",async()=>{
  for (const cloud of [false,true]) {
    const s=withShot(cloud?"?serverid=xcloud_GAME123":undefined),b=s.bridge;
    try {
      if (cloud) Object.assign(s.state,{target:"GAME123",type:"cloud"});
      s.f.player._config.input_legacykeyboard=false;
      assert.equal(b.status(false).ready,false);
      assert.equal(await b.capture(1),0);
      assert.equal(await b.capture(2,"true" as any),0);
      assert.equal(s.calls.length,0);
      assert.equal(await b.capture(3,true),4);
      s.emit("blur");s.emit("visibilitychange");
      assert.equal(b.nextFramePart(3),"UE5H");assert.equal(b.nextFramePart(3),"");
      assert.equal(s.draws(),1);assert.equal(b.apply({X:1}),false);
      assert.deepEqual(s.calls,[["streaming","getPlayerState",{sessionId:s.state.id}]]);
      assert.equal(s.f.drain().length,0);
    } finally {s.stop()}
  }
});
test("Background screenshots fail closed on paused or absent video, ambiguous source and mismatched session",async()=>{
  for (const mutate of [s=>s.state.target="BBBBDDDDCCCC",s=>s.state.id="other-session",s=>s.state.type="cloud",
      s=>s.state.playerState="failed",s=>s.modal(true),s=>s.editing(true),s=>s.video.paused=true,
      s=>s.video.error={},s=>s.video.ended=true,s=>s.video.readyState=1,s=>s.track.muted=true,
      s=>s.win.XStreaming=undefined,s=>s.holder.querySelectorAll=()=>[],s=>s.video.srcObject=null,
      s=>s.holder.querySelectorAll=()=>[s.video,s.video],s=>s.doc.pointerLockElement={},
      s=>s.video.srcObject.getVideoTracks=()=>[s.track,s.track],s=>s.holder.isConnected=false]) {
    const s=withShot();
    try {
      mutate(s);assert.ok((await s.bridge.capture(1,true))<=0);assert.equal(s.bridge.nextFramePart(1),"");
      assert.equal(s.draws(),0);assert.equal(s.f.drain().length,0);
    } finally {s.stop()}
  }
});
test("Switching player, session or media invalidates pending screenshot bytes",async()=>{
  for(const change of [s=>s.hook.memoizedState="replaced-session",s=>s.video.srcObject=null,
      s=>globalThis.location=new URL("app://./zh/stream/?serverid=111122223333"),
      s=>s.holder.isConnected=false,s=>s.modal(true)]) {
    const s=withShot();
    try {
      assert.equal(await s.bridge.capture(17,true),4);change(s);
      assert.equal(s.bridge.nextFramePart(17),"");assert.equal(s.draws(),1);assert.equal(s.f.drain().length,0);
    } finally {s.stop()}
  }
});
test("Account navigation requires an attached Remote Play session, a unique target and live video",async()=>{
  for (const query of ["", "?serverid=xcloud_test","?serverid=111111111111&serverid=222222222222","?serverid=none","?serverid=00112233445566%20"]) {
    const s=withAccount("Web",query);
    try {
      assert.equal(s.bridge.status().console,false);
      assert.equal(await s.bridge.beginAccount(1),false);
      assert.equal(s.calls.length,0);s.f.verifyClean();
    } finally {s.stop()}
  }
  for (const mutation of [
    s=>s.state.target="BBBBBBBBBBBB",s=>s.state.id="other-session",s=>s.state.type="cloud",s=>s.state.playerState="stopped",
    s=>s.video.ended=true,s=>s.video.error={},s=>s.video.isConnected=false,s=>s.win.XStreaming=undefined,
    s=>s.holder.querySelectorAll=()=>[s.video,s.video],s=>s.modal(true),s=>s.editing(true),
    s=>s.f.player._config.input_legacykeyboard=false,
  ]) {
    const s=withAccount();
    try {
      mutation(s);assert.equal(await s.bridge.beginAccount(1),false);
      assert.equal(s.bridge.accountFrame(1),null);assert.equal(await s.bridge.accountStep(1,4,322),false);
      s.f.verifyClean();assert.equal(s.f.drain().length,0);
    } finally {s.stop()}
  }
});
test("Cold startup waits for the video, React session and verified console without sending a command twice",async()=>{
  for(const kernel of ["Web","Native"]) {
    const s=withAccount(kernel),b=s.bridge;
    try {
      const session=s.hook.memoizedState,source=s.video.srcObject,send=s.win.XStreaming.send;
      const waiting=async()=>{
        assert.equal(await b.beginAccount(7),"wait");
        assert.equal(b.accountFrame(7),null);
        assert.equal(await b.accountStep(7,0,0),false);
        assert.equal(s.f.drain().length,0);
      };
      s.hook.memoizedState=undefined; await waiting();
      s.hook.memoizedState=session; s.video.srcObject=null; await waiting();
      s.video.srcObject=source; source.muted=true; await waiting();
      source.muted=false; source.active=false; await waiting();
      source.active=true; s.video.paused=true; await waiting();
      s.video.paused=false; s.video.readyState=1; await waiting();
      s.video.readyState=4; s.video.videoWidth=0; await waiting();
      s.video.videoWidth=1280;
      s.win.XStreaming.send=async()=>{ throw Error("not registered yet") };await waiting();
      s.win.XStreaming.send=async()=>undefined; await waiting();
      s.win.XStreaming.send=send;s.state.playerState="pending";await waiting();
      s.state.playerState="started";
      assert.equal(await b.beginAccount(7),true);s.advance();assert.ok(b.accountFrame(7));
      b.endAccount(7);assert.equal(await b.beginAccount(7),false);
      assert.equal(s.f.drain().length,0);
    } finally {s.stop()}
  }
});
test("Startup waits cannot outlive a user action, cancellation, an invalid target or a session change",async()=>{
  for(const change of [
    s=>s.hook.memoizedState="replacement-session", s=>s.state.type="cloud",s=>s.state.target="BBBBBBBBBBBB",
    s=>s.state.playerState="failed",s=>s.emit("pointerlockchange"),s=>s.bridge.endAccount(5),
    s=>{for(const h of s.listeners.pointerdown)h({isTrusted:true})},
    s=>{for(const h of s.listeners.keydown)h({isTrusted:true,key:"fixture"})},
  ]) {
    const s=withAccount(), b=s.bridge;
    try {
      s.video.readyState=1;
      assert.equal(await b.beginAccount(5),"wait");
      change(s);s.video.readyState=4;
      assert.equal(await b.beginAccount(5),false);
      assert.equal(b.accountFrame(5),null);assert.equal(s.f.drain().length,0);
    } finally {s.stop()}
  }
});
test("Both gamepad kernels apply one remapped press and release per verified menu action",async()=>{
  for(const kernel of ["Web","Native"]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      assert.equal(b.status(false).console,true);
      assert.equal(await b.beginAccount(1),true);assert.equal(await b.beginAccount(2),false);
      assert.equal(b.accountFrame(1),null);
      const keys=["Nexus","RightShoulder","DPadDown","DPadUp","A","A"];
      for(const [i,name]of keys.entries()){
        b.status(false);s.advance();assert.equal(b.accountFrame(1),"QUJD");
        s.video.currentTime+=0.01; assert.equal(b.accountFrame(1),null,"media clock is not a new decoded frame");
        assert.equal(await b.accountValid(1),true);
        assert.equal(await b.accountStep(1,Math.min(i,4),name==="A"?335:0),true);
        const frames=s.f.drain();
        assert.ok(frames.some(f=>f[name]===1),name);
        assert.equal(frames.at(-1)[name],0);s.f.verifyClean();
        assert.equal(await b.accountStep(1,2,0),false,"no second action on the same observation");
      }
      s.advance();assert.ok(b.accountFrame(1));
      assert.equal(await b.accountStep(1,4,335),false,"only two selection taps");
      assert.equal(await b.accountStep(1,0,0),false,"only one initial Guide action");
      assert.ok(s.calls.every(args=>JSON.stringify(args)===JSON.stringify(["streaming","getPlayerState",{sessionId:s.state.id}])));
      b.endAccount(1);assert.equal(await b.accountValid(1),false);
      assert.equal(b.accountFrame(1),null);s.f.verifyClean();
    } finally { s.stop() }
  }
});
test("An owner request keeps fresh frames and short menu taps across app switches, never generic input",async()=>{
  for (const kernel of ["Web","Native"]) {
    const s=withAccount(kernel), b=s.bridge;
    try {
      s.focus(false);s.emit("blur");
      s.video.readyState=1;
      assert.equal(await b.beginAccount(5),"wait");
      s.doc.hidden=true;s.emit("visibilitychange");
      s.video.readyState=4;
      assert.equal(await b.beginAccount(5),true);
      assert.equal(b.status(false).accountReady,true);
      assert.equal(b.status(false).ready,false);
      assert.equal(b.status(false).usable,false);
      assert.equal(b.apply({B:1}),false);
      assert.equal(await b.capture(7),0);
      assert.equal(s.f.drain().length,0);
      s.advance();assert.ok(b.accountFrame(5));
      const tap=b.accountStep(5,2,0);
      await new Promise(r=>setTimeout(r,15));
      for (const fn of s.listeners.keydown) {
        fn({key:"Meta",isTrusted:true});
        fn({key:"Tab",metaKey:true,isTrusted:true});
      }
      s.emit("blur");s.emit("visibilitychange");b.status(false);
      assert.equal(s.f.state().DPadDown,1);
      assert.equal(b.apply({Y:1}),false);
      assert.equal(await tap,true);
      assert.equal(s.f.state().DPadDown,0);
      const frames=s.f.drain();
      assert.ok(frames.some(f=>f.DPadDown===1));
      assert.ok(frames.every(f=>!f.Y&&!f.B));
      assert.equal(b.accountFrame(5),null,"occluded windows cannot reuse a stale frame");
      s.advance();assert.ok(b.accountFrame(5));
      s.focus(true);s.doc.hidden=false;s.emit("visibilitychange");
      assert.equal(b.status(false).ready,true);
      assert.equal(await b.accountValid(5),true);
      b.endAccount(5);assert.equal(await b.accountValid(5),false);
      assert.equal(b.apply({X:1}),true);
      s.focus(false);s.emit("blur");s.f.verifyClean();
      assert.equal(b.apply({X:1}),false);
    } finally { s.stop() }
  }
});
test("Occluded video needs a new image timestamp, even if the media clock keeps ticking",async()=>{
  const prior=Object.getOwnPropertyDescriptor(globalThis,"VideoFrame");
  let micros=500, opened=0, closed=0;
  Object.defineProperty(globalThis,"VideoFrame",{configurable:true,value:class {
    timestamp=micros;
    constructor(){opened++}
    close(){closed++}
  }});
  const s=withAccount(),b=s.bridge;
  try {
    s.focus(false);s.doc.hidden=true;
    assert.equal(await b.beginAccount(7),true);
    assert.equal(b.accountFrame(7),null,"first hidden sample only establishes the timestamp");
    s.video.currentTime+=0.1;
    assert.equal(b.accountFrame(7),null);
    micros=600;assert.equal(b.accountFrame(7),"QUJD");
    s.advance();assert.equal(b.accountFrame(7),null,"a delayed callback cannot count the same image twice");
    micros=400;assert.equal(b.accountFrame(7),null,"discard out-of-order video");
    micros=700;assert.equal(b.accountFrame(7),"QUJD");
    assert.ok(opened>=5);assert.equal(closed,opened);
    assert.equal(s.f.drain().length,0);
  } finally {
    s.stop();
    if(prior)Object.defineProperty(globalThis,"VideoFrame",prior);
    else Reflect.deleteProperty(globalThis,"VideoFrame");
  }
});
test("A zero MediaStream timestamp requires a fresh presentation callback, including in the background",async()=>{
  const prior=Object.getOwnPropertyDescriptor(globalThis,"VideoFrame");
  Object.defineProperty(globalThis,"VideoFrame",{configurable:true,value:class { timestamp=0; close(){} }});
  const s=withAccount(),b=s.bridge;
  try {
    s.focus(false);s.doc.hidden=true;
    assert.equal(await b.beginAccount(8),true);
    for(let i=0;i<3;i++) {
      s.video.currentTime+=0.1;assert.equal(b.accountFrame(8),null);
      s.advance();assert.equal(b.accountFrame(8),"QUJD");
    }
    assert.equal(s.f.drain().length,0);
  } finally {
    s.stop();
    if(prior)Object.defineProperty(globalThis,"VideoFrame",prior);
    else Reflect.deleteProperty(globalThis,"VideoFrame");
  }
});
test("A background request stops on real input, lost video, popup or replaced player",async()=>{
  for(const change of [
    s=>s.modal(true), s=>s.editing(true), s=>s.video.paused=true,
    s=>s.holder["__reactFiber$owned"].return.alternate.memoizedState.next.memoizedState={},
    s=>s.doc.pointerLockElement={}, s=>s.state.playerState="failed",
    s=>s.state.target="12345678123456",s=>s.video.srcObject.muted=true,
    s=>{for(const fn of s.listeners.keydown)fn({isTrusted:true,key:"Enter"})},
    s=>{for(const fn of s.listeners.pointerdown)fn({isTrusted:true})},
    s=>devices=[physicalPad([1])], s=>s.emit("pagehide"),
  ]) {
    const s=withAccount(),b=s.bridge;
    try {
      s.focus(false);s.doc.hidden=true;
      assert.equal(await b.beginAccount(12),true);s.advance();assert.ok(b.accountFrame(12));
      change(s);
      assert.equal(await b.accountStep(12,4,336),false);
      assert.equal(s.f.drain().length,0);
      s.f.verifyClean();
    } finally {devices=[];s.stop()}
  }
});
test("Console, stream, menu and human input changes invalidate a pending decision before pressing A",async()=>{
  for (const change of [
    s=>s.modal(true),s=>s.editing(true),s=>s.doc.pointerLockElement={},
    s=>s.state.target="12345678123456",s=>s.hook.memoizedState="different-session",s=>s.video.srcObject=new MediaStream(),
    s=>s.video.srcObject.muted=true,s=>s.f.player._webrtcClient={connectionState:"connected"},
    s=>s.bridge.endAccount(3),s=>s.bridge.release(),s=>s.emit("pointerlockchange"),
    s=>{for(const f of s.listeners.pointerdown)f({isTrusted:true})},
    s=>{for(const f of s.listeners.keydown)f({isTrusted:true,key:"fixture"})},
    s=>globalThis.location=new URL("app://./zh/stream/?serverid=AAAA2222AAAA22"),
    s=>devices=[physicalPad([2])],
    s=>s.f.keyboard._mouseKeyboardConfig={...custom(),other:"A"}
  ]) {
    const s=withAccount(),b=s.bridge;
    try {
      assert.equal(await b.beginAccount(3),true);
      s.advance();assert.ok(b.accountFrame(3));change(s);
      assert.equal(await b.accountStep(3,4,336),false,change.toString());
      assert.equal(s.f.drain().length,0);s.f.verifyClean();
    } finally {devices=[];s.stop()}
  }
});
test("Navigation cancellation covers late IPC replies, changed targets and an active press",async()=>{
  const s=withAccount(),b=s.bridge;
  try{
    let resume;
    s.win.XStreaming.send=()=>new Promise(resolve=>resume=resolve);
    const pending=b.beginAccount(8);b.endAccount(8);resume(s.state);
    assert.equal(await pending,false);
    s.win.XStreaming.send=async()=>s.state;
    assert.equal(await b.beginAccount(9),true);
    s.advance();assert.ok(b.accountFrame(9));
    s.pixels.fill(200);
    assert.equal(await b.accountStep(9,4,335),"refresh");
    assert.equal(await b.accountStep(9,4,335),false);
    assert.equal(s.f.drain().length,0);
    s.advance();assert.ok(b.accountFrame(9));
    for (const [key,row] of [[-1,0],[5,0],[1.2,0],[4,0],[4,681],[2,331],[4,124.25]]) {
      assert.equal(await b.accountStep(9,key,row),false);
    }
    assert.equal(s.f.drain().length,0);
    const active=b.accountStep(9,2,0);
    await new Promise(r=>setTimeout(r,16));
    b.status(false);
    assert.equal(s.f.state().DPadDown,1);
    b.endAccount(9);
    assert.equal(s.f.state().DPadDown,0);assert.equal(await active,false);
    assert.equal(await b.beginAccount(10),true);
    s.state.target="F1F2F3F4F5F6";assert.equal(await b.accountValid(10),false);
    s.advance();assert.equal(b.accountFrame(10),null);
    s.f.verifyClean();
  } finally {s.stop()}
});

test("command resolves exactly one visible console or the sole preferred console", () => {
  const called: number[] = [];
  const make = (n: number, selected = false) => {
    const start = "Start stream";
    const visible = { getClientRects: () => [1], isConnected:true, tagName:"BUTTON" };
    const preference = { ...visible, textContent:selected ? "Auto-connect enabled" : "Enable auto-connect" };
    const button = { ...visible, textContent:start, disabled:false, getAttribute:()=>null, closest:()=>null,
      __reactFiber$fixture:{ memoizedProps:{children:start, fullWidth:true, color:"primary",onPress:()=>called.push(n)} },
      parentElement:{childElementCount:2},nextElementSibling:preference };
    return [button, preference];
  };
  let buttons:any[] = [];
  const top:any = {}; top.top=top;
  const doc = { hidden:false, hasFocus:()=>true, querySelector:()=>null, querySelectorAll:()=>buttons };
  const url = new URL("app://./en/home/");
  const env:any = globalThis;
  const prior = new Map(["window","document","location"].map(key=>[key,Object.getOwnPropertyDescriptor(env,key)]));
  try {
    Object.assign(env,{window:top,document:doc,location:url});
    assert.equal(startForSignIn(true), "wait");
    buttons=make(1);
    assert.equal(startForSignIn(false), "started");
    buttons=[...make(1),...make(2)];
    assert.equal(startForSignIn(true), "choose");
    buttons=[...make(1,true),...make(2,true)];
    assert.equal(startForSignIn(true), "choose");
    buttons=[...make(1),...make(2,true)];
    assert.equal(startForSignIn(false), "configured");
    assert.equal(startForSignIn(true), "started");
    buttons[2].disabled=true;
    assert.equal(startForSignIn(true), "wait");
    buttons[2].disabled=false;
    buttons[2].textContent="Unrecognized";
    assert.equal(startForSignIn(true), "cancel");
    buttons=make(1);
    buttons[0].parentElement.childElementCount=3;
    assert.equal(startForSignIn(true), "cancel");
    buttons=make(1);
    buttons[0].__reactFiber$fixture.memoizedProps.color="danger";
    assert.equal(startForSignIn(true), "cancel");
    buttons=make(1);
    doc.hidden=true;doc.hasFocus=()=>false;
    assert.equal(startForSignIn(true), "started");
    doc.querySelector=()=>({});
    assert.equal(startForSignIn(true), "wait");
    doc.querySelector=()=>null;
    doc.hidden=false;
    url.pathname="/en/xcloud/";
    assert.equal(startForSignIn(true), "cancel");
    env.location = new URL("https://example.invalid/en/home/");
    assert.equal(startForSignIn(true), "cancel");
    assert.deepEqual(called,[1,2,1],"one owner action for each valid visible or background list");
  } finally {
    for (const [name,value] of prior) {
      if (value) Object.defineProperty(env,name,value);
      else delete env[name];
    }
  }
});
