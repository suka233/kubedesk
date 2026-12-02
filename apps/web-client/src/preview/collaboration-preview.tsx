/**
 * A development-only page that shows the live session with scripted collaboration data and a
 * drawn desktop, for looking at the interface without a device. It is reached through
 * `?preview=<scene>` and is never part of a production build (see main.tsx).
 */
import type {
  AnnotationStroke,
  CollaborationNotice,
  CollaborationParticipant,
} from "@kubedesk/web-sdk";
import { createRoot } from "react-dom/client";
import type { ConnectionState } from "../app/connection";
import { AppProvider } from "../app/context";
import { createServices } from "../app/services";
import { ThemeProvider } from "../app/theme";
import { LiveSession } from "../features/session/live-session";
import { I18nProvider, type Locale } from "../i18n";
import { chatState, inkStyle, stroke } from "../test/collaboration";
import { FakeSession, NO_COLLABORATION } from "../test/fakes";

const person = (
  id: string,
  displayName: string,
  patch: Partial<CollaborationParticipant> = {},
): CollaborationParticipant => ({
  id,
  displayName,
  platform: "windows",
  colorIndex: Number(id) % 8,
  kind: "remote",
  canInput: true,
  speaking: false,
  ...patch,
});

const LOCAL = person("0", "Local", { kind: "local", colorIndex: 0 });
const SAM = person("1", "Sam", { platform: "web" });
const ALEX = person("2", "Alex Chen", { platform: "macos" });
const PRIYA = person("3", "Priya", { platform: "windows" });
const JORDAN = person("4", "Jordan", { platform: "ios" });

const NOOR = person("7", "Noor", { platform: "cli", kind: "agent" });

const CROWD = [
  SAM,
  ALEX,
  PRIYA,
  JORDAN,
  person("5", "Mei", { platform: "android" }),
  person("6", "Tomás", { platform: "linux" }),
  person("7", "Noor", { platform: "cli", kind: "agent" }),
  person("8", "Wei", { platform: "windows", colorIndex: 0 }),
];

/** A pen that keeps moving: it follows `path` for `seconds`, then hovers at its end. */
type Pen = {
  id: string;
  tool?: "pen" | "highlighter" | "arrow" | "rectangle";
  rgba: number;
  widthPx: number;
  seconds: number;
  /** Where the pen is, from 0 (start) to 1 (end), as fractions of the display. */
  path: (progress: number) => { x: number; y: number };
};

type ChatLine = { from: string; text: { en: string; zh: string }; secondsAgo: number };

type Scene = {
  participants: CollaborationParticipant[];
  mode?: "idle" | "automatic" | "locked" | "local";
  holderId?: string | null;
  requestingIds?: string[];
  canInput?: boolean;
  /** Pointers kept on screen: person ID, display ID, centre and whether it circles. */
  pointers?: Array<{ id: string; displayId?: string; x: number; y: number; orbit?: number }>;
  signals?: Array<{ id: string; x: number; y: number }>;
  notices?: CollaborationNotice[];
  /** Ink already on the screen, and pens that are drawing right now. */
  resting?: AnnotationStroke[];
  pens?: Pen[];
  /** Somebody clears everything now and then. */
  clearedBy?: string;
  /** The group chat: what has been said, and whether the device refuses to take more. */
  chat?: { lines: ChatLine[]; tooFast?: boolean };
  /** The operator's real cursor, which the viewer follows from one display to the next. */
  cursor?: { displayId: string; x: number; y: number };
  /** The operator goes back and forth between the two displays, so that a still picture catches a switch. */
  wander?: boolean;
  /** The viewer picks this display by hand a moment after the start, which pauses following. */
  picks?: string;
};

const blocked = (participant: CollaborationParticipant): CollaborationNotice => ({
  kind: "blocked",
  participant,
  action: null,
});

