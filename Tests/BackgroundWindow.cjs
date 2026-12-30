// Run through test:background with a development Electron distribution. This process
// owns only an isolated, synthetic React player. No production app is used.
const { app, BrowserWindow, protocol, session } = require("electron");
const fs = require("node:fs");
const path = require("node:path");
const assert = require("node:assert/strict");
const { setTimeout: wait } = require("node:timers/promises");
const root = path.join(__dirname, "..");
const assets = process.env.XSC_TEST_ASSETS || path.join(root, "build/web");
app.setName("Offline player test");
app.dock?.hide();
app.commandLine.appendSwitch("disable-background-networking");
protocol.registerSchemesAsPrivileged([{scheme:"app",privileges:{standard:true,secure:true}}]);
const timeout = setTimeout(()=>{ console.error("FAIL offline window timeout");app.exit(1) },35000);
app.whenReady().then(async()=>{
  const fixture = fs.readFileSync(path.join(root,"build/offline-page.js"),"utf8");
  const stream = fs.readFileSync(path.join(assets,"stream.js"),"utf8");
  const start = fs.readFileSync(path.join(assets,"signin-start.js"),"utf8");
  const html = '<!doctype html><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\'; style-src \'unsafe-inline\'; media-src blob:; connect-src \'none\'"><div id="root"></div><script>' +
    fixture.replace(/<\/script/gi,"<\\/script") + "</script>";
  const isolated = session.fromPartition("xsc-background-test");
  isolated.setPermissionRequestHandler((_w,_p,respond)=>respond(false));
  isolated.webRequest.onBeforeRequest({urls:["http://*/*","https://*/*","ws://*/*","wss://*/*"]},
    (_d,respond)=>respond({cancel:true}));
  isolated.protocol.handle("app",()=>new Response(html,{headers:{"content-type":"text/html; charset=utf-8"}}));
  const win = new BrowserWindow({width:820,height:480,show:false,focusable:false,opacity:0.001,
    skipTaskbar:true,frame:false,webPreferences:{session:isolated,sandbox:true,contextIsolation:true,
      nodeIntegration:false,backgroundThrottling:true}});
  win.setIgnoreMouseEvents(true);
  const evaluate = script=>win.webContents.executeJavaScript(script);
  await win.loadURL("app://./zh/home/");
  assert.equal(await evaluate("document.hasFocus()"),false);
  assert.equal(await evaluate("("+start+")(true)"),"started");
  assert.equal(await evaluate("counters.starts===1 && !counters.prefs"),true);
  console.log("PASS Electron background console selection");
  win.showInactive();
  await win.loadURL("app://./zh/stream/?serverid=AABBCCDDEEFF");
  await evaluate("window.offlineBridge="+stream+"; true");
  let startResult;
  for (let i=0;i<40;i++) {
    await wait(100);
    const { next, allowed } = await evaluate("(async()=>{const r=offlineBridge.status(false);return {next:await offlineBridge.beginAccount(4),allowed:r.accountReady&&!r.usable&&!r.ready&&!document.hasFocus()}})()");
    assert.equal(allowed,true);
    startResult=next;
    if(next!=="wait")break;
  }
  assert.equal(startResult,true);
  async function observe(label) {
    let received=0, last;
    const stamps = new Set();
    for(let i=0;i<40 && received<2;i++) {
      await wait(115);
      last=await evaluate(`(()=>{
        const state=offlineBridge.status(false),v=document.querySelector("video");
        const frame=typeof VideoFrame === "function" && v.readyState>=2 ? new VideoFrame(v) : undefined;
        const stamp=frame?.timestamp; frame?.close();
        return {ready:state?.accountReady,focused:document.hasFocus(),hidden:document.hidden,stamp,
          manual:state?.ready,available:!!offlineBridge.accountFrame(4),
          seconds:v.currentTime,decoded:v.getVideoPlaybackQuality().totalVideoFrames,
          dropped:v.getVideoPlaybackQuality().droppedVideoFrames};
      })()`);
      assert.equal(last.focused,false);
      assert.equal(last.manual,false);
      assert.equal(last.ready,true);
      if (last.available) received++;
      stamps.add(last.stamp);
    }
    console.log(label, {received, distinctStamps:stamps.size, ...last});
    assert.equal(received,2,label+" requires two fresh frames");
  }
  await observe("unfocused");
  win.hide();
  await wait(300);
  await observe("occluded");
  assert.equal(await evaluate("offlineBridge.endAccount(4); offlineBridge.accountFrame(4)===null"),true);
  const photo=await evaluate(`(async()=>{
    offlineBridge.status(false);
    const manual=await offlineBridge.capture(80);
    const length=await offlineBridge.capture(81,true);
    const first=offlineBridge.nextFramePart(81);
    return {manual,length,png:first.startsWith("iVBORw0KGgo"),focus:document.hasFocus(),hidden:document.hidden};
  })()`);
  assert.equal(photo.manual,0);
  assert.ok(photo.length>1000 && photo.png && !photo.focus && photo.hidden);
  console.log("PASS owner screenshot from a hidden player without focus or manual access");
  await evaluate("offlineBridge.dispose(); true");
  assert.equal(win.isFocused(),false);
  win.destroy();
  clearTimeout(timeout);
  console.log("PASS Electron without focus or foreground overlay");
  app.exit(0);
}).catch(e=>{ console.error(String(e.message||e).slice(0,230)); app.exit(1) });
