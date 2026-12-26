import { dpadDirections, normalizedStick, type Point } from "./gamepadLayout";
import { stickPressures, type ButtonName, type Pressures } from "./virtualKeyboard";

export type Surface = ButtonName | "DPad" | "LeftStick" | "RightStick";
type Contact = { surface: Surface; keys: ButtonName[]; stick?: Point; pin: boolean };
const directions: ButtonName[] = ["DPadUp", "DPadDown", "DPadLeft", "DPadRight"];
const center = { x: 0, y: 0 };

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
    if (current.stick || current.surface === "DPad") {
      this.contacts.set(id, hit(current.surface, point, current.pin));
    } else if (Math.abs(point.x) > 1 || Math.abs(point.y) > 1) {
      this.up(id, true);
    }
  }

  up(id: number, cancelled = false) {
    const contact = this.contacts.get(id);
    if (!contact) return;
    if (!cancelled && contact.pin) for (const key of contact.keys) this.pinned.add(key);
    this.contacts.delete(id);
  }

  clear() {
    this.contacts.clear();
    this.pinned.clear();
  }

  snapshot() {
    const pressures: Pressures = {};
    for (const key of this.pinned) pressures[key] = 1;
    let left = center, right = center;
    for (const contact of this.contacts.values()) {
      if (contact.surface === "LeftStick") left = contact.stick;
      else if (contact.surface === "RightStick") right = contact.stick;
      for (const key of contact.keys) pressures[key] = 1;
    }
    Object.assign(pressures, stickPressures("Left", left.x, left.y), stickPressures("Right", right.x, right.y));
    return { pressures, left, right, pinned: new Set(this.pinned) };
  }
}