const SCENES: Record<string, Scene> = {
  two: {
    participants: [LOCAL, SAM, ALEX],
    mode: "automatic",
    holderId: "2",
  },
  pointing: {
    participants: [LOCAL, SAM, ALEX, PRIYA, JORDAN],
    mode: "automatic",
    holderId: "2",
    pointers: [
      { id: "3", x: 0.34, y: 0.4, orbit: 0.03 },
      { id: "4", x: 0.72, y: 0.62 },
    ],
    signals: [{ id: "3", x: 0.34, y: 0.4 }],
  },
  blocked: {
    participants: [LOCAL, SAM, ALEX],
    mode: "automatic",
    holderId: "2",
    notices: [blocked(ALEX)],
    signals: [{ id: "1", x: 0.5, y: 0.5 }],
  },
  locked: {
    participants: [LOCAL, SAM, ALEX],
    mode: "locked",
    holderId: "2",
    notices: [blocked(ALEX)],
    signals: [{ id: "1", x: 0.5, y: 0.5 }],
  },
  requested: {
    participants: [LOCAL, SAM, ALEX, PRIYA],
    mode: "locked",
    holderId: "1",
    requestingIds: ["3"],
  },
  waiting: {
    participants: [LOCAL, SAM, ALEX],
    mode: "locked",
    holderId: "2",
    requestingIds: ["1"],
  },
  mine: {
    participants: [LOCAL, SAM, ALEX],
    mode: "automatic",
    holderId: "1",
  },
  local: {
    participants: [LOCAL, SAM, ALEX],
    mode: "local",
    holderId: "0",
    notices: [blocked(LOCAL)],
  },
  eight: {
    participants: [LOCAL, ...CROWD],
    mode: "automatic",
    holderId: "3",
    notices: [
      { kind: "joined", participant: CROWD[6] as CollaborationParticipant, action: null },
      { kind: "joined", participant: CROWD[7] as CollaborationParticipant, action: null },
    ],
    pointers: [{ id: "2", x: 0.6, y: 0.32 }],
  },
  viewonly: {
    participants: [LOCAL, { ...SAM, canInput: false }, ALEX],
    mode: "automatic",
    holderId: "2",
    canInput: false,
    pointers: [{ id: "2", x: 0.62, y: 0.4 }],
  },
  ink: {
    participants: [LOCAL, SAM, ALEX, PRIYA, JORDAN],
    mode: "automatic",
    holderId: "2",
    resting: [
      stroke(
        "r1",
        "3",
        [
          [0.6, 0.34],
          [0.9, 0.56],
        ],
        { style: inkStyle({ tool: "rectangle", rgba: 0x7c3aedff, widthPx: 6 }) },
      ),
      stroke(
        "r2",
        "2",
        [
          [0.7, 0.8],
          [0.95, 0.9],
        ],
        { style: inkStyle({ tool: "arrow", rgba: 0x16803cff, widthPx: 7 }) },
      ),
    ],
    pens: [
      {
        id: "2",
        rgba: 0x16803cff,
        widthPx: 7,
        seconds: 1.6,
        path: (p) => ({
          x: 0.23 + 0.17 * Math.sin(p * Math.PI * 2 + 0.6) * (1 - 0.15 * p),
          y: 0.19 + 0.085 * Math.cos(p * Math.PI * 2 + 0.6),
        }),
      },
      {
        id: "3",
        tool: "arrow",
        rgba: 0x7c3aedff,
        widthPx: 6,
        seconds: 1.2,
        path: (p) => ({ x: 0.5 - 0.17 * p, y: 0.62 - 0.14 * p }),
      },
      {
        id: "4",
        tool: "highlighter",
        rgba: 0xffd60aff,
        widthPx: 30,
        seconds: 1.4,
        path: (p) => ({ x: 0.14 + 0.32 * p, y: 0.5 + 0.01 * Math.sin(p * 9) }),
      },
    ],
  },
  clear: {
    participants: [LOCAL, SAM, ALEX, PRIYA],
    mode: "automatic",
    holderId: "2",
    clearedBy: "3",
    resting: [
      stroke(
        "r1",
        "2",
        [
          [0.12, 0.4],
          [0.3, 0.46],
          [0.5, 0.4],
        ],
        { style: inkStyle({ rgba: 0x16803cff, widthPx: 7 }) },
      ),
      stroke(
        "r2",
        "3",
        [
          [0.6, 0.34],
          [0.9, 0.56],
        ],
        { style: inkStyle({ tool: "rectangle", rgba: 0x7c3aedff, widthPx: 6 }) },
      ),
    ],
  },
  chat: {
    participants: [LOCAL, SAM, ALEX, PRIYA, JORDAN, NOOR],
    mode: "automatic",
    holderId: "2",
    chat: {
      lines: [
        {
          from: "2",
          secondsAgo: 760,
          text: {
            en: "Morning! I'm in the quarterly report now.",
            zh: "早上好，我正在看季度报告。",
          },
        },
        {
          from: "2",
          secondsAgo: 745,
          text: {
            en: "Can someone check the totals on page 3?",
            zh: "谁能帮忙核对一下第 3 页的合计？",
          },
        },
        {
          from: "3",
          secondsAgo: 690,
          text: { en: "On it. The total looks off by 40.", zh: "我来看，合计好像差了 40。" },
        },
        {
          from: "0",
          secondsAgo: 560,
          text: {
            en: "Heads up: I'm about to restart the sync tool on this machine.",
            zh: "提醒一下：我马上要重启这台电脑上的同步工具。",
          },
        },
        {
          from: "1",
          secondsAgo: 500,
          text: {
            en: "Thanks. I'll take over the terminal in a minute.",
            zh: "好的，我过一会儿接手终端。",
          },
        },
        {
          from: "1",
          secondsAgo: 485,
          text: { en: "Please don't close it yet.", zh: "先别关掉它。" },
        },
        {
          from: "7",
          secondsAgo: 300,
          text: {
            en: "I can export the report as a PDF whenever you are ready.",
            zh: "你们准备好后，我可以把报告导出成 PDF。",
          },
        },
        {
          from: "2",
          secondsAgo: 120,
          text: {
            en: "The log is here: /var/log/reports/quarterly/2026/final-v2/summary-with-a-very-long-name.txt",
            zh: "日志在这里：/var/log/reports/quarterly/2026/final-v2/summary-with-a-very-long-name.txt",
          },
        },
        {
          from: "4",
          secondsAgo: 40,
          text: { en: "Looks good to me. Nice work, everyone.", zh: "我看没问题，大家辛苦了。" },
        },
      ],
    },
  },
  chatdirect: {
    participants: [LOCAL, SAM],
    mode: "automatic",
    holderId: "1",
    chat: {
      lines: [
        {
          from: "0",
          secondsAgo: 300,
          text: { en: "Hi, need anything from this side?", zh: "你好，这边需要我做点什么吗？" },
        },
        {
          from: "1",
          secondsAgo: 240,
          text: { en: "Could you open the quarterly report?", zh: "能帮我打开季度报告吗？" },
        },
        {
          from: "1",
          secondsAgo: 235,
          text: { en: "It is on the desktop.", zh: "就在桌面上。" },
        },
        { from: "0", secondsAgo: 120, text: { en: "Done.", zh: "好了。" } },
      ],
    },
  },
  chatempty: {
    participants: [LOCAL, SAM, ALEX, PRIYA],
    mode: "automatic",
    holderId: "2",
    chat: { lines: [] },
  },
  chatfast: {
    participants: [LOCAL, SAM, ALEX, PRIYA],
    mode: "automatic",
    holderId: "2",
    chat: {
      tooFast: true,
      lines: [
        {
          from: "2",
          secondsAgo: 90,
          text: { en: "Can everyone see my pointer?", zh: "大家都能看到我的指针吗？" },
        },
        { from: "3", secondsAgo: 60, text: { en: "Yes, loud and clear.", zh: "能看到。" } },
      ],
    },
  },
  follow: {
    participants: [LOCAL, SAM, ALEX, PRIYA],
    mode: "automatic",
    holderId: "2",
    cursor: { displayId: "2", x: 0.8, y: 0.58 },
    wander: true,
  },
  paused: {
    participants: [LOCAL, SAM, ALEX, PRIYA],
    mode: "automatic",
    holderId: "2",
    cursor: { displayId: "2", x: 0.8, y: 0.58 },
    picks: "1",
  },
  cancel: {
    participants: [LOCAL, SAM, ALEX],
    mode: "locked",
    holderId: "2",
    requestingIds: ["1"],
  },
  elsewhere: {
    participants: [LOCAL, SAM, ALEX, PRIYA],
    mode: "automatic",
    holderId: "2",
    pointers: [{ id: "3", displayId: "2", x: 0.5, y: 0.5 }],
  },
};

