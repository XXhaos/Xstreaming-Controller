import { useCallback, useEffect, useMemo, useRef, useState, type PointerEvent } from "react";
import { useTranslation } from "next-i18next";
import type xStreamingPlayer from "xstreaming-player";
import { GamepadContacts, type Surface } from "../lib/gamepadContacts";
import { groups, groupSizes, layoutFor, type Group, type Point, type Positions, type Preferences } from "../lib/gamepadLayout";
import { connectVirtualKeyboard, VirtualKeyboard, type ButtonName, type Mapping } from "../lib/virtualKeyboard";

type Props = {
  preferences: Preferences;
  mapping: Mapping;
  player?: xStreamingPlayer;
  editing?: boolean;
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

function LockIcon({ locked }: { locked: boolean }) {
  return <svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2" aria-hidden="true">
    <rect x="5" y="10" width="14" height="11" rx="3" />
    <path d={locked ? "M8 10V7a4 4 0 0 1 8 0v3" : "M8 10V7a4 4 0 0 1 8 0"} />
    <path d="M12 14v3" />
  </svg>;
}

export default function VirtualGamepad({ preferences, mapping, player, editing = false, onLayout }: Props) {
  const { t } = useTranslation("settings");
  const root = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  const [view, setView] = useState(idle);
  const [hold, setHold] = useState(false);
  const contacts = useMemo(() => new GamepadContacts(), []);
  const keyboard = useMemo(() => new VirtualKeyboard(mapping), [mapping]);
  const bridge = useRef<ReturnType<typeof connectVirtualKeyboard>>();
  const [dragged, setDragged] = useState<Positions>({});
  const drag = useRef<{ id: number; group: Group; dx: number; dy: number }>();
  const previous = useRef("");
  const [readout, setReadout] = useState("");
  const preview = !player;
  const layout = layoutFor(size.width, size.height, {
    ...preferences,
    virtual_gamepad_layout: { ...preferences.virtual_gamepad_layout, ...dragged },
  });

  const refresh = useCallback(() => {
    const current = contacts.snapshot();
    const signature = JSON.stringify(current.pressures);
    setView(current);
    if (previous.current === signature) return;
    previous.current = signature;
    const frame = keyboard.update(current.pressures);
    bridge.current?.write(frame, keyboard.active);
    if (preview) {
      const active = Object.entries(frame).filter(([name, value]) => name !== "GamepadIndex" && value);
      setReadout(active.map(([name, value]) => name.includes("Axis")
        ? name.replace("LeftThumb", "L ").replace("RightThumb", "R ").replace("Axis", "") + " " + value.toFixed(2)
        : name).join("  +  "));
    }
  }, [contacts, keyboard, preview]);

  const reset = useCallback(() => {
    drag.current = undefined;
    setDragged({});
    setHold(false);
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
    observer.observe(node);
    return () => observer.disconnect();
  }, [reset]);

  useEffect(() => {
    if (player) bridge.current = connectVirtualKeyboard(player);
    const onVisibility = () => { if (document.hidden) reset(); };
    const onLostPointer = (e: globalThis.PointerEvent) => {
      if (contacts.has(e.pointerId)) {
        contacts.up(e.pointerId, true);
        refresh();
      }
    };
    // Pointer capture normally delivers up to the control. Handle cancellation
    // and loss of the whole window independently, including pinned buttons.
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
      contacts.clear();
      previous.current = "";
      bridge.current?.dispose(keyboard.update({}));
      bridge.current = undefined;
    };
  }, [player, keyboard, reset, refresh, contacts]);

  useEffect(() => { reset(); }, [editing, reset]);

  function surface(name: Surface) {
    const isStick = name === "LeftStick" || name === "RightStick";
    const ordinary = !isStick && name !== "DPad";
    const key = ordinary ? keyboard.keys[name] : undefined;
    const label = name === "Nexus" ? "Xbox Guide" : name;
    const mapped = !ordinary || !!key;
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
        if (!mapped || (e.button !== 0 && e.button !== 2) || (isStick && e.button === 2)) return;
        e.currentTarget.setPointerCapture(e.pointerId);
        contacts.down(e.pointerId, name, coordinates(e, isStick), hold || e.button === 2);
        refresh();
      },
      onPointerMove(e: PointerEvent<HTMLElement>) {
        if (editing || !contacts.has(e.pointerId)) return;
        e.preventDefault();
        e.stopPropagation();
        if (e.pointerType === "mouse" && !(e.buttons & 3)) {
          contacts.up(e.pointerId, true);
        } else {
          contacts.move(e.pointerId, coordinates(e, isStick));
        }
        refresh();
      },
      onPointerUp(e: PointerEvent<HTMLElement>) {
        if (editing) return;
        e.preventDefault();
        e.stopPropagation();
        if (!contacts.has(e.pointerId)) return;
        const p = coordinates(e, isStick);
        contacts.up(e.pointerId, ordinary && (Math.abs(p.x) > 1 || Math.abs(p.y) > 1));
        refresh();
      },
      onLostPointerCapture(e: PointerEvent<HTMLElement>) {
        if (!contacts.has(e.pointerId)) return;
        contacts.up(e.pointerId, true);
        refresh();
      },
    };
  }

  function button(name: ButtonName, text: string, icon?: string) {
    const pressed = !!view.pressures[name] && !!keyboard.keys[name];
    return <button type="button" key={name} {...surface(name)} aria-pressed={pressed}
      className="vg-button" data-held={view.pinned.has(name)}>
      {icon ? <span className="vg-icon" style={{ maskImage: `url(/images/gamepad/${icon}.svg)` }} /> : text}
      {view.pinned.has(name) && <span className="vg-pin"><LockIcon locked /></span>}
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
        <span key={name} data-direction={name} data-active={!!view.pressures[name] && !!keyboard.keys[name]}
          data-held={view.pinned.has(name)} data-unmapped={!keyboard.keys[name]} style={{ transform: `rotate(${i * 90}deg)` }}>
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
        if (d?.id !== e.pointerId) return;
        const point = layout.relative(group, { x: e.clientX - d.dx, y: e.clientY - d.dy });
        setDragged({ [group]: point });
      },
      onPointerUp(e: PointerEvent<HTMLDivElement>) {
        const d = drag.current;
        if (d?.id !== e.pointerId) return;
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
    {!editing && <div className="vg-tools">
      <button type="button" tabIndex={-1} aria-pressed={hold} onMouseDown={e => e.preventDefault()}
        onClick={() => setHold(v => !v)} title={t("pad_hold_hint")} data-pad-tool="hold">
        <LockIcon locked={hold} />{t("pad_hold")}
      </button>
      {view.pinned.size > 0 && <button type="button" tabIndex={-1} data-pad-tool="release"
        onMouseDown={e => e.preventDefault()} onClick={reset}>{t("pad_release")} · {view.pinned.size}</button>}
    </div>}
    {preview && !editing && <output className="vg-readout" data-active={!!readout}>
      {readout || t("pad_ready")}
    </output>}
    {size.width > 0 && size.height > 0 && groups.map(group => {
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
