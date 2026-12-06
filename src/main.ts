import { device } from "@shared/device";
import { loadValues } from "@shared/settings";
import manifest from "./appmeta/manifest.json";

// Visualiseur pixel: a retro spectrum analyser on the 72x16 front display.
//
// The BUSY Bar has no microphone and its API says nothing about what the computer plays, so the sound comes from a
// small companion on the PC (companion/busybar-audio.ps1). It listens to the PC's speakers, cuts the sound into 18
// bands and streams them, with the title of the track, over one long HTTP response. Without the companion the app
// plays a convincing demo beat, so it is never a blank screen.

const APP = manifest.id;

const W = 72;
const H = 16;
const BARS = 18; // 18 bars of 3 px + 1 px gap = 72 px
const FRAME_MS = 66; // about 15 frames a second
const RETRY_MS = 5000; // how often to look for the companion again
const STALE_MS = 1500; // no data for that long: the companion is gone

type Style = "retro" | "solid" | "mirror" | "fire" | "rainbow";
const STYLES: Style[] = ["retro", "solid", "mirror", "fire", "rainbow"];
const STYLE_NAMES: Record<Style, string> = {
  retro: "Retro LED",
  solid: "Plein",
  mirror: "Miroir",
  fire: "Feu",
  rainbow: "Arc-en-ciel",
};

// ---------- State ----------

const target: number[] = []; // levels 0..16 the source asks for
const shown: number[] = []; // levels on screen (fall slowly)
const peak: number[] = []; // peak caps
const hold: number[] = []; // frames a peak stays up
for (let i = 0; i < BARS; i++) {
  target.push(0);
  shown.push(0);
  peak.push(0);
  hold.push(0);
}

let style: Style = "retro";
let companionAddr = "127.0.0.1:8765";
let forceDemo = false;
let connected = false;
let lastData = 0;
let title = "";
let artist = "";
let playState = "";
let stopped = false;
let titleUntil = 0; // the front shows the title until this time (OK button)

const report = (err: unknown) =>
  console.error(`${APP}: ${err instanceof Error ? err.message : String(err)}`);

// ---------- Palettes and the frame as an XPM bitmap ----------

type Palette = Record<string, string>;

const PALETTES: Record<Style, Palette> = {
  // lit and unlit LEDs, like a 90s hi-fi
  retro: { ".": "#000000", g: "#20E040", y: "#F0D020", r: "#FF3020", G: "#06260C", Y: "#2A2406", R: "#2E0A06", w: "#FFFFFF" },
  solid: { ".": "#000000", "1": "#10A040", "2": "#20C040", "3": "#40E040", "4": "#90F030", "5": "#E0E020", "6": "#FFA020", "7": "#FF4020", w: "#FFFFFF" },
  mirror: { ".": "#000000", "1": "#30F0FF", "2": "#40C0FF", "3": "#6090FF", "4": "#9060FF", "5": "#C040F0", "6": "#F030C0", w: "#FFFFFF" },
  fire: { ".": "#000000", "1": "#600000", "2": "#A00800", "3": "#E02000", "4": "#FF5000", "5": "#FF8800", "6": "#FFC020", "7": "#FFF080", w: "#FFB040" },
  rainbow: { ".": "#000000", w: "#FFFFFF" },
};
const RAINBOW_KEYS = "abcdefghijklmnopqr"; // one hue per bar
for (let b = 0; b < BARS; b++) PALETTES.rainbow[RAINBOW_KEYS[b]] = hue(b / BARS);

function hue(t: number): string {
  const h = t * 6;
  const x = (n: number) => Math.round(Math.max(0, Math.min(1, n)) * 255);
  const r = x(Math.abs(h - 3) - 1);
  const g = x(2 - Math.abs(h - 2));
  const bl = x(2 - Math.abs(h - 4));
  return "#" + [r, g, bl].map((v) => (v < 16 ? "0" : "") + v.toString(16)).join("").toUpperCase();
}

/** The symbol of one pixel: bar b, row h counted from the bottom (0..15). */
function pixel(b: number, h: number): string {
  const lvl = shown[b];
  const pk = peak[b];
  switch (style) {
    case "retro": {
      // 8 LEDs of 1 px with a 1 px gap; LED s sits on row 2s.
      if (h % 2 === 1) return ".";
      const s = h / 2;
      const lit = s < Math.ceil(lvl / 2);
      if (!lit && pk > 0 && s === Math.ceil(pk / 2) - 1) return "w";
      const band = s < 5 ? "g" : s < 7 ? "y" : "r";
      return lit ? band : band.toUpperCase();
    }
    case "solid": {
      if (h < lvl) return String(1 + Math.min(6, Math.floor((h * 7) / 16)));
      return pk > 0 && h === pk - 1 ? "w" : ".";
    }
    case "mirror": {
      // grows from the middle, up and down
      const d = h >= 8 ? h - 8 : 7 - h; // distance from the middle, 0..7
      if (d < Math.ceil(lvl / 2)) return String(1 + Math.min(5, Math.floor((d * 6) / 8)));
      return pk > 1 && d === Math.ceil(pk / 2) - 1 ? "w" : ".";
    }
    case "fire": {
      if (h < lvl) {
        // hotter towards the top of each flame
        const t = lvl <= 1 ? 0 : h / (lvl - 1);
        return String(1 + Math.min(6, Math.floor(t * 4 + (lvl * 3) / 16)));
      }
      return pk > 0 && h === pk - 1 ? "w" : ".";
    }
    case "rainbow": {
      if (h < lvl) return RAINBOW_KEYS[b];
      return pk > 0 && h === pk - 1 ? "w" : ".";
    }
  }
}