function drawDesktop(canvas: HTMLCanvasElement, displayId = "1", cursor?: Scene["cursor"]): void {
  canvas.width = 1920;
  canvas.height = 1080;
  canvas.style.objectFit = "contain";
  const g = canvas.getContext("2d");
  if (!g) return;
  const sky = g.createLinearGradient(0, 0, 1920, 1080);
  // The second display has its own wallpaper, so that a switch can be seen.
  sky.addColorStop(0, displayId === "2" ? "#1f6f6a" : "#3a4a8c");
  sky.addColorStop(1, displayId === "2" ? "#c08a3a" : "#8c4a7a");
  g.fillStyle = sky;
  g.fillRect(0, 0, 1920, 1080);
  const win = (x: number, y: number, w: number, h: number, dark: boolean, title: string) => {
    g.fillStyle = dark ? "#1b1f27" : "#f6f7fa";
    g.fillRect(x, y, w, h);
    g.fillStyle = dark ? "#262b36" : "#e4e7ee";
    g.fillRect(x, y, w, 44);
    g.fillStyle = dark ? "#9aa3b5" : "#4a5367";
    g.font = "20px sans-serif";
    g.fillText(title, x + 18, y + 29);
    for (const [i, c] of ["#ff5f57", "#febc2e", "#28c840"].entries()) {
      g.fillStyle = c;
      g.beginPath();
      g.arc(x + w - 30 - i * 26, y + 22, 7, 0, Math.PI * 2);
      g.fill();
    }
    g.fillStyle = dark ? "#c9d1e3" : "#2b3345";
    for (let i = 0; i < 14; i++) {
      const width = 140 + ((i * 97) % 360);
      g.globalAlpha = 0.55;
      g.fillRect(x + 28, y + 80 + i * 34, Math.min(width, w - 80), 12);
      g.globalAlpha = 1;
    }
  };
  win(120, 110, 1000, 640, false, "Quarterly report.docx");
  win(760, 330, 1000, 560, true, "terminal — deploy.sh");
  g.fillStyle = "rgba(10,12,18,0.82)";
  g.fillRect(0, 1020, 1920, 60);
  g.fillStyle = "#e7eaf0";
  g.font = "22px sans-serif";
  g.fillText("12:41", 1830, 1057);
  if (cursor && cursor.displayId === displayId) {
    // The operator's real cursor: a white arrow with a dark edge.
    g.save();
    g.translate(cursor.x * 1920, cursor.y * 1080);
    g.scale(2.2, 2.2);
    g.beginPath();
    g.moveTo(0, 0);
    g.lineTo(0, 17);
    g.lineTo(4.2, 13);
    g.lineTo(7.2, 19.8);
    g.lineTo(9.8, 18.6);
    g.lineTo(6.8, 12);
    g.lineTo(12.4, 12);
    g.closePath();
    g.fillStyle = "#fff";
    g.strokeStyle = "#111";
    g.lineWidth = 1.2;
    g.fill();
    g.stroke();
    g.restore();
  }
}

