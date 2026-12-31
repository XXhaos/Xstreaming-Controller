import { useCallback, useEffect, useMemo, useRef, useState, type PointerEvent } from "react";
import ProfileReview from "./ProfileReview";
import { post, t, type Model } from "../native";
import { GamepadContacts, type Surface } from "../lib/gamepadContacts";
import { groups, groupSizes, layoutFor, type Group, type Point, type Positions, type Preferences } from "../lib/gamepadLayout";
import type { Action, ButtonName } from "../lib/virtualKeyboard";

declare const __PAD_ICONS__: Record<string, string>;

type Props = {
  preferences: Preferences;
  keys: Partial<Record<Action, string>>;
  preview: boolean;
  resetId: number;
  editing?: boolean;
  armed?: boolean;
  logoutArmed?: boolean;
  capturing?: number;
  captureLimit?: number;
  notice?: string;
  consoleStream?: boolean;
  showingCode?: boolean;
  syncingCode?: boolean;
  accountStage?: Model["accountStage"];
  gameStage?: Model["gameStage"];
  profileStage?: Model["profileStage"];
  profileMode?: Model["profileMode"];
  profileBot?: boolean;
  profileReview?: Model["profileReview"];
  onLayout?: (layout: Positions) => void;
};

const idle = new GamepadContacts().snapshot();
const directions = ["DPadUp", "DPadRight", "DPadDown", "DPadLeft"] as const;

function coordinates(e: PointerEvent<HTMLElement>, isStick: boolean): Point {
  const r = e.currentTarget.getBoundingClientRect();
  const radius = isStick ? 0.29 : 0.5;
  return {
    x: (e.clientX - r.left - r.width / 2) / (r.width * radius),
    y: (e.clientY - r.top - r.height / 2) / (r.height * radius),
  };
}

