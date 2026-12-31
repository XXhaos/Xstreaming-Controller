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
  logoutArmed?: boolean;
  console?: boolean;
  showingCode?: boolean;
  syncingCode?: boolean;
  profileMode?: "whitelist" | "logout";
  profileStage?: "openingSettings" | "readingProfiles" | "reviewingProfiles" | "verifyingProfiles" | "removingProfiles";
  profileBot?: boolean;
  profileReview?: {nonce: string; mode:"whitelist"; tags:string[]; keep:number[]; stale:boolean};
  gameStage?: "finding_game" | "checking_exit" | "apex_finding" | "apex_library" | "apex_opening" | "signing_out_apex" | "rechecking_apex";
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
  capture_hint: ["通过微信输入法复制游戏原图，向已配对的 Telegram 私聊发送照片", "Copy the original via WeType and send a photo to your paired Telegram chat"],
  whitelist: ["白名单","Whitelist"],
  logout: ["退出登录","Remove profiles"],
  whitelist_hint: ["选择需要保留的 Xbox 账号。保存名单不会移除账号。","Choose Xbox profiles to protect. Saving never removes profiles."],
  logout_hint: ["3 秒内点两次，从这台 Xbox 移除所有非白名单账号","Click twice within 3 seconds to remove all unprotected profiles from this Xbox"],
  confirm_logout: ["确认移除","Remove now"],
  confirm_logout_hint: ["3 秒内再点一次，将从这台 Xbox 移除所有非白名单账号。下次需重新登录，未同步的进度可能丢失。","Click again within 3 seconds to remove all unprotected profiles from this Xbox. Sign-in will be required again. Unsynced progress may be lost."],
  openingSettings: ["正在打开主机的账户设置…","Opening Xbox account settings…"],
  readingProfiles: ["正在逐个核对完整 Xbox ID…","Checking each full gamertag…"],
  reviewingProfiles: ["请核对账号名单","Review the profiles"],
  botReview: ["请在 Telegram 私聊中确认名单…","Review the profiles in your private Telegram chat…"],
  verifyingProfiles: ["正在复核主机和名单…","Rechecking the console and profiles…"],
  removingProfiles: ["正在逐个移除并复核账号…","Removing and verifying each profile…"],
  apex_hint: ["打开已安装的 Apex Legends，不自动选择账号或开始对局","Open the installed Apex Legends game without signing in or entering a match"],
  apex_finding: ["正在查找 Apex Legends…","Looking for Apex Legends…"],
  apex_library: ["正在游戏库查找 Apex Legends…","Looking in installed games…"],
  apex_opening: ["正在确认 Apex Legends 已启动…","Checking that Apex Legends has opened…"],
  signing_out_apex: ["正在返回 Apex 并核对游戏内登出…","Returning to Apex to verify sign-out…"],
  rechecking_apex: ["已确认登出，正在核对 Apex 退出菜单…","Sign-out verified. Checking the Apex Quit menu…"],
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