class PreviewSession extends FakeSession {
  constructor(private readonly scene: Scene) {
    super();
    if (scene.canInput === false) this.permissions = [1];
    this.stats = { ...this.stats, decodedFrames: 240, decodeFps: 30, rttMs: 18, bitrateBps: 3e6 };
    this.collaboration = {
      ...NO_COLLABORATION,
      supported: true,
      participants: scene.participants,
      selfId: "1",
      mode: scene.mode ?? "idle",
      holderId: scene.holderId ?? null,
      holderDisplayId: scene.cursor?.displayId ?? null,
      requestingIds: scene.requestingIds ?? [],
    };
    this.holderPosition = scene.cursor ?? null;
    if (scene.resting) this.annotationSnapshot = scene.resting;
    if (scene.chat) this.groupChat = chatState();
  }

  private nextSequence = 100;

  override sendGroupChat(text: string): Promise<void> {
    if (this.scene.chat?.tooFast) return Promise.reject(new Error("rate_limited"));
    const sender = this.scene.participants.find((participant) => participant.id === "1");
    if (sender) {
      this.say({ sequence: ++this.nextSequence, sender, sentAtMs: Date.now(), text });
    }
    return Promise.resolve();
  }

  override attach(canvas: HTMLCanvasElement): void {
    super.attach(canvas);
    drawDesktop(canvas, "1", this.scene.cursor);
    this.play();
  }

