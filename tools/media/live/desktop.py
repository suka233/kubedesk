"""Open the demonstration dashboard and editable shift notes on X11."""

import json
import sys
import time
import tkinter as tk
from pathlib import Path


PAPER = "#f4f7fa"
INK = "#15243a"
MUTED = "#54677e"
ACCENT = "#166e5c"
FONT = "Noto Sans CJK SC"


def write_event(work, name, data):
    destination = work / f"{name}.json"
    temporary = destination.with_suffix(".tmp")
    temporary.write_text(json.dumps({**data, "at": time.time_ns() / 1_000_000}))
    temporary.replace(destination)


def label(parent, text, *, size=14, color=INK, background=PAPER, bold=False):
    return tk.Label(parent, text=text, bg=background, fg=color, anchor="w",
                    font=(FONT, size, "bold" if bold else "normal"))


def marker(root, work, width, height):
    patch = tk.Toplevel(root, bg="black")
    patch.overrideredirect(True)
    patch.geometry(f"32x32+{width - 32}+{height - 32}")
    schedule = work / "sync.json"

    def arm():
        if not schedule.exists():
            root.after(10, arm)
            return
        timing = json.loads(schedule.read_text())
        starts = [timing["start"] + offset for offset in timing["offsets"]]
        pulse = timing["pulse"]
        active = False

        def update():
            nonlocal active
            now = time.time_ns() / 1_000_000
            visible = any(start <= now < start + pulse for start in starts)
            if visible != active:
                patch.configure(bg="#ff00ff" if visible else "black")
                active = visible
            if now < starts[-1] + pulse:
                root.after(8, update)

        update()

    arm()


def main(config):
    work = Path(config["work"])
    zh = config["locale"] == "zh"
    root = tk.Tk()
    root.title("Service dashboard")
    root.geometry("800x466+62+94")
    root.resizable(False, False)
    root.configure(bg=PAPER)
    label(root, config["device"], size=13, color=ACCENT, bold=True).place(x=30, y=20)
    label(root, "运维概览" if zh else "Operations overview", size=27, bold=True).place(x=30, y=50)

    rows = [("网关", "API gateway"), ("任务队列", "Job queue"), ("每日备份", "Daily backup")]
    for index, names in enumerate(rows):
        row = tk.Frame(root, bg="#ffffff", highlightthickness=1, highlightbackground="#dce5ee")
        row.place(x=32, y=124 + 65 * index, width=736, height=53)
        label(row, names[0 if zh else 1], background="#ffffff", bold=True).place(x=15, y=12)
        label(row, "●  正常" if zh else "●  Healthy", color=ACCENT,
              background="#ffffff").place(x=599, y=12)

    label(root, "交接班" if zh else "Shift handoff", size=16, bold=True).place(x=32, y=334)
    label(root, "本轮巡检已完成" if zh else "Routine checks complete", color=MUTED).place(x=32, y=368)

    notes = tk.Toplevel(root, bg=PAPER)
    notes.withdraw()
    notes.title("Shift notes")
    notes.geometry("526x245+78+318")
    notes.resizable(False, False)
    label(notes, "交接记录" if zh else "Shift notes", size=23, bold=True).place(x=24, y=15)
    label(notes, "本轮巡检结果" if zh else "Routine check summary", color=MUTED).place(x=24, y=62)
    editor = tk.Text(notes, font=(FONT, 16), padx=13, pady=10, wrap="word", bd=0,
                     highlightthickness=1, highlightbackground="#c8d5e3", highlightcolor=ACCENT,
                     bg="#ffffff", fg=INK, insertbackground=INK)
    editor.place(x=25, y=103, width=474, height=107)

    def geometry(_event=None):
        if notes.winfo_ismapped():
            write_event(work, "notes-window", {"x": notes.winfo_rootx(), "y": notes.winfo_rooty()})

    def open_notes():
        write_event(work, "notes-open", {})
        notes.deiconify()
        notes.lift()
        editor.focus_set()
        root.after(40, geometry)

    def changed(_event):
        write_event(work, "notes-text", {"text": editor.get("1.0", "end-1c")})

    notes.bind("<Configure>", geometry)
    editor.bind("<KeyRelease>", changed)
    button = tk.Button(root, text="打开交接记录" if zh else "Open shift notes", command=open_notes,
                       font=(FONT, 14, "bold"), bg=ACCENT, fg="white", activebackground="#125b4c",
                       activeforeground="white", bd=0, highlightthickness=0, cursor="hand2")
    button.place(x=573, y=355, width=195, height=49)

    def ready():
        write_event(work, "desktop-ready", {
            "x": button.winfo_rootx() + button.winfo_width() // 2,
            "y": button.winfo_rooty() + button.winfo_height() // 2,
        })

    marker(root, work, config["width"], config["height"])
    root.after(250, ready)
    root.mainloop()


if __name__ == "__main__":
    main(json.loads(Path(sys.argv[1]).read_text()))
