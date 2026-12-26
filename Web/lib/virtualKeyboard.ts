import type KeyboardDriver from "xstreaming-player/dist/Driver/Keyboard";
import type { InputFrame } from "xstreaming-player/dist/Channel/Input";

export const buttons = [
  "DPadUp", "DPadDown", "DPadLeft", "DPadRight", "A", "B", "X", "Y",
  "View", "Menu", "Nexus", "LeftShoulder", "RightShoulder",
  "LeftTrigger", "RightTrigger", "LeftThumb", "RightThumb",
] as const;

export const axes = ["LeftThumbXAxis", "LeftThumbYAxis", "RightThumbXAxis", "RightThumbYAxis"] as const;
type Axis = typeof axes[number];
export type ButtonName = typeof buttons[number];
export type Action = ButtonName | `${Axis}${"Plus" | "Minus"}`;
export type Mapping = Record<string, string>;
export type Pressures = Partial<Record<Action, number>>;
export const actions: Action[] = [...buttons, ...axes.flatMap(axis =>
  [`${axis}Plus`, `${axis}Minus`] as const
)];

export function keysByAction(mapping: Mapping) {
  const result: Partial<Record<Action, string>> = {};
  for (const [key, action] of Object.entries(mapping || {})) {
    if (key && key.length <= 64 && !/[\x00-\x1f\x7f]/.test(key) && actions.includes(action as Action)) result[action as Action] = key;
  }
  return result;
}

// Player 0.3.4 maps Plus to left/up and Minus to right/down. The installed
// keyboard driver determines the sign. We scale its digital result below.
export function stickPressures(side: "Left" | "Right", x: number, y: number): Pressures {
  const result: Pressures = {};
  for (const [axis, amount] of [["X", x], ["Y", y]] as const) {
    if (amount) result[`${side}Thumb${axis}Axis${amount < 0 ? "Plus" : "Minus"}`] = Math.abs(amount);
  }
  return result;
}

function field(action: Action) {
  return action.replace(/(Plus|Minus)$/, "") as keyof InputFrame;
}

// Runs only inside the selected, connected XStreaming renderer. No key event
// is posted to the DOM, AppKit, a hardware device or the system event queue.
export class VirtualKeyboard {
  readonly keys: ReturnType<typeof keysByAction>;
  private driver: KeyboardDriver;
  private held = new Map<Action, number>();
  private physical = new Map<keyof InputFrame, number>();
  private state: InputFrame;

  constructor(mapping: Mapping, driver: KeyboardDriver) {
    this.keys = keysByAction(mapping);
    this.driver = driver;
    this.state = driver.requestState();
  }

  matches(mapping: Mapping) {
    const next = keysByAction(mapping);
    return this.driver.requestState() === this.state &&
      actions.every(action => this.keys[action] === next[action]);
  }

  private press(action: Action, amount: number) {
    const target = field(action);
    const key = this.keys[action]!;
    if ((this.driver._mouseKeyboardConfig as unknown as Mapping)?.[key] !== action) return;
    const state = this.state;
    if (!this.physical.has(target)) this.physical.set(target, state[target]);
    this.driver.onKeyDown({ key });
    if (target !== action) state[target] *= amount;
    const existing = this.physical.get(target) || 0;
    if (Math.abs(existing) > Math.abs(state[target])) state[target] = existing;
  }

  // Called after the app's real keyboard listener. Only an overlapping control
  // matters. No physical keys are recorded, forwarded or logged.
  physicalChanged(key: string) {
    const action = (this.driver._mouseKeyboardConfig as unknown as Mapping)?.[key] as Action;
    if (!actions.includes(action)) return;
    const target = field(action);
    if (!this.physical.has(target)) return;
    if (this.driver.requestState() !== this.state) return;
    this.physical.set(target, this.state[target]);
    for (const [held, amount] of this.held) {
      if (field(held) === target) this.press(held, amount);
    }
  }

  update(pressures: Pressures): InputFrame {
    try {
      return this.transition(pressures);
    } catch (error) {
      // A driver may fail after mutating a field. Always restore every field
      // we touched, including a partially processed multi-button transition.
      this.restore();
      throw error;
    }
  }

  restore() {
    for (const [target, value] of this.physical) this.state[target] = value;
    this.physical.clear();
    this.held.clear();
  }

  private transition(pressures: Pressures): InputFrame {
    const next = new Map<Action, number>();
    for (const action of actions) {
      const amount = pressures[action];
      if (this.keys[action] && typeof amount === "number" && Number.isFinite(amount) && amount > 0) {
        next.set(action, Math.min(1, amount));
      }
    }
    for (const action of this.held.keys()) {
      if (next.has(action)) continue;
      const target = field(action);
      // The same key can have a new meaning after a live remap. Never
      // release an unrelated action when retiring the previous binding.
      const key = this.keys[action]!;
      if (this.driver.requestState() === this.state &&
          (this.driver._mouseKeyboardConfig as unknown as Mapping)?.[key] === action) {
        this.driver.onKeyUp({ key });
      }
      this.state[target] = this.physical.get(target) || 0;
      this.physical.delete(target);
    }
    for (const [action, amount] of next) {
      if (this.held.get(action) !== amount) this.press(action, amount);
    }
    this.held = next;
    return { ...this.state };
  }

  get active() { return this.held.size > 0; }
}
