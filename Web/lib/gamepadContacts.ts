import { dpadDirections, normalizedStick, type Point } from "./gamepadLayout";
import { stickPressures, type Action, type ButtonName, type Pressures } from "./virtualKeyboard";

export type Surface = ButtonName | "DPad" | "LeftStick" | "RightStick";
type Contact = { surface: Surface; keys: ButtonName[]; stick?: Point };
const center = { x: 0, y: 0 };

export function outside(surface: Surface, point: Point) {
  const round = surface === "A" || surface === "B" || surface === "X" || surface === "Y" ||
    surface === "Nexus" || surface === "View" || surface === "Menu" || surface === "DPad";
  return round ? Math.hypot(point.x, point.y) > 1 : Math.abs(point.x) > 1 || Math.abs(point.y) > 1;
}

function hit(surface: Surface, point: Point): Contact {
  if (surface === "LeftStick" || surface === "RightStick") {
    return { surface, keys: [], stick: normalizedStick(point.x, point.y) };
  }
  const keys = surface === "DPad" ? dpadDirections(point.x, point.y) : [surface];
  return { surface, keys };
}

// Ownership is per pointer, including two pointers holding the same button.
export class GamepadContacts {
  private contacts = new Map<number, Contact>();

  has(id: number) { return this.contacts.has(id); }

  down(id: number, surface: Surface, point: Point) {
    this.contacts.delete(id);
    if (surface === "LeftStick" || surface === "RightStick") {
      for (const c of this.contacts.values()) if (c.surface === surface) return;
    }
    this.contacts.set(id, hit(surface, point));
  }

  move(id: number, point: Point) {
    const current = this.contacts.get(id);
    if (!current) return;
    if (current.stick) {
      this.contacts.set(id, hit(current.surface, point));
    } else if (outside(current.surface, point)) {
      this.up(id);
    } else if (current.surface === "DPad") {
      this.contacts.set(id, hit(current.surface, point));
    }
  }

  up(id: number) { this.contacts.delete(id); }

  clear() { this.contacts.clear(); }

  snapshot(available?: Partial<Record<Action, string>>) {
    const pressures: Pressures = {};
    let left = center, right = center;
    for (const contact of this.contacts.values()) {
      if (contact.surface === "LeftStick" && contact.stick) left = contact.stick;
      else if (contact.surface === "RightStick" && contact.stick) right = contact.stick;
      for (const key of contact.keys) pressures[key] = 1;
    }
    Object.assign(pressures, stickPressures("Left", left.x, left.y), stickPressures("Right", right.x, right.y));
    if (available) {
      // Incomplete maps must not light up or report missing directions.
      for (const name of Object.keys(pressures) as Action[]) {
        if (!available[name]) delete pressures[name];
      }
      left = { x: (pressures.LeftThumbXAxisMinus || 0) - (pressures.LeftThumbXAxisPlus || 0),
               y: (pressures.LeftThumbYAxisMinus || 0) - (pressures.LeftThumbYAxisPlus || 0) };
      right = { x: (pressures.RightThumbXAxisMinus || 0) - (pressures.RightThumbXAxisPlus || 0),
                y: (pressures.RightThumbYAxisMinus || 0) - (pressures.RightThumbYAxisPlus || 0) };
    }
    return { pressures, left, right };
  }
}
