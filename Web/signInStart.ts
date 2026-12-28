// Only the optional, authenticated companion command may invoke this. Read the
// two buttons in each footer. Do not inspect names, server IDs or user data.
const startLabels = new Set([
  "Start stream", "开始串流", "開始串流", "Iniciando o stream",
  "Power on and stream", "Power on and start stream", "开机串流", "開機并串流", "Ligar e iniciar a transmissão",
]);
const chosen = new Set(["Auto-connect enabled", "快速连接已启用", "快速連接已啟用", "Conexão automática ativada"]);
const optional = new Set(["Enable auto-connect", "启用快速连接", "啟用快速連接", "Ativar conexão automática"]);
type Fiber = { return?: Fiber; alternate?: Fiber; memoizedProps?: {
  color?: string; fullWidth?: boolean; isDisabled?: boolean; children?: unknown; onPress?: () => void;
} };
const title = (el: Element) => el.textContent?.trim() ?? "";

function primaryAction(button: HTMLButtonElement) {
  const field = Object.keys(button).find(key => key.startsWith("__reactFiber$"));
  if (!field) return;
  let node = (button as unknown as Record<string, Fiber>)[field] as Fiber | undefined;
  // The primary HeroUI Button is the first enclosing onPress. Do not click
  // arbitrary DOM text, trigger the preference switch, or reimplement routing.
  for (let depth = 0; node && depth < 8; depth++, node = node.return) {
    for (const item of [node, node.alternate]) {
      const p = item?.memoizedProps;
      if (p?.color === "primary" && p.fullWidth === true && !p.isDisabled &&
          p.children === title(button) && typeof p.onPress === "function") return p.onPress;
    }
  }
}

export function startForSignIn(allowConfigured: boolean) {
  if (window.top !== window || location.protocol !== "app:" || location.hostname !== "." || location.port || !location.href.startsWith("app://./")) return "cancel";
  const page = /^\/(en|zh|zht|pt|jp)\/home\/?$/.exec(location.pathname);
  if (!page) return "cancel";
  // Invoked only on the managed home page for a pending owner request.
  // A background Electron window can still have a fully rendered list.
  if (document.pointerLockElement || document.querySelector('[role="dialog"], .loading, [aria-busy="true"]') ||
      document.activeElement?.closest('input, textarea, [role="textbox"], [contenteditable="true"]')) return "wait";
  const all = Array.from(document.querySelectorAll<HTMLButtonElement>("button"))
    .filter(b => startLabels.has(title(b)) && b.isConnected && b.getClientRects().length);
  if (!all.length) return "wait";
  // Every visible preference control must have a corresponding recognized
  // start button. Never fall back to the first recognizable console.
  const options = Array.from(document.querySelectorAll<HTMLButtonElement>("button")).filter(b =>
    b.isConnected && b.getClientRects().length && (chosen.has(title(b)) || optional.has(title(b))));
  if (options.length !== all.length) return "cancel";
  const cards = all.map(button => {
    const other = button.nextElementSibling;
    if (!other || other.tagName !== "BUTTON" || button.parentElement?.childElementCount !== 2) return null;
    const label = title(other);
    if (!chosen.has(label) && !optional.has(label)) return null;
    return { button, preferred: chosen.has(label) };
  });
  if (cards.some(card => card === null)) return "cancel";
  const preferred = cards.filter(c => c?.preferred);
  const selected = preferred.length === 1 ? preferred[0] : cards.length === 1 ? cards[0] : null;
  if (!selected) return "choose";
  // Give the app's own startup auto-connect first refusal.
  if (selected.preferred && !allowConfigured) return "configured";
  const target = selected.button;
  if (target.disabled || target.getAttribute("aria-disabled") === "true" || target.closest("[inert]")) return "wait";
  const run = primaryAction(target);
  if (!run) return "cancel";
  // Invoke the original action once. Do not edit the auto-connect preference.
  run();
  return "started";
}
