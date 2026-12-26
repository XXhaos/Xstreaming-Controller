import type xStreamingPlayer from "xstreaming-player";
import type { InputFrame } from "xstreaming-player/dist/Channel/Input";
import { VirtualKeyboard, type Mapping, type Pressures } from "./virtualKeyboard";

type Player = xStreamingPlayer;
type Context = {
  eligible: () => boolean;
  nativeState: () => InputFrame | undefined;
};

// Keep all default Web/Co-op polling and all player-owned packet creation.
// Native 0.3.4 normally skips the keyboard while a native snapshot is present.
// Use its own virtual-press gates only during a hold, polling that snapshot and
// the mapped keyboard together. No player methods or prototypes are replaced.
export function connectVirtualKeyboard(player: Player, context: Context) {
  const input = player.getChannelProcessor("input");
  const driver = player._inputDriver;
  const real = player._keyboardDriver;
  const mapping: Mapping = real._mouseKeyboardConfig;
  const keyboard = new VirtualKeyboard(mapping, real);
  let nativePoll: ReturnType<typeof setInterval> | undefined;
  let disposed = false;
  function mappingCurrent() {
    try {
      return player._keyboardDriver === real && player._inputDriver === driver &&
        keyboard.matches(real._mouseKeyboardConfig);
    } catch { return false; }
  }

  function snapshot() {
    if (input._state !== "connected" || player.getChannelProcessor("input") !== input) return;
    let physical: InputFrame | undefined;
    if (player._gamepad_kernal === "Native") physical = context.nativeState();
    else {
      // A selected gamepad slot can disappear between two polling ticks.
      // A stale slot must never stop the keyboard driver from releasing.
      try { physical = driver.requestStates().find((frame: InputFrame) => frame?.GamepadIndex === 0); }
      catch { physical = undefined; }
    }
    // Only 1P gets virtual input. Never queue references to a mutable keyboard
    // state. This preserves both edges of even a sub-poll click.
    const state = input.mergeState(physical, real.requestState(), undefined);
    input.queueGamepadState(state);
  }

  function stopNativePoll() {
    if (nativePoll === undefined) return;
    clearInterval(nativePoll);
    nativePoll = undefined;
    input._isVirtualButtonPressing = false;
    driver._isVirtualButtonPressing = false;
  }

  function release() {
    if (!keyboard.active) { stopNativePoll(); return; }
    try {
      keyboard.update({});
      if (player._keyboardDriver === real && player._inputDriver === driver) snapshot();
    } catch {
      keyboard.restore();
    } finally {
      stopNativePoll();
    }
  }

  function apply(pressures: Pressures) {
    try { return transition(pressures); }
    catch { release(); return false; }
  }

  function transition(pressures: Pressures) {
    if (disposed || !context.eligible() || !mappingCurrent()) { release(); return false; }
    if (!keyboard.active && player._gamepad_kernal === "Native" &&
        (driver._isVirtualButtonPressing || input._isVirtualButtonPressing)) return false;
    const wasActive = keyboard.active;
    keyboard.update(pressures);
    if (keyboard.active && player._gamepad_kernal === "Native" && nativePoll === undefined) {
      driver._isVirtualButtonPressing = input._isVirtualButtonPressing = true;
      nativePoll = setInterval(() => {
        try {
          if (!context.eligible() || !mappingCurrent()) { release(); return; }
          snapshot();
        } catch { release(); }
      }, Math.max(4, 1000 / (player._polling_rate || 250)));
    }
    if (!keyboard.active) stopNativePoll();
    if (wasActive || keyboard.active) snapshot();
    return true;
  }

  return {
    keys: keyboard.keys, apply, release, mappingCurrent,
    physicalChanged: (key: string) => {
      try { if (keyboard.active) keyboard.physicalChanged(key); }
      catch { release(); }
    },
    dispose() { disposed = true; release(); stopNativePoll(); },
  };
}