export default function VirtualGamepad({ preferences, keys, preview, editing = false, resetId, onLayout, armed, logoutArmed, capturing = 0, captureLimit = 3, notice, consoleStream, profileStage, profileMode, profileBot, profileReview, gameStage, accountStage, showingCode, syncingCode }: Props) {
  const accountLabel = showingCode ? "dismiss_code" : syncingCode ? "code_progress" : accountStage ? "cancel" : "account";
  const root = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  const [view, setView] = useState(idle);
  const visible = preferences.virtual_gamepad_enabled || editing;
  const openingApex = !!gameStage?.startsWith("apex_");
  const contacts = useMemo(() => new GamepadContacts(), []);
  const [dragged, setDragged] = useState<Positions>({});
  const drag = useRef<{ id: number; group: Group; dx: number; dy: number }>();
  const previous = useRef("");
  const generation = useRef(resetId);
  generation.current = resetId;
  const available = useRef<Partial<Record<Action, string>>>();
  available.current = preview && !Object.keys(keys).length ? undefined : keys;
  const [readout, setReadout] = useState("");
  const layout = layoutFor(size.width, size.height, {
    ...preferences,
    virtual_gamepad_layout: { ...preferences.virtual_gamepad_layout, ...dragged },
  });

  const refresh = useCallback(() => {
    const current = contacts.snapshot(available.current);
    const signature = JSON.stringify(current.pressures);
    setView(current);
    if (previous.current === signature) return;
    previous.current = signature;
    if (!preview) {
      post("input", { id: generation.current, pressures: current.pressures });
    } else {
      const labels: string[] = Object.keys(current.pressures).filter(key => !key.includes("Axis"));
      for (const [name, point] of [["L", current.left], ["R", current.right]] as const) {
        if (point.x || point.y) labels.push(name + "  " + point.x.toFixed(2) + " / " + point.y.toFixed(2));
      }
      setReadout(labels.join("  +  "));
    }
  }, [contacts, preview]);

  const reset = useCallback(() => {
    drag.current = undefined;
    setDragged({});
    contacts.clear();
    refresh();
  }, [contacts, refresh]);

  useEffect(() => {
    const node = root.current;
    const observer = new ResizeObserver(([entry]) => {
      const { width, height } = entry.contentRect;
      setSize({ width, height });
      reset();
    });
    if (node) observer.observe(node);
    return () => observer.disconnect();
  }, [reset]);

  useEffect(() => {
    const timer = preview ? undefined : window.setInterval(() => {
      if (previous.current && previous.current !== "{}") post("heartbeat", generation.current);
    }, 300);
    if (!preview) {
      window.controllerMouseEnded = () => {
        contacts.clear();
        refresh();
      };
    }
    const onVisibility = () => { if (document.hidden) reset(); };
    const onLostPointer = (e: globalThis.PointerEvent) => {
      if (contacts.has(e.pointerId)) {
        contacts.up(e.pointerId);
        refresh();
      }
    };
    // Pointer capture normally delivers up to the control. Handle cancellation
    // and loss of the whole window independently.
    window.addEventListener("blur", reset);
    window.addEventListener("pagehide", reset);
    window.addEventListener("pointercancel", onLostPointer, true);
    document.addEventListener("visibilitychange", onVisibility);
    document.addEventListener("pointerlockchange", reset);
    return () => {
      window.removeEventListener("blur", reset);
      window.removeEventListener("pagehide", reset);
      window.removeEventListener("pointercancel", onLostPointer, true);
      document.removeEventListener("visibilitychange", onVisibility);
      document.removeEventListener("pointerlockchange", reset);
      if (!preview) {
        window.clearInterval(timer);
        delete window.controllerMouseEnded;
      }
      contacts.clear();
      previous.current = "";
      if (!preview) post("input", { id: generation.current, pressures: {} });
    };
  }, [preview, reset, refresh, contacts]);

  useEffect(() => { reset(); }, [editing, reset, resetId, visible]);

  useEffect(() => {
    if (preview || !root.current) return;
    const nodes = root.current.querySelectorAll<HTMLElement>(profileReview ? ".vg-tools,.profile-review" : editing ? ".vg-group,.vg-tools" : "[data-pad],.vg-tools");
    const regions = Array.from(nodes, node => {
      const r = node.getBoundingClientRect();
      return [r.left, r.top, r.width, r.height];
    });
    post("regions", regions);
  }, [size, preferences, preview, editing, visible, dragged, resetId, profileMode, profileReview, armed, logoutArmed]);

  const mappedKey = (action: Action) => !available.current || !!available.current[action];

  function surface(name: Surface) {
    const isStick = name === "LeftStick" || name === "RightStick";
    const ordinary = !isStick && name !== "DPad";
    const key = ordinary ? keys[name] : undefined;
    const label = name === "Nexus" ? "Xbox Guide" : name;
    const mapped = ordinary ? mappedKey(name) : name === "DPad" ? directions.some(mappedKey) :
      !available.current || Object.keys(available.current).some(key =>
        key.startsWith(name === "LeftStick" ? "LeftThumb" : "RightThumb") && key.includes("Axis"));
    return {
      "data-pad": name,
      "aria-label": label,
      "aria-disabled": !mapped,
      title: editing ? t("pad_drag") : mapped ? (key ? label + " · " + key : label) : label + " · " + t("pad_unbound"),
      tabIndex: -1,
      onPointerDown(e: PointerEvent<HTMLElement>) {
        if (editing) return;
        e.stopPropagation();
        e.preventDefault();
        if (!mapped || e.button !== 0) return;
        e.currentTarget.setPointerCapture(e.pointerId);
        contacts.down(e.pointerId, name, coordinates(e, isStick));
        refresh();
      },
      onPointerLeave(e: PointerEvent<HTMLElement>) {
        if (ordinary && contacts.has(e.pointerId) && !e.currentTarget.hasPointerCapture(e.pointerId)) {
          contacts.up(e.pointerId);
          refresh();
        }
      },
      onPointerMove(e: PointerEvent<HTMLElement>) {
        if (editing || !contacts.has(e.pointerId)) return;
        e.preventDefault();
        e.stopPropagation();
        // WebKit can report buttons=0 during a captured AppKit drag.
        // Handle mouseUp, lost pointer capture and cancellation separately.
        contacts.move(e.pointerId, coordinates(e, isStick));
        refresh();
      },
      onPointerUp(e: PointerEvent<HTMLElement>) {
        if (editing) return;
        e.preventDefault();
        e.stopPropagation();
        if (!contacts.has(e.pointerId)) return;
        contacts.up(e.pointerId);
        refresh();
      },
      onLostPointerCapture(e: PointerEvent<HTMLElement>) {
        if (!contacts.has(e.pointerId)) return;
        contacts.up(e.pointerId);
        refresh();
      },
    };
  }

  function button(name: ButtonName, text: string, icon?: string) {
    const pressed = !!view.pressures[name] && mappedKey(name);
    return <button type="button" key={name} {...surface(name)} aria-pressed={pressed}
      className="vg-button">
      {icon ? <svg aria-hidden="true" viewBox="0 0 1024 1024" className="vg-icon" fill="currentColor"><path d={__PAD_ICONS__[icon]} /></svg> : text}
    </button>;
  }

  function stick(side: "Left" | "Right", position: Point) {
    const name = `${side}Stick` as const;
    return <>
      <div {...surface(name)} role="group" className="vg-stick" data-active={!!(position.x || position.y)}>
        <span style={{ transform: `translate(${position.x * 36}px, ${position.y * 36}px)` }}>{side[0]}</span>
      </div>
      {button(`${side}Thumb`, side[0] + "3")}
    </>;
  }

  const content = {
    leftTop: <>{button("LeftTrigger", "LT")}{button("LeftShoulder", "LB")}</>,
    rightTop: <>{button("RightShoulder", "RB")}{button("RightTrigger", "RT")}</>,
    leftStick: stick("Left", view.left),
    rightStick: stick("Right", view.right),
    dpad: <div {...surface("DPad")} role="group" className="vg-dpad">
      {directions.map((name, i) =>
        <span key={name} data-direction={name} data-active={!!view.pressures[name] && mappedKey(name)}
          data-unmapped={!mappedKey(name)} style={{ transform: `rotate(${i * 90}deg)` }}>
          <svg viewBox="0 0 24 24" width="24" height="24" fill="currentColor" aria-hidden="true"><path d="M12 5 21 16H3Z" /></svg>
        </span>
      )}
    </div>,
    face: <>{button("Y", "Y")}{button("X", "X")}{button("B", "B")}{button("A", "A")}</>,
    system: <>{button("View", "", "view")}{button("Nexus", "", "xbox")}{button("Menu", "", "menu")}</>,
  };

  function dragHandlers(group: Group) {
    if (!editing) return {};
    return {
      onPointerDown(e: PointerEvent<HTMLDivElement>) {
        if (drag.current || e.button !== 0) return;
        e.preventDefault();
        const p = layout.position(group);
        drag.current = { group, id: e.pointerId, dx: e.clientX - p.x, dy: e.clientY - p.y };
        e.currentTarget.setPointerCapture(e.pointerId);
      },
      onPointerMove(e: PointerEvent<HTMLDivElement>) {
        const d = drag.current;
        if (!d || d.id !== e.pointerId) return;
        const point = layout.relative(group, { x: e.clientX - d.dx, y: e.clientY - d.dy });
        setDragged({ [group]: point });
      },
      onPointerUp(e: PointerEvent<HTMLDivElement>) {
        const d = drag.current;
        if (!d || d.id !== e.pointerId) return;
        const point = layout.relative(group, { x: e.clientX - d.dx, y: e.clientY - d.dy });
        onLayout?.({ ...preferences.virtual_gamepad_layout, [group]: point });
        drag.current = undefined;
        setDragged({});
      },
      onLostPointerCapture(e: PointerEvent<HTMLDivElement>) {
        if (drag.current?.id === e.pointerId) {
          drag.current = undefined;
          setDragged({});
        }
      },
    };
  }

  return <div ref={root} className="virtual-gamepad" data-preview={preview} data-editing={editing}
    role="group" aria-label={t("pad_title")}
    onContextMenu={e => { e.preventDefault(); e.stopPropagation(); }}
    onClick={e => { e.preventDefault(); e.stopPropagation(); }}
    onDoubleClick={e => { e.preventDefault(); e.stopPropagation(); }}>
    {!editing && <div className="vg-tools" role="group" aria-label={t("tools")}>
      <button type="button" tabIndex={-1} data-pad-tool="hide" disabled={!!profileMode} title={t(visible ? "hide" : "show")}
        aria-label={t(visible ? "hide" : "show")} onMouseDown={e => e.preventDefault()}
        onClick={() => { reset(); post("hide", generation.current); }}>
        <svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" aria-hidden="true">
          {visible ? <path d="m3 3 18 18M9 5q7-2 13 7l-3 4M5 7l-3 5q5 8 14 6M10 10a3 3 0 0 0 4 4"/> :
            <><path d="M2 12Q12-3 22 12Q12 27 2 12Z"/><circle cx="12" cy="12" r="3"/></>}
        </svg>
      </button>
      <button type="button" tabIndex={-1} data-pad-tool="capture" disabled={preview || !!profileMode || capturing >= captureLimit}
        aria-label={t("capture")} aria-busy={capturing > 0} data-pending={capturing}
        title={t(preview ? "live_only" : "capture_hint")} onMouseDown={e => e.preventDefault()}
        onPointerDown={e => {
          if (preview || profileMode || e.button !== 0 || capturing >= captureLimit) return;
          e.preventDefault();
          post("capture", generation.current);
        }}
        onClick={e => { if (!preview && e.detail === 0 && capturing < captureLimit) post("capture", generation.current); }}>
        {capturing > 0 ? <span className="vg-sync" aria-hidden="true"/> : <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" aria-hidden="true">
          <path d="M3 6.5h4l2-3h6l2 3h4a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1H3a1 1 0 0 1-1-1v-12a1 1 0 0 1 1-1Z"/><circle cx="12" cy="13" r="4"/>
        </svg>}
        {capturing > 0 ? <span role="status">{t("copying")}{capturing > 1 ? " " + capturing : ""}</span> : t("capture")}
      </button>
      <button type="button" tabIndex={-1} data-pad-tool="account" disabled={preview || !consoleStream || !!profileMode || !!gameStage || (syncingCode && !showingCode)}
        aria-label={t(accountLabel)} aria-busy={!!accountStage || !!syncingCode}
        title={t(preview || !consoleStream ? "home_only" : showingCode ? "dismiss_code" : syncingCode ? "code_progress" : accountStage ? "cancel_hint" : "account_hint")}
        onMouseDown={e => e.preventDefault()} onClick={() => {
          if (preview || !consoleStream) return;
          if (showingCode) { post("dismissCode", generation.current); return; }
          reset();
          post(accountStage ? "cancelAccount" : "addAccount", generation.current);
        }}>
        {showingCode ? <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" aria-hidden="true">
          <path d="M6 6l12 12M6 18L18 6"/>
        </svg> : accountStage || syncingCode ? <span className="vg-sync" aria-hidden="true" /> :
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" aria-hidden="true">
            <circle cx="7.5" cy="12" r="5"/><path d="M12.5 12H22m-2 0v4m-4-4v3"/>
          </svg>}
        <span>{t(accountLabel)}</span>
      </button>
      <button type="button" tabIndex={-1} data-pad-tool="apex"
        disabled={preview || !consoleStream || !!profileMode || !!accountStage || !!showingCode || !!syncingCode ||
          capturing > 0 || (!!gameStage && !openingApex)}
        aria-label={openingApex ? t("cancel") : "APEX"} aria-busy={openingApex}
        title={t(preview || !consoleStream ? "home_only" : openingApex ? "cancel_hint" : "apex_hint")}
        onMouseDown={e => e.preventDefault()} onClick={() => {
          if (preview || !consoleStream) return;
          reset();
          post(openingApex ? "cancelGameQuit" : "apex",generation.current);
        }}>
        {openingApex ? <span className="vg-sync" aria-hidden="true" /> :
          <svg width="13" height="14" viewBox="0 0 14 16" aria-hidden="true"><path d="M2 2.2a1 1 0 0 1 1.5-.87l9 5.8a1 1 0 0 1 0 1.74l-9 5.8A1 1 0 0 1 2 13.8z" fill="currentColor"/></svg>}
        <span>{openingApex ? t("cancel") : "APEX"}</span>
      </button>
      <button type="button" tabIndex={-1} data-pad-tool="gameQuit"
        disabled={preview || openingApex || !consoleStream || !!profileMode || !!accountStage || showingCode || syncingCode || capturing > 0}
        aria-label={t(gameStage && !openingApex ? "cancel" : "game_quit")} aria-busy={!!gameStage && !openingApex}
        title={t(preview || !consoleStream ? "home_only" : gameStage && !openingApex ? "cancel_hint" : "game_quit_hint")}
        onMouseDown={e => e.preventDefault()} onClick={() => {
          if (preview || !consoleStream) return;
          reset();
          post(gameStage ? "cancelGameQuit" : "gameQuit", generation.current);
        }}>
        {gameStage && !openingApex ? <span className="vg-sync" aria-hidden="true" /> :
          <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.85" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
            <path d="M10 4H5a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h5M9 12h12m-5-5 5 5-5 5"/>
          </svg>}
        <span>{t(gameStage && !openingApex ? "cancel" : "game_quit")}</span>
      </button>
      {(["whitelist","logout"] as const).map(mode => {
        const busy = profileMode === mode;
        const confirming = mode === "logout" && !!logoutArmed && !busy;
        const text = busy ? "cancel" : confirming ? "confirm_logout" : mode;
        return <button key={mode} type="button" tabIndex={-1} data-pad-tool={mode}
          disabled={preview || !consoleStream || !!accountStage || !!gameStage || !!showingCode || !!syncingCode ||
            capturing > 0 || (!!profileMode && !busy)}
          aria-label={t(text)} aria-busy={busy} data-armed={confirming}
          title={t(preview || !consoleStream ? "home_only" : busy ? "cancel_hint" : mode === "whitelist" ? "whitelist_hint" : confirming ? "confirm_logout_hint" : "logout_hint")}
          onMouseDown={e => e.preventDefault()} onClick={() => {
            if (preview || !consoleStream) return;
            reset();
            post(busy ? "cancelProfiles" : mode, generation.current);
          }}>
          {busy ? <span className="vg-sync" aria-hidden="true"/> :
            <svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
              {confirming ? <path d="M12 3 2 21h20L12 3zm0 6v5m0 3v.3"/> : mode === "whitelist" ? <path d="M12 2c3 2.2 6 3 9 3.7V12c0 4.7-4 8-9 10-5-2-9-5.3-9-10V5.7C6 5 9 4.2 12 2ZM8 12l3 3 5-6"/> :
                <><circle cx="9" cy="7" r="4"/><path d="M2 21v-2c0-4 3.5-6 7-6 1.5 0 2.4.2 3.4.7M15.5 14.5l6 6m0-6-6 6"/></>}
            </svg>}
          <span>{t(text)}</span>
        </button>;
      })}
      <button type="button" tabIndex={-1} data-pad-tool="close" disabled={preview} data-armed={!!armed}
        title={t(preview ? "live_only" : "close_hint")} onMouseDown={e => e.preventDefault()}
        onClick={() => post("closeStream", generation.current)}>
        {!armed && <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeLinecap="round" strokeWidth="2" aria-hidden="true">
          <path d="M12 2v10M6.5 5.5a9 9 0 1 0 11 0"/>
        </svg>}
        {t(armed ? "confirm" : "close")}
      </button>
    </div>}
    {!preview && profileReview && <ProfileReview key={profileReview.nonce} proposal={profileReview}/>}
    {!preview && !showingCode && !profileReview && (notice || armed || logoutArmed || accountStage || gameStage || profileStage) &&
      <output className="vg-toast" role="status" data-warning={!!logoutArmed}>{logoutArmed ? t("confirm_logout_hint") : armed ? t("confirm_hint") :
        profileStage ? t(profileBot && profileStage === "reviewingProfiles" ? "botReview" : profileStage) :
        gameStage ? t(gameStage) : accountStage ? t(accountStage) : notice}</output>}
    {preview && !editing && <output className="vg-readout" data-active={!!readout}>
      {visible ? readout || t("pad_ready") : t("show_hint")}
    </output>}
    {visible && !profileReview && size.width > 0 && size.height > 0 && groups.map(group => {
      const { x, y } = layout.position(group);
      const [width, height] = groupSizes[group];
      return <div key={group} className="vg-group" data-group={group} {...dragHandlers(group)}
        style={{ left: x, top: y, width, height, opacity: editing ? 1 : preferences.virtual_gamepad_opacity,
          transform: `scale(${layout.scale})` }}>
        {content[group]}
      </div>;
    })}
  </div>;
}
