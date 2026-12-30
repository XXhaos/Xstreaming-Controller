import type { Preferences } from "./lib/gamepadLayout";
import type { Action } from "./lib/virtualKeyboard";

export type Phase = "stopping" | "missing" | "external" | "idle" | "starting" | "waiting" | "connecting" | "ready" | "paused" | "locked" | "unmapped" | "unsupported" | "error";

export type Model = {
  phase: Phase;
  keys: Partial<Record<Action, string>>;
  preferences: Preferences;
  resetId: number;
  native: boolean;
  notice?: string;
  armed?: boolean;
  console?: boolean;
  showingCode?: boolean;
  syncingCode?: boolean;
  gameStage?: "finding_game" | "checking_exit";
  accountStage?: "check" | "preparing" | "guide" | "profile" | "picker" | "login";
  capturing?: number;
  captureLimit?: number;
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
  account: ["获取登录码", "Get sign-in code"],
  account_hint: ["打开“添加新用户”，将登录码复制到微信输入法剪贴板。不会发送 Bot 消息。", "Open Add new and copy the code with WeType. No bot message."],
  code_progress: ["同步登录码…", "Syncing code…"],
  dismiss_code: ["收起登录码", "Hide sign-in code"],
  home_only: ["仅用于 Xbox 主机串流", "Available during Xbox Remote Play"],
  cancel: ["停止操作", "Cancel"],
  cancel_hint: ["停止导航，将控制权交还给你", "Stop navigation and return control"],
  check: ["正在核对当前主机…", "Checking the current console…"],
  preparing: ["正在准备本机文字识别，首次使用可能需要一些时间…", "Preparing text recognition on this Mac. First use may take a moment…"],
  guide: ["正在查找“档案和系统”…", "Finding Profile & system…"],
  profile: ["正在查找“添加或切换”…", "Finding Add or switch…"],
  picker: ["正在查找“添加新用户”…", "Finding Add new…"],
  login: ["正在等待并核对 Xbox 登录码…", "Waiting for and checking the Xbox sign-in code…"],
  capture: ["截屏", "Capture"],
  copying: ["同步中", "Syncing"],
  capture_hint: ["截取游戏原图，通过微信输入法复制，并发送给已配对的 Telegram 私聊", "Copy the game frame via WeType and send the original to your paired Telegram chat"],
  game_quit: ["退出游戏", "Quit game"],
  game_quit_hint: ["退出正在运行的 Xbox 游戏，保留串流。未保存的进度可能丢失。", "Quit the running Xbox game and keep streaming. Unsaved progress may be lost."],
  finding_game: ["正在核对当前游戏和退出选项…", "Checking the running game and its Quit option…"],
  checking_exit: ["已选择退出，正在核对结果…", "Quit selected. Verifying the result…"],
  close: ["关闭", "Close"],
  close_hint: ["3 秒内点击两次，断开串流并退出 XStreaming", "Click twice within 3 seconds to disconnect and quit XStreaming"],
  confirm: ["确认关闭", "Confirm"],
  confirm_hint: ["3 秒内再点一次，断开串流并退出 XStreaming", "Click again within 3 seconds to disconnect and quit XStreaming"],
};

export function t(key: keyof typeof labels) { return labels[key][chinese ? 0 : 1]; }
