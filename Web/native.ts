import type { Preferences } from "./lib/gamepadLayout";
import type { Action } from "./lib/virtualKeyboard";

export type Phase = "choosing" | "searching" | "stopping" | "missing" | "external" | "idle" | "starting" | "waiting" | "connecting" | "ready" | "paused" | "locked" | "unmapped" | "unsupported" | "error";

export type Model = {
  phase: Phase;
  keys: Partial<Record<Action, string>>;
  preferences: Preferences;
  resetId: number;
  native: boolean;
  notice?: string;
  armed?: boolean;
  capturing?: boolean;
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
  tools: ["串流工具", "Stream tools"],
  pad_ready: ["试按按钮或拖动摇杆", "Try a button or drag a stick"],
  hide: ["隐藏手柄", "Hide controls"],
  show: ["显示手柄", "Show controls"],
  show_hint: ["点击上方眼睛显示手柄", "Click the eye to show the controls"],
  live_only: ["串流时可用", "Available while streaming"],
  capture: ["截屏", "Capture"],
  copying: ["处理中", "Working"],
  capture_hint: ["切换到微信输入法，将纯游戏画面复制到剪贴板，再恢复原输入法", "Copy the game frame using WeType, then restore the previous input source"],
  close: ["关闭", "Close"],
  close_hint: ["3 秒内点击两次，断开串流并退出 XStreaming", "Click twice within 3 seconds to disconnect and quit XStreaming"],
  confirm: ["确认关闭", "Confirm"],
  confirm_hint: ["3 秒内再点一次，断开串流并退出 XStreaming", "Click again within 3 seconds to disconnect and quit XStreaming"],
};

export function t(key: keyof typeof labels) { return labels[key][chinese ? 0 : 1]; }