  /** Like the SDK: the picture goes blank at once and the new display's first frame follows. */
  override selectDisplay(id: string): void {
    super.selectDisplay(id);
    const canvas = this.attached;
    if (!canvas) return;
    canvas.getContext("2d")?.clearRect(0, 0, canvas.width, canvas.height);
    window.setTimeout(() => {
      drawDesktop(canvas, id, this.holderPosition ?? undefined);
      this.setStats({ decodedFrames: this.stats.decodedFrames + 1 });
    }, 220);
  }

  /** The host takes the request back and the waiting ends. */
  override cancelRequest(): Promise<void> {
    const state = this.collaboration;
    this.setCollaboration({
      ...state,
      requestingIds: state.requestingIds.filter((id) => id !== state.selfId),
    });
    return super.cancelRequest();
  }

  /** Pens that keep drawing, so that a still picture catches their name tags. */
  private playInk(): void {
    const { scene } = this;
    for (const pen of scene.pens ?? []) {
      const id = `live-${pen.id}`;
      const at = (progress: number) => pen.path(Math.min(1, Math.max(0, progress)));
      const began = performance.now();
      this.ink({
        kind: "start",
        strokeId: id,
        participantId: pen.id,
        displayId: "1",
        style: inkStyle({ tool: pen.tool ?? "pen", rgba: pen.rgba, widthPx: pen.widthPx }),
        point: at(0),
      });
      window.setInterval(() => {
        const progress = (performance.now() - began) / 1000 / pen.seconds;
        const end = at(1);
        // Once it has drawn its shape the pen hovers, which keeps the tag on screen.
        const jitter = progress >= 1 ? (Math.random() - 0.5) * 0.002 : 0;
        const point = at(progress);
        this.ink({
          kind: "points",
          strokeId: id,
          participantId: pen.id,
          points: [{ x: (progress >= 1 ? end.x : point.x) + jitter, y: point.y + jitter }],
        });
      }, 60);
    }
    if (scene.clearedBy) {
      const by = scene.clearedBy;
      const round = () => {
        this.setInk(scene.resting ?? []);
        window.setTimeout(() => this.ink({ kind: "clear", participantId: by, all: true }), 1200);
      };
      window.setTimeout(() => this.ink({ kind: "clear", participantId: by, all: true }), 900);
      window.setInterval(round, 6500);
    }
  }

  /** What was said before, delivered as it would be, and the chat opened when asked to. */
  private playChat(): void {
    const chat = this.scene.chat;
    if (!chat) return;
    const language = new URLSearchParams(location.search).get("lang") === "zh" ? "zh" : "en";
    window.setTimeout(() => {
      const now = Date.now();
      chat.lines.forEach((line, index) => {
        const sender = this.scene.participants.find((participant) => participant.id === line.from);
        if (!sender) return;
        this.say({
          sequence: index + 1,
          sender,
          sentAtMs: now - line.secondsAgo * 1000,
          text: line.text[language],
        });
      });
    }, 150);
    if (new URLSearchParams(location.search).get("open") === "chat") {
      window.setTimeout(() => {
        for (const button of document.querySelectorAll<HTMLButtonElement>("button[aria-label]")) {
          if (/^(Group chat|Chat|群聊|聊天)(,|，|$)/.test(button.ariaLabel ?? "")) {
            button.click();
            return;
          }
        }
      }, 450);
    }
  }

