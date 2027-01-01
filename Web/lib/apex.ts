import type { ButtonName } from "./virtualKeyboard";

// The Xbox titleinfo event on Series S reports this game, independently
// of the visible language. No console, gamertag or user identifier is used.
export const apexTitle = 175227487;
export const apexKeys: ButtonName[] = [
  "Nexus", "DPadDown", "DPadUp", "Menu", "B", "A", "A", "A",
  "DPadRight", "DPadRight", "DPadDown", "DPadLeft", "A", "A",
  "B", "A", "Menu", "View", "A", "Nexus", "B", "B",
];

type Phase = "start" | "tabClosed" | "guide" | "inspect" | "tile" | "library" | "all" | "grid" | "opening" | "playing" |
  "exit" | "back" | "resumed" | "menu" | "view" | "confirmed" | "verified";

/** A launch and a quit are disjoint even though they share a player.
 * Each transition is consumed before the driver sees the button. There is
 * no generic select action and no way for a launch to grant Quit. */
export class ApexGate {
  phase: Phase;
  readonly launch: boolean;
  constructor(launch: boolean) { this.launch = launch; this.phase = launch ? "start" : "exit"; }

  get canInspectGame() { return this.phase === "exit" || this.phase === "verified"; }
  get switched() { return ["opening","playing","resumed","menu","view","confirmed","verified"].includes(this.phase); }
  next(index: number, row: number, options: boolean, title: number | undefined): Phase | undefined {
    const p = this.phase;
    if (!Number.isInteger(index) || !Number.isInteger(row)) return;
    if (title && title !== apexTitle) return;
    if (this.launch) {
      const guide = p === "guide" || p === "start";
      switch (index) {
        case 0: if ((p === "start" || p === "tabClosed") && row === 0) return "guide"; break;
        case 20: if (p === "start" && row >= 130 && row <= 625) return "guide"; break;
        case 21: if (p === "start" && row >= 85 && row <= 660) return "tabClosed"; break;
        case 1: case 2: if (guide && row >= 120 && row <= 585) return "guide"; break;
        case 3: if (guide && row >= 300 && row <= 570) return "inspect"; break;
        case 4: if (p === "inspect" && row >= 150 && row <= 540) return "tile"; break;
        case 5: if (p === "tile" && row >= 300 && row <= 570) return "opening"; break;
        case 6: if (guide && Math.abs(row-229) < 9) return "library"; break;
        case 7: if (p === "library" && row === 94) return "all"; break;
        case 8: if (p === "all" && row === 146) return "grid"; break;
        case 9: case 10: case 11: if (p === "grid" && row >= 195 && row <= 635) return "grid"; break;
        case 12: if (p === "grid" && row >= 195 && row <= 635) return "opening"; break;
        case 13: if (p === "opening" && row === 613) return "playing"; break;
      }
    } else {
      switch (index) {
        case 14: if (p === "exit" && options && row >= 150 && row <= 540) return "back"; break;
        case 15: if (p === "back" && row >= 300 && row <= 570) return "resumed"; break;
        case 16: if (p === "resumed" && title === apexTitle && row === 0) return "menu"; break;
        case 17: if ((p === "menu" || p === "resumed") && title === apexTitle && row === 0) return "view"; break;
        case 18: if (p === "view" && title === apexTitle && row === 360) return "confirmed"; break;
        case 19: if ((p === "confirmed" || p === "resumed" || p === "view" || p === "menu") &&
            title === apexTitle && row === 0) return "verified"; break;
      }
    }
  }
}

// Recheck the relevant area of the current decoded frame just before
// sending a button. Avoid the live lobby animation behind static prompts.
export function sameApexFrame(a: Uint8ClampedArray | undefined, b: Uint8ClampedArray | undefined,
                             index: number, row: number) {
  if (!a || !b || a.length !== 320*180*4 || a.length !== b.length) return false;
  function stable(x: number, y: number, w: number, h: number, budget = .014) {
    let change = 0;
    for (let j=y;j<y+h;j++) for (let i=x;i<x+w;i++) {
      const k = 4 * (j*320+i);
      if (Math.abs(a![k]-b![k])+Math.abs(a![k+1]-b![k+1])+Math.abs(a![k+2]-b![k+2]) > 102 &&
          ++change > w*h*budget) return false;
    }
    return true;
  }
  if (index === 0 || index === 19) return true;
  if (index === 4 || index === 14) return stable(122,45,76,83);
  if (index === 7) return stable(26,16,89,22);
  if (index === 8) return stable(2,30,97,18);
  if (index >= 9 && index <= 12) return stable(86,Math.min(140,Math.max(47,(row>>2)-19)),218,39,.006);
  if (index === 13) return stable(10,142,65,22) && stable(10,16,68,13,.025);
  if (index === 16) return stable(0,0,320,25,.14);
  if (index === 17) return stable(6,148,308,30,.07) && stable(107,54,106,73,.08);
  if (index === 18) return stable(82,57,156,69,.026);
  return stable(15,Math.max(18,(row>>2)-10),86,20);
}
