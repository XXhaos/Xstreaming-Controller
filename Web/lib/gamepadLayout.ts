export const groupSizes = {
  leftTop: [156, 44],
  rightTop: [156, 44],
  dpad: [162, 162],
  face: [166, 166],
  leftStick: [130, 178],
  rightStick: [130, 178],
  system: [178, 54],
} as const;

export type Group = keyof typeof groupSizes;
export type Point = { x: number; y: number };
export type Positions = Partial<Record<Group, Point>>;
export type Preset = "standard" | "raised" | "inset";
export type Preferences = {
  virtual_gamepad_enabled: boolean;
  virtual_gamepad_opacity: number;
  virtual_gamepad_scale: number;
  virtual_gamepad_position: Preset;
  virtual_gamepad_layout: Positions;
};

export const gamepadDefaults: Preferences = {
  virtual_gamepad_enabled: true,
  virtual_gamepad_opacity: 0.6,
  virtual_gamepad_scale: 1,
  virtual_gamepad_position: "standard",
  virtual_gamepad_layout: {},
};

export const groups = Object.keys(groupSizes) as Group[];

function clamp(value: number, low: number, high: number) {
  return Math.max(low, Math.min(high, value));
}

export function normalizePreferences(settings: Partial<Preferences>): Preferences {
  const position = settings.virtual_gamepad_position;
  const number = (n: number | undefined, min: number, max: number, fallback: number) =>
    typeof n === "number" && Number.isFinite(n) ? clamp(n, min, max) : fallback;
  const layout: Positions = {};
  for (const group of groups) {
    const point = settings.virtual_gamepad_layout?.[group];
    if (point && Number.isFinite(point.x) && Number.isFinite(point.y)) {
      layout[group] = { x: clamp(point.x, 0, 1), y: clamp(point.y, 0, 1) };
    }
  }
  return {
    virtual_gamepad_enabled: settings.virtual_gamepad_enabled ?? gamepadDefaults.virtual_gamepad_enabled,
    virtual_gamepad_opacity: number(settings.virtual_gamepad_opacity, 0.15, 1, gamepadDefaults.virtual_gamepad_opacity),
    virtual_gamepad_scale: number(settings.virtual_gamepad_scale, 0.65, 1.5, 1),
    virtual_gamepad_position: position === "raised" || position === "inset" ? position : "standard",
    virtual_gamepad_layout: layout,
  };
}

export function layoutFor(width: number, height: number, settings: Preferences) {
  const { virtual_gamepad_scale: scale, virtual_gamepad_position: preset, virtual_gamepad_layout: saved } = settings;
  const wide = width >= height * 1.18;
  const gap = Math.min(28, width * 0.025, height * 0.05);
  const top = Math.min(54, height * 0.16);
  const room = height - top - gap;
  const usable = width - gap * 2;
  const natural = Math.min(1.6, Math.max(0.78, Math.min(width / 1200, height / 680)));
  const s = Math.min(natural * scale, usable / (wide ? 842 : 364), room / (wide ? 318 : 502));
  const inset = preset === "inset" ? Math.min(width * 0.09, (usable - (wide ? 842 : 364) * s) / 2) : 0;
  const raise = preset === "raised" ? Math.min(height * 0.12, room - (wide ? 318 : 502) * s) : 0;
  const left = gap + inset;
  const right = width - left;
  const bottom = height - gap - raise;
  const defaults: Record<Group, Point> = {
    leftTop: { x: left, y: top + 4 * s },
    rightTop: { x: right - 156 * s, y: top + 4 * s },
    dpad: { x: left, y: bottom - (wide ? 164 : 356) * s },
    face: { x: right - 166 * s, y: bottom - (wide ? 166 : 358) * s },
    leftStick: { x: left + (wide ? 184 : 16) * s, y: bottom - (wide ? 244 : 178) * s },
    rightStick: { x: right - (wide ? 314 : 146) * s, y: bottom - (wide ? 200 : 178) * s },
    system: { x: (width - 178 * s) / 2, y: wide ? bottom - 54 * s : top + 70 * s },
  };

  // Persist fractions of the available travel, so resizing never hides a control.
  const limits = (name: Group) => ({
    x: Math.max(0, width - groupSizes[name][0] * s - 2 * gap),
    y: Math.max(0, room - groupSizes[name][1] * s),
  });
  function relative(name: Group, point: Point) {
    const range = limits(name);
    return {
      x: clamp((point.x - gap) / (range.x || 1), 0, 1),
      y: clamp((point.y - top) / (range.y || 1), 0, 1),
    };
  }
  function position(name: Group) {
    const p = saved[name];
    if (!p) return defaults[name];
    const range = limits(name);
    return { x: gap + p.x * range.x, y: top + p.y * range.y };
  }
  return { scale: s, position, relative };
}

export function normalizedStick(x: number, y: number): Point {
  const distance = Math.hypot(x, y);
  const deadZone = 0.06;
  if (distance <= deadZone) return { x: 0, y: 0 };
  const scale = Math.min(1, (distance - deadZone) / (1 - deadZone)) / distance;
  return { x: x * scale, y: y * scale };
}

export function dpadDirections(x: number, y: number) {
  if (Math.hypot(x, y) < 0.27) return [];
  const sector = Math.round(Math.atan2(y, x) * 4 / Math.PI);
  const result: ("DPadLeft" | "DPadRight" | "DPadUp" | "DPadDown")[] = [];
  if (Math.abs(sector) <= 1) result.push("DPadRight");
  if (Math.abs(sector) >= 3) result.push("DPadLeft");
  if (sector > 0 && sector < 4) result.push("DPadDown");
  if (sector < 0 && sector > -4) result.push("DPadUp");
  return result;
}