  /** The operator crosses to the other display now and then and moves their cursor there. */
  private wander(start: NonNullable<Scene["cursor"]>): void {
    let displayId = start.displayId;
    window.setInterval(() => {
      displayId = displayId === "1" ? "2" : "1";
      // The roster names the new display; the cursor stream follows with a position on it.
      this.setCollaboration({ ...this.collaboration, holderDisplayId: displayId });
      this.setHolderPosition({ displayId, x: start.x, y: start.y });
    }, 5200);
  }

  /** Opens the display list and chooses `id`, as a person would, once following has settled. */
  private pickByHand(id: string): void {
    window.setTimeout(() => {
      document
        .querySelector<HTMLButtonElement>(
          'button[aria-label="Display"], button[aria-label="显示器"]',
        )
        ?.click();
      window.setTimeout(() => {
        const options = [...document.querySelectorAll<HTMLButtonElement>('[role="option"]')];
        options[Number(id) - 1]?.click();
        // A second press closes the list again, as a click elsewhere would.
        document
          .querySelector<HTMLButtonElement>(
            'button[aria-label="Display"], button[aria-label="显示器"]',
          )
          ?.click();
      }, 100);
    }, 1800);
  }

  private played = false;

  private play(): void {
    if (this.played) return;
    this.played = true;
    const { scene } = this;
    const started = performance.now();
    window.setInterval(() => {
      const t = (performance.now() - started) / 1000;
      for (const pointer of scene.pointers ?? []) {
        const angle = t * 1.6 + Number(pointer.id);
        const radius = pointer.orbit ?? 0;
        this.emit("collaborationPointer", {
          participantId: pointer.id,
          point: {
            displayId: pointer.displayId ?? "1",
            x: pointer.x + radius * Math.cos(angle),
            y: pointer.y + radius * 1.6 * Math.sin(angle),
          },
        });
      }
    }, 33);
    const pulse = () => {
      for (const signal of scene.signals ?? []) {
        this.emit("collaborationSignal", {
          participantId: signal.id,
          point: { displayId: "1", x: signal.x, y: signal.y },
        });
      }
      for (const notice of scene.notices ?? []) this.emit("collaborationNotice", notice);
    };
    window.setTimeout(pulse, 300);
    window.setInterval(pulse, 4500);
    if (scene.picks) this.pickByHand(scene.picks);
    if (scene.wander && scene.cursor) this.wander(scene.cursor);
    this.playInk();
    this.playChat();
    // A busier source of ripples, so that a still picture catches them mid-flight.
    if (new URLSearchParams(location.search).get("ripples") === "1") {
      window.setInterval(() => {
        for (const signal of scene.signals ?? []) {
          const jitter = (Math.random() - 0.5) * 0.08;
          this.emit("collaborationSignal", {
            participantId: signal.id,
            point: { displayId: "1", x: signal.x + jitter, y: signal.y + jitter },
          });
        }
      }, 380);
    }
  }
}

export function mountPreview(root: HTMLElement, name: string, params: URLSearchParams): void {
  const scene = SCENES[name] ?? SCENES.two;
  if (!scene) return;
  const theme = params.get("theme");
  if (theme === "light" || theme === "dark") localStorage.setItem("kd.web.theme", theme);
  const locale: Locale = params.get("lang") === "zh" ? "zh" : "en";
  const session = new PreviewSession(scene);
  const state: Extract<ConnectionState, { phase: "live" }> = {
    phase: "live",
    peerId: "office-pc",
    deviceName: "Office PC",
    session: session as unknown as Extract<ConnectionState, { phase: "live" }>["session"],
    sas: "",
    fingerprint: "",
    firstUse: false,
  };
  const services = createServices();
  createRoot(root).render(
    <ThemeProvider>
      <I18nProvider initial={locale}>
        <AppProvider services={services}>
          <LiveSession state={state} />
        </AppProvider>
      </I18nProvider>
    </ThemeProvider>,
  );
  if (params.get("open") === "1") {
    // A scene that picks a display by hand opens the people list after that has happened.
    window.setTimeout(
      () => {
        document
          .querySelector<HTMLButtonElement>('[aria-label^="People in"], [aria-label^="本次会话"]')
          ?.click();
      },
      scene.picks ? 2800 : 400,
    );
  }
}