function frameXpm(): string {
  const palette = PALETTES[style];
  const keys = Object.keys(palette);
  const lines: string[] = ["! XPM2", `${W} ${H} ${keys.length} 1`];
  for (const k of keys) lines.push(`${k} c ${palette[k]}`);
  for (let y = 0; y < H; y++) {
    const h = H - 1 - y;
    let row = "";
    for (let b = 0; b < BARS; b++) {
      const p = pixel(b, h);
      row += p + p + p + ".";
    }
    lines.push(row);
  }
  return lines.join("\n");
}

// ---------- Sources ----------

/** The demo plays four made-up grooves in turn, 24 s each, so the judges see more than one beat. */
interface Groove {
  name: string;
  bpm: number;
  kicks: number[]; // positions in the 4-beat bar, in beats
  snares: number[];
  hats: number; // hi-hats per beat
  pad: number; // how much sound sits underneath
  melodyMs: number; // how often the melody moves
  decay: number; // ms, how long a drum hit rings
}

const GROOVES: Groove[] = [
  { name: "Disco house - 118 BPM", bpm: 118, kicks: [0, 1, 2, 3], snares: [1, 3], hats: 2, pad: 0.18, melodyMs: 254, decay: 110 },
  { name: "Drum'n'bass - 174 BPM", bpm: 174, kicks: [0, 2.5], snares: [1, 3], hats: 4, pad: 0.22, melodyMs: 172, decay: 80 },
  { name: "Ballade - 72 BPM", bpm: 72, kicks: [0, 2], snares: [1, 3], hats: 1, pad: 0.32, melodyMs: 830, decay: 260 },
  { name: "Chiptune - 140 BPM", bpm: 140, kicks: [0, 1, 2, 3], snares: [1.5, 3.5], hats: 2, pad: 0.1, melodyMs: 107, decay: 70 },
];
const GROOVE_MS = 24000;

function grooveAt(now: number): Groove {
  return GROOVES[Math.floor(now / GROOVE_MS) % GROOVES.length];
}

/** The time since the latest hit among `at` (beats in the bar), in ms. */
function sinceHit(pos: number, at: number[], beat: number): number {
  const inBar = pos % 4;
  let best = 1e9;
  for (const a of at) {
    const d = (inBar - a + 4) % 4;
    if (d < best) best = d;
  }
  return best * beat;
}

function demoLevels(now: number): void {
  const g = grooveAt(now);
  const beat = 60000 / g.bpm;
  const pos = now / beat;
  const kick = Math.exp(-sinceHit(pos, g.kicks, beat) / g.decay);
  const snare = Math.exp(-sinceHit(pos, g.snares, beat) / (g.decay * 1.3));
  const hat = Math.exp(-(((pos * g.hats) % 1) * (beat / g.hats)) / 45);
  const step = Math.floor(now / g.melodyMs);
  // The chiptune melody jumps between 4 notes (an arpeggio); the others wander smoothly.
  const melody = g.bpm === 140 ? 5 + ((step % 4) * 3) : 6 + 4 * Math.sin(Math.floor(pos / 4) * 1.7 + step * 0.9);
  for (let b = 0; b < BARS; b++) {
    let v = g.pad + 0.1 * Math.sin(now / 900 + b * 0.7); // the pad underneath
    v += kick * Math.max(0, 1 - b / 5) * 0.85;
    v += snare * Math.exp(-((b - 9) * (b - 9)) / 10) * 0.7;
    v += hat * (b >= 13 ? 0.55 : 0);
    v += Math.exp(-((b - melody) * (b - melody)) / (g.bpm === 140 ? 1 : 3)) * 0.5;
    v *= 1 - b / 60; // a little less on the right, like real music
    v += (Math.random() - 0.5) * 0.12;
    target[b] = Math.max(0, Math.min(16, Math.round(v * 16)));
  }
}

