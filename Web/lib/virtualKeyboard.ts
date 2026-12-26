import KeyboardDriver, { type MouseKeyboardConfig } from "xstreaming-player/dist/Driver/Keyboard";
import type { InputFrame } from "xstreaming-player/dist/Channel/Input";
import type xStreamingPlayer from "xstreaming-player";

export const buttons = [
  "DPadUp", "DPadDown", "DPadLeft", "DPadRight", "A", "B", "X", "Y",
  "View", "Menu", "Nexus", "LeftShoulder", "RightShoulder",
  "LeftTrigger", "RightTrigger", "LeftThumb", "RightThumb",
] as const;

const axes = ["LeftThumbXAxis", "LeftThumbYAxis", "RightThumbXAxis", "RightThumbYAxis"] as const;
type Axis = typeof axes[number];
export type ButtonName = typeof buttons[number];
export type Action = ButtonName | `${Axis}${"Plus" | "Minus"}`;
export type Mapping = Record<string, string>;
export type Pressures = Partial<Record<Action, number>>;
export const actions: Action[] = [...buttons, ...axes.flatMap(axis =>
  [`${axis}Plus`, `${axis}Minus`] as const
)];

// The keyboard editor displays the last alias if several keys map to one action.
export function keysByAction(mapping: Mapping) {
  const result: Partial<Record<Action, string>> = {};
  for (const [key, action] of Object.entries(mapping || {})) {
    if (key && actions.includes(action as Action)) result[action as Action] = key;
  }
  return result;
}

// In player 0.3.4 "Plus" means the negative screen direction (left/up).
// Let KeyboardDriver decide the sign. Only the magnitude is analog.
export function stickPressures(side: "Left" | "Right", x: number, y: number): Pressures {
  const result: Pressures = {};
  for (const [axis, amount] of [["X", x], ["Y", y]] as const) {
    if (amount) result[`${side}Thumb${axis}Axis${amount < 0 ? "Plus" : "Minus"}`] = Math.abs(amount);
  }
  return result;
}

export class VirtualKeyboard {
  readonly keys: ReturnType<typeof keysByAction>;
  private driver: KeyboardDriver;
  private held = new Set<Action>();

  constructor(mapping: Mapping) {
    this.keys = keysByAction(mapping);
    // The shipped driver's runtime constructor accepts the same flat map as
    // stream.tsx. Never call start(): this instance has no window listeners.
    this.driver = new KeyboardDriver({ ...mapping } as unknown as MouseKeyboardConfig);
  }

  update(pressures: Pressures): InputFrame {
    const next = new Set(actions.filter(action => this.keys[action] && pressures[action] > 0));
    // Release before pressing the opposite direction on a shared axis.
    for (const action of this.held) {
      if (!next.has(action)) this.driver.onKeyUp({ key: this.keys[action] });
    }
    for (const action of next) {
      if (!this.held.has(action)) this.driver.onKeyDown({ key: this.keys[action] });
    }
    this.held = next;

    const state = { ...this.driver.requestState() };
    for (const axis of axes) {
      const magnitude = pressures[`${axis}Plus`] || pressures[`${axis}Minus`] || 0;
      state[axis] *= Math.min(1, magnitude);
    }
    return state;
  }

  get active() {
    return this.held.size > 0;
  }
}

// Web, Native and the keyboard-only fallback all converge on this per-session
// queue. A separate mapped keyboard preserves real keys held across a click.
// Keep the player's polling, packet encoding and 2P frames untouched.
export function connectVirtualKeyboard(player: xStreamingPlayer) {
  const channel = player.getChannelProcessor("input");
  const original = channel.queueGamepadState;
  let virtual: InputFrame | undefined;
  let disposed = false;

  const enqueue = (state: InputFrame) => {
    if (!virtual || !state || state.GamepadIndex > 0) return original.call(channel, state);
    return original.call(channel, channel.mergeState(state, virtual, undefined));
  };

  function write(state: InputFrame, active: boolean) {
    if (disposed || (!active && !virtual)) return;
    const previous = virtual;
    virtual = active ? state : undefined;
    if (active && !previous) channel.queueGamepadState = enqueue;
    if (!active && channel.queueGamepadState === enqueue) channel.queueGamepadState = original;
    if (player.getChannelProcessor("input") !== channel || channel._state !== "connected") return;

    // Capture every edge, including down/up between two polls. The stock
    // pressButtonStart/End API queues one mutable shadow object instead.
    const physical = player._gamepad_kernal === "Native"
      ? window.gpState
      : player._inputDriver.requestStates()[0];
    const keyboard = player._config.input_legacykeyboard
      ? player._keyboardDriver.requestState() : undefined;
    const base = keyboard ? channel.mergeState(physical, keyboard, undefined) : physical;
    if (base) enqueue({ ...base });
    else original.call(channel, { ...state });
  }

  return {
    write,
    dispose(neutral: InputFrame) {
      write(neutral, false);
      disposed = true;
    },
  };
}
