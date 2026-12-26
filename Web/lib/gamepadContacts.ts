import { dpadDirections, normalizedStick, type Point } from "./gamepadLayout";
import { stickPressures, type Action, type ButtonName, type Pressures } from "./virtualKeyboard";

export type Surface = ButtonName | "DPad" | "LeftStick" | "RightStick";
type Contact = { surface: Surface; keys: ButtonName[]; stick?: Point; pin: boolean };
const directions: ButtonName[] = ["DPadUp", "DPadDown", "DPadLeft", "DPadRight"];
const center = { x: 0, y: 0 };

export function outside(surface: Surface, point: Point) {
  const round = surface === "A" || surface === "B" || surface === "X" || surface === "Y" ||
    surface === "Nexus" || surface === "View" || surface === "Menu" || surface === "DPad";
  return round ? Math.hypot(point.x, point.y) > 1 : Math.abs(point.x) > 1 || Math.abs(point.y) > 1;
}

function hit(surface: Surface, point: Point, pin: boolean): Contact {
  if (surface === "LeftStick" || surface === "RightStick") {
    return { surface, keys: [], stick: normalizedStick(point.x, point.y), pin: false };
  }
  const keys = surface === "DPad" ? dpadDirections(point.x, point.y) : [surface];
  return { surface, keys, pin };
}

// Ownership is per pointer, including two pointers holding the same button.
// A mouse can pin several buttons, then use its primary drag for either stick.
export class GamepadContacts {
  private contacts = new Map<number, Contact>();
  private pinned = new Set<ButtonName>();

  has(id: number) { return this.contacts.has(id); }

  down(id: number, surface: Surface, point: Point, pin: boolean) {
    this.contacts.delete(id);
    if (surface === "LeftStick" || surface === "RightStick") {
      for (const c of this.contacts.values()) if (c.surface === surface) return;
    }
    const contact = hit(surface, point, pin);
    if (contact.keys.length && contact.keys.every(key => this.pinned.has(key))) contact.pin = false;
    for (const key of surface === "DPad" ? directions : contact.keys) this.pinned.delete(key);
    this.contacts.set(id, contact);
  }

  move(id: number, point: Point) {
    const current = this.contacts.get(id);
    if (!current) return;
    if (current.stick) {
      this.contacts.set(id, hit(current.surface, point, current.pin));
    } else if (outside(current.surface, point)) {
      this.up(id, true);
    } else if (current.surface === "DPad") {
      this.contacts.set(id, hit(current.surface, point, current.pin));
    }
  }

  up(id: number, cancelled = false) {
    const contact = this.contacts.get(id);
    if (!contact) return;
    if (!cancelled && contact.pin) for (const key of contact.keys) this.pinned.add(key);
    this.contacts.delete(id);
  }

  releasePointers() { this.contacts.clear(); }

  clear() {
    this.contacts.clear();
    this.pinned.clear();
  }

  snapshot(available?: Partial<Record<Action, string>>) {
    const pressures: Pressures = {};
    for (const key of this.pinned) pressures[key] = 1;
    let left = center, right = center;
    for (const contact of this.contacts.values()) {
      if (contact.surface === "LeftStick" && contact.stick) left = contact.stick;
      else if (contact.surface === "RightStick" && contact.stick) right = contact.stick;
      for (const key of contact.keys) pressures[key] = 1;
    }
    Object.assign(pressures, stickPressures("Left", left.x, left.y), stickPressures("Right", right.x, right.y));
    const pinned = new Set(this.pinned);
    if (available) {
      // Incomplete maps must not light up, latch or report missing directions.
      for (const name of Object.keys(pressures) as Action[]) {
        if (!available[name]) delete pressures[name];
      }
      for (const name of pinned) if (!available[name]) pinned.delete(name);
      left = { x: (pressures.LeftThumbXAxisMinus || 0) - (pressures.LeftThumbXAxisPlus || 0),
               y: (pressures.LeftThumbYAxisMinus || 0) - (pressures.LeftThumbYAxisPlus || 0) };
      right = { x: (pressures.RightThumbXAxisMinus || 0) - (pressures.RightThumbXAxisPlus || 0),
                y: (pressures.RightThumbYAxisMinus || 0) - (pressures.RightThumbYAxisPlus || 0) };
    }
    return { pressures, left, right, pinned };
  }
}
