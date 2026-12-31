import { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import VirtualGamepad from "./components/VirtualGamepad";
import { gamepadDefaults, normalizePreferences, type Preferences, type Preset } from "./lib/gamepadLayout";
import { actions } from "./lib/virtualKeyboard";
import { chinese, post, setLanguage, type Model, type Phase } from "./native";
import "./style.css";

const overlay = location.hash === "#overlay";
const info: Record<Phase, [string, string]> = {
  missing: ["未找到原版 XStreaming，请先将它放入“应用程序”。", "Install the official XStreaming app in Applications first."],
  idle: ["从这里打开原版 XStreaming，进入串流后自动显示手柄。", "Launch the original app here. Controls appear when streaming starts."],
  external: ["原版已在运行。请先结束串流，再重新打开以连接手柄。", "XStreaming is already running. End any stream, then reopen it here."],
  stopping: ["正在断开串流并退出 XStreaming…", "Disconnecting and quitting XStreaming…"],
  starting: ["正在打开原版 XStreaming…", "Opening XStreaming…"],
  waiting: ["已连接原版应用。进入主机或云游戏串流后，手柄会自动出现。", "Connected. Start Remote Play or a cloud game to show the controls."],
  connecting: ["正在等待串流播放器就绪…", "Waiting for the streaming player…"],
  ready: ["已连接串流。切回游戏即可使用手柄。", "Connected to the stream. Return to the game to play."],
  paused: ["串流已连接。回到游戏画面后手柄会自动恢复。", "Stream connected. Return to the game to resume controls."],
  locked: ["XStreaming 已锁定鼠标。在游戏窗口按 Esc 释放指针。", "The game has captured the pointer. Press Esc in XStreaming to release it."],
  unmapped: ["没有可用的键位。请先在原版的键盘映射中绑定控件，再重新进入串流。", "No keys are mapped. Bind controls in XStreaming, then start a new stream."],
  unsupported: ["无法识别当前播放器。已停用输入，请核对原版版本。", "Unrecognized player. Input is disabled. Check the XStreaming version."],
  error: ["无法连接原版应用。请完全退出 XStreaming 后重试。", "Unable to connect. Quit XStreaming fully and try again."],
};

function choose(zh: string, en: string) { return chinese ? zh : en; }

function Range({ text, min, max, value, change }: { text: string; min: number; max: number; value: number; change: (v: number) => void }) {
  const percent = Math.round(value * 100);
  return <label className="range-row">
    <span>{text}</span>
    <input type="range" min={min} max={max} step={5} value={percent} aria-label={text}
      style={{ backgroundSize: ((percent - min) / (max - min)) * 100 + "% 100%" }}
      onChange={e => change(Number(e.currentTarget.value) / 100)} />
    <output>{percent}%</output>
  </label>;
}

function Controller() {
  const [model, setModel] = useState<Model>({
    phase: "idle", resetId: 0, preferences: gamepadDefaults, keys: {}, native: false, lang: "zh",
  });
  const [editing, setEditing] = useState(false);
  const [clearCount, setClearCount] = useState(0);
  useEffect(() => {
    window.controllerUpdate = next => {
      setLanguage(next.lang);
      setModel({ ...next, preferences: normalizePreferences(next.preferences) });
    };
    window.controllerReset = () => setClearCount(c => c + 1);
    document.body.className = overlay ? "overlay" : "settings";
    post("ready");
  }, []);

  const { preferences: p, phase, keys } = model;
  function update(patch: Partial<Preferences>) {
    const preferences = normalizePreferences({ ...p, ...patch });
    setModel({ ...model, preferences });
    post("preferences", preferences);
  }

  const pad = <VirtualGamepad preferences={p} keys={keys} preview={!overlay} editing={editing} resetId={model.resetId + clearCount}
    consoleStream={model.console} profileMode={model.profileMode} profileStage={model.profileStage}
    profileBot={model.profileBot} profileReview={overlay ? model.profileReview : undefined} gameStage={model.gameStage} accountStage={model.accountStage} showingCode={model.showingCode} syncingCode={model.syncingCode}
    armed={model.armed} logoutArmed={model.logoutArmed} capturing={model.capturing} captureLimit={model.captureLimit} notice={model.notice}
    onLayout={layout => update({ virtual_gamepad_layout: layout })} />;
  if (overlay) return pad;
  const isAttached = ["stopping", "waiting", "ready", "paused", "locked", "connecting", "unsupported", "unmapped"].includes(phase);
  const inStream = ["ready", "paused", "locked", "unmapped"].includes(phase);
  const busy = ["starting", "stopping", "missing"].includes(phase);
  const unbound = Object.keys(keys).length ? actions.filter(a => !keys[a]) : [];
  return <main>
    <header>
      <div className="brand">
        <svg className="app-mark" viewBox="0 0 36 36" fill="none" aria-hidden="true">
          <rect x="0" width="36" height="36" rx="10" fill="#a1f5aa"/>
          <path d="M11.5 10.5h13c3 0 5.6 4.5 6 13 .2 3.5-3.6 4-5.7 1.7L22 22H14l-2.8 3.2C9 27.5 5.3 27 5.5 23.5c.4-8.5 3-13 6-13Z" fill="#0d251c"/>
          <path d="M10 16.4h6M13 13.4v6" stroke="#caffd7" strokeWidth="1.9" strokeLinecap="round"/>
          <circle cx="22" cy="17.9" r="1.45" fill="#caffd7"/><circle cx="25" cy="14.9" r="1.45" fill="#caffd7"/>
        </svg>
        <h1>XStreaming Controller</h1>
      </div>
      <div className="header-right">
        <button className="language" onClick={() => post("language", chinese ? "en" : "zh")}>{choose("EN", "中文")}</button>
        <button className="primary" disabled={busy}
          onClick={() => post(isAttached ? "activate" : phase === "external" ? "reopen" : "launch")}>
          {isAttached ? choose("切回 XStreaming", "Return to XStreaming")
            : phase === "external" ? choose("重新打开并连接", "Reopen & connect") : choose("打开 XStreaming", "Open XStreaming")}
          <span aria-hidden="true">↗</span>
        </button>
      </div>
    </header>
    <div className="status" role="status">
      <i data-state={inStream ? "on" : isAttached ? "waiting" : phase} />
      <span>{model.notice || info[phase][chinese ? 0 : 1]}</span>
      {inStream && <span className="kernel">{model.native ? "Native" : "Web"}</span>}
    </div>
    <section className="stage">
      <div className="stage-top">
        <span className="stage-label">{editing ? choose("拖动各组控件，松开后自动保存", "Drag control groups to reposition. Changes save automatically.")
          : choose("本地试用 · 不发送游戏输入", "Local preview · no game input")}</span>
        <button className="edit" aria-pressed={editing} onClick={() => setEditing(v => !v)}>
          <svg width="14" height="14" viewBox="0 0 20 20" fill="none" stroke="currentColor" strokeWidth="1.5"><path d="M10 1v18M1 10h18M7 4l3-3 3 3M7 16l3 3 3-3M4 7l-3 3 3 3M16 7l3 3-3 3"/></svg>
          {editing ? choose("完成", "Done") : choose("调整位置", "Edit layout")}
        </button>
      </div>
      <div className="pad-area">{pad}</div>
    </section>
    <section className="preferences">
      <div className="pref-title">
        <h2>{choose("虚拟手柄", "Virtual Gamepad")}</h2>
        <button role="switch" aria-label={choose("开启虚拟手柄", "Enable Virtual Gamepad")} aria-checked={p.virtual_gamepad_enabled}
          onClick={() => update({ virtual_gamepad_enabled: !p.virtual_gamepad_enabled })}><span /></button>
      </div>
      <div className="sliders">
        <Range text={choose("透明度", "Opacity")} min={15} max={100} value={p.virtual_gamepad_opacity} change={n => update({ virtual_gamepad_opacity: n })} />
        <Range text={choose("大小", "Scale")} min={65} max={150} value={p.virtual_gamepad_scale} change={n => update({ virtual_gamepad_scale: n })} />
      </div>
      <div className="position">
        <span>{choose("位置", "Position")}</span>
        <div className="segmented" role="group" aria-label={choose("预设位置", "Preset layout")}>
          {(["standard", "raised", "inset"] as Preset[]).map((preset, n) =>
            <button key={preset} aria-pressed={p.virtual_gamepad_position === preset && !Object.keys(p.virtual_gamepad_layout).length}
              onClick={() => update({ virtual_gamepad_layout: {}, virtual_gamepad_position: preset })}>
              {(chinese ? ["标准", "上移", "靠内"] : ["Standard", "Raised", "Inset"])[n]}
            </button>)}
        </div>
        <button className="reset" onClick={() => { setEditing(false); update({ ...gamepadDefaults, virtual_gamepad_enabled: p.virtual_gamepad_enabled }); }}>
          <span aria-hidden="true">↺</span> {choose("恢复默认布局", "Reset Layout")}
        </button>
      </div>
    </section>
    {unbound.length > 0 && <div className="notice">{choose("以下控件未在原版键盘映射中绑定", "Unbound in XStreaming’s keyboard mapping")} · {unbound.join(", ")}</div>}
    <footer>{choose("“截屏”会通过微信输入法复制原图，新版 Bot 会将照片与说明分开发送。手动获取登录码只在本机处理。退出游戏前请先存档。先保存白名单。3 秒内点两次“退出登录”会移除非白名单资料，私聊 /logout 直接执行。点两次“关闭”会断开串流并退出原版。", "Capture copies the original via WeType and a paired, up-to-date bot sends the photo and status separately. Manual sign-in codes stay local. Save before quitting a game. Set your whitelist first. Click Remove profiles twice in 3 seconds to remove unprotected profiles. Private /logout runs immediately. Double-click Close to disconnect and quit XStreaming.")}</footer>
  </main>;
}

createRoot(document.getElementById("root")!).render(<Controller />);