function bytesToText(value: unknown): string {
  if (typeof value === "string") return value;
  const bytes = value as ArrayLike<number> | null;
  if (!bytes || typeof bytes.length !== "number") return "";
  let out = "";
  for (let i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
  return out;
}

function onLine(line: string): void {
  if (line.charAt(0) === "L" && line.length >= BARS + 1) {
    for (let b = 0; b < BARS; b++) target[b] = Math.max(0, Math.min(16, line.charCodeAt(b + 1) - 65));
    lastData = Date.now();
  } else if (line.charAt(0) === "T") {
    const parts = line.slice(1).split("\t");
    const t = parts[0] || "";
    const a = parts[1] || "";
    const s = parts[2] || "";
    if (t !== title || a !== artist || s !== playState) {
      const changed = t !== title;
      title = t;
      artist = a;
      playState = s;
      if (changed && title) titleUntil = Date.now() + 6000; // a new track: show its name on the front
      void drawBack().catch(report);
    }
  }
}

let retryTimer: ReturnType<typeof setTimeout> | null = null;
let reader: { read(): Promise<{ done: boolean; value?: unknown }>; cancel?: () => unknown } | null = null;

/** Reads the companion's stream until it ends; then tries again a little later. */
async function listenToCompanion(): Promise<void> {
  let ended = false; // the companion closed a 3 s segment: reconnect at once
  try {
    const res = await fetch(`http://${companionAddr}/stream?s=3`);
    if (!res.ok) throw new Error(`companion answered ${res.status}`);
    const body = res.body as unknown as { getReader(): typeof reader } | null;
    if (!body) throw new Error("no body");
    reader = body.getReader();
    if (!connected) {
      connected = true;
      console.log(`${APP}: companion connected at ${companionAddr}`);
      void drawBack().catch(report);
    }
    let buf = "";
    while (!stopped && reader) {
      const { done, value } = await reader.read();
      if (done) {
        ended = typeof value !== "string"; // a string is an error such as "Inactivity timeout"
        break;
      }
      buf += bytesToText(value);
      let nl = buf.indexOf("\n");
      while (nl >= 0) {
        onLine(buf.slice(0, nl));
        buf = buf.slice(nl + 1);
        nl = buf.indexOf("\n");
      }
      if (buf.length > 1024) buf = ""; // never grow without bound
    }
  } catch (err) {
    // No companion: the demo plays. Not an error worth shouting about every 5 s.
    if (connected) console.log(`${APP}: companion lost (${err instanceof Error ? err.message : String(err)})`);
  }
  if (reader && reader.cancel) {
    try {
      void Promise.resolve(reader.cancel()).catch(() => undefined);
    } catch {
      // the runtime may not support cancel
    }
  }
  reader = null;
  if (connected && !ended) {
    connected = false;
    void drawBack().catch(report);
  }
  if (!stopped) retryTimer = setTimeout(() => {
    retryTimer = null;
    void listenToCompanion();
  }, ended ? 20 : RETRY_MS);
}

function live(): boolean {
  return !forceDemo && connected && Date.now() - lastData < STALE_MS;
}

// ---------- Drawing ----------

let frameTimer: ReturnType<typeof setTimeout> | null = null;
let titleShown = false;

function step(): void {
  const now = Date.now();
  if (!live()) demoLevels(now);
  for (let b = 0; b < BARS; b++) {
    // up at once, down 1 px per frame: the classic VU-meter fall
    shown[b] = target[b] >= shown[b] ? target[b] : shown[b] - 1;
    if (shown[b] >= peak[b]) {
      peak[b] = shown[b];
      hold[b] = 10;
    } else if (hold[b] > 0) {
      hold[b]--;
    } else if (peak[b] > 0) {
      peak[b]--;
    }
  }
}

let demoShown = "";

async function drawFront(): Promise<void> {
  const isLive = live();
  if (!isLive) {
    // A new demo groove: its name shows for a moment, as a new track would.
    const g = grooveAt(Date.now()).name;
    if (g !== demoShown) {
      demoShown = g;
      titleUntil = Date.now() + 4000;
      titleShown = false;
      void drawBack().catch(report);
    }
  }
  const name = isLive ? title : demoShown;
  const showTitle = Date.now() < titleUntil && name !== "";
  const elements: unknown[] = [
    { id: "viz", type: "xpmbitmap", x: 0, y: 0, align: "top_left", z_index: 0, data: frameXpm() },
  ];
  if (showTitle && !titleShown) {
    const text = isLive && artist ? `${title} - ${artist}` : name;
    elements.push(
      { id: "band", type: "rectangle", x: 0, y: 0, width: W, height: 9, fill: "solid", fill_colors: ["#000000C0"], border_width: 0, z_index: 1 },
      { id: "title", type: "text", text, font: "small", color: "#FFFFFFFF", x: 1, y: 0, align: "top_left", width: W - 2, scroll_rate: 1800, scroll_start_delay: 600, scroll_repeat_delay: 800, z_index: 2 },
    );
  }
  await device.DisplayDraw({ application_name: APP, priority: 50, elements } as never);
  if (showTitle && !titleShown) titleShown = true;
  if (!showTitle && titleShown) {
    titleShown = false;
    await device.DisplayClear({ application_name: APP, element_ids: ["band", "title"] } as never);
  }
}

async function drawBack(): Promise<void> {
  const isLive = live() || (connected && !forceDemo);
  const source = forceDemo ? "Mode demo (Start: PC)" : isLive ? "PC connecte" : "Mode demo - PC introuvable";
  const state = playState === "playing" ? "En lecture" : playState === "paused" ? "En pause" : playState ? "" : "";
  const g = grooveAt(Date.now()).name.split(" - ");
  const name = isLive && title ? title : forceDemo || !isLive ? `Demo : ${g[0]}` : "Aucune piste";
  const who = isLive && title ? artist || " " : g[1] || " ";
  const elements = [
    { id: "b-head", type: "text", text: "VISUALISEUR PIXEL", font: "tiny", color: "#FFFFFFFF", x: 2, y: 1, align: "top_left", display: "back" },
    { id: "b-src", type: "text", text: source + (state && isLive ? " - " + state : ""), font: "tiny", color: "#FFFFFFFF", x: 2, y: 9, align: "top_left", display: "back" },
    { id: "b-title", type: "text", text: name, font: "bold", color: "#FFFFFFFF", x: 2, y: 24, align: "top_left", width: 144, scroll_rate: 1500, scroll_start_delay: 1500, scroll_repeat_delay: 2000, display: "back" },
    { id: "b-artist", type: "text", text: who, font: "normal", color: "#FFFFFFFF", x: 2, y: 40, align: "top_left", width: 144, display: "back" },
    { id: "b-style", type: "text", text: `Style : ${STYLE_NAMES[style]}`, font: "small", color: "#FFFFFFFF", x: 2, y: 60, align: "top_left", display: "back" },
    { id: "b-keys", type: "text", text: "Molette: style  OK: titre", font: "tiny", color: "#FFFFFFFF", x: 2, y: 72, align: "top_left", display: "back" },
  ];
  await device.DisplayDraw({ application_name: APP, priority: 50, elements } as never);
}

let wasLive = false;
let frames = 0;
let since = Date.now();

function frame(): void {
  frameTimer = null;
  if (stopped) return;
  const started = Date.now();
  step();
  const nowLive = live();
  if (nowLive !== wasLive) {
    wasLive = nowLive;
    void drawBack().catch(report);
  }
  drawFront()
    .catch(report)
    .then(() => {
      frames++;
      if (started - since > 30000) {
        console.log(`${APP}: ${Math.round((frames * 1000) / (started - since))} fps, ${nowLive ? "PC" : "demo"}`);
        frames = 0;
        since = started;
      }
      if (stopped) return;
      // One frame in flight at a time: the next one starts when this one is drawn.
      frameTimer = setTimeout(frame, Math.max(10, FRAME_MS - (Date.now() - started)));
    });
}

// ---------- Main ----------

async function start(): Promise<void> {
  const values = (await loadValues()) ?? {};
  if (typeof values.companion === "string" && values.companion.trim()) companionAddr = values.companion.trim();
  if (typeof values.style === "string" && STYLES.indexOf(values.style as Style) >= 0) style = values.style as Style;
  await drawBack();
  frame();
  void listenToCompanion();
}

function main(): void {
  void start().catch(report);

  const unbind = listen("input", (event) => {
    if (stopped) return;
    if (event.key === "encoder") {
      const i = STYLES.indexOf(style);
      style = STYLES[(i + (event.delta > 0 ? 1 : STYLES.length - 1)) % STYLES.length];
      for (let b = 0; b < BARS; b++) peak[b] = 0;
      void drawBack().catch(report);
      return;
    }
    if (event.action !== "short") return;
    if (event.key === "ok") {
      titleUntil = Date.now() + 6000;
      titleShown = false;
      if (!title && live()) titleUntil = 0;
    } else if (event.key === "start") {
      forceDemo = !forceDemo;
      void drawBack().catch(report);
    } else if (event.key === "back") {
      stopped = true;
      if (frameTimer !== null) clearTimeout(frameTimer);
      if (retryTimer !== null) clearTimeout(retryTimer);
      frameTimer = null;
      retryTimer = null;
      // The stream segment in flight ends within 3 s; until then the screen is already blank.
      void device.DisplayClear({ application_name: APP } as never).catch(() => undefined);
      if (reader && reader.cancel) {
        try {
          void Promise.resolve(reader.cancel()).catch(() => undefined);
        } catch {
          // ignore
        }
      }
      setTimeout(unbind, 0);
    }
  });
}

main();
