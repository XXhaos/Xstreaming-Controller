import type { Preferences } from "./lib/gamepadLayout";
import type { Action } from "./lib/virtualKeyboard";

export type Phase = "missing" | "external" | "idle" | "starting" | "waiting" | "connecting" | "ready" | "paused" | "locked" | "unmapped" | "unsupported" | "error";

export type Model = {
  phase: Phase;
  keys: Partial<Record<Action, string>>;
  preferences: Preferences;
  resetId: number;
  native: boolean;
  lang: "zh" | "en";
};

declare global {
  interface Window {
    webkit?: { messageHandlers: { controller: { postMessage: (message: unknown) => void } } };
    controllerUpdate: (model: Model) => void;
    controllerReset: () => void;
    controllerMouseEnded?: () => void;
  }
}

export const post = (type: string, value: unknown = null) =>
  window.webkit?.messageHandlers.controller.postMessage({ type, value });

export let chinese = true;
export function setLanguage(lang: string) { chinese = lang === "zh"; }

const labels = {
  pad_title: ["虚拟手柄", "Virtual Gamepad"],
  pad_drag: ["拖动调整位置", "Drag to position"],
  pad_unbound: ["请在 XStreaming 的键盘映射中绑定此键", "Bind this control in XStreaming’s keyboard mapping"],
  pad_hold: ["锁定按键", "Hold"],
  pad_hold_hint: ["开启后依次点按可锁定多个键。再次点按可松开。", "Click several controls to hold them. Click again to release."],
  pad_release: ["全部松开", "Release all"],
  pad_ready: ["试按按钮或拖动摇杆", "Try a button or drag a stick"],
  hide: ["隐藏手柄，在菜单栏中重新显示", "Hide controls. Restore from the menu bar."],
};

export function t(key: keyof typeof labels) { return labels[key][chinese ? 0 : 1]; }
