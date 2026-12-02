#!/usr/bin/env python3
"""Compact trading-style rating chart for the terminal (braille, stdlib only).

stdin : one point per line, oldest first
        "<epoch_seconds> <rating>"   (dates shown under the chart)
        or just "<rating>"           (no dates)

usage : rating_chart.py [--last N] [--rows N] [--cols N] [--indent N]
                        [--step] [--no-guide] [--no-color]
"""
import argparse
import math
import os
import shutil
import sys
from datetime import datetime

DOT = ((0x01, 0x08), (0x02, 0x10), (0x04, 0x20), (0x40, 0x80))  # [y%4][x%2]

# Codeforces rank colors for the latest-rating tag:
# (min rating, title, background 256-color, text color code)
RANKS = (
    (3000, "Legendary Grandmaster", 160, 97),
    (2600, "International Grandmaster", 160, 97),
    (2400, "Grandmaster", 160, 97),
    (2300, "International Master", 208, 30),
    (2100, "Master", 208, 30),
    (1900, "Candidate Master", 127, 97),
    (1600, "Expert", 27, 97),
    (1400, "Specialist", 44, 30),
    (1200, "Pupil", 34, 30),
    (float("-inf"), "Newbie", 245, 30),
)


def rank_of(rating):
    for lo, name, bg, fg in RANKS:
        if rating >= lo:
            return name, bg, fg


class Canvas:
    """Braille canvas: every text cell holds 2x4 dots."""

    def __init__(self, cols, rows):
        self.cols, self.rows = cols, rows
        self.w, self.h = cols * 2, rows * 4
        self.cells = [[0] * cols for _ in range(rows)]

    def dot(self, x, y):
        if 0 <= x < self.w and 0 <= y < self.h:
            self.cells[y // 4][x // 2] |= DOT[y % 4][x % 2]

    def line(self, x0, y0, x1, y1):  # Bresenham
        dx, dy = abs(x1 - x0), -abs(y1 - y0)
        sx = 1 if x0 < x1 else -1
        sy = 1 if y0 < y1 else -1
        err = dx + dy
        while True:
            self.dot(x0, y0)
            if x0 == x1 and y0 == y1:
                break
            e2 = 2 * err
            if e2 >= dy:
                err += dy
                x0 += sx
            if e2 <= dx:
                err += dx
                y0 += sy


def nice_step(raw):
    base = 10 ** math.floor(math.log10(raw))
    for m in (1, 2, 2.5, 5, 10):
        if m * base >= raw:
            return m * base
    return 10 * base


def fmt(v):
    return str(int(round(v))) if abs(v - round(v)) < 1e-9 else f"{v:g}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--last", type=int, default=40, help="contests to show")
    ap.add_argument("--rows", type=int, default=8, help="chart height in text rows")
    ap.add_argument("--cols", type=int, default=0, help="plot width (0 = auto)")
    ap.add_argument("--indent", type=int, default=4)
    ap.add_argument("--step", action="store_true", help="hold rating until next contest")
    ap.add_argument("--no-guide", action="store_true", help="hide last-price dotted line")
    ap.add_argument("--no-color", action="store_true")
    a = ap.parse_args()

    pts = []
    for raw in sys.stdin:
        parts = raw.split()
        try:
            if len(parts) >= 2:
                pts.append((int(float(parts[0])), float(parts[1])))
            elif len(parts) == 1:
                pts.append((0, float(parts[0])))
        except ValueError:
            continue
    pts = pts[-a.last:]
    if not pts:
        return
    vals = [v for _, v in pts]
    n = len(vals)
    last = vals[-1]
    prev = vals[-2] if n > 1 else last
    hi_v, lo_v = max(vals), min(vals)

    color = not a.no_color and "NO_COLOR" not in os.environ
    up = last >= vals[0]
    C = {
        "line": "\033[38;5;78m" if up else "\033[38;5;203m",
        "tag": f"\033[{rank_of(last)[2]};48;5;{rank_of(last)[1]}m",
        "dim": "\033[90m",
        "bold": "\033[1m",
        "up": "\033[38;5;78m",
        "down": "\033[38;5;203m",
        "r": "\033[0m",
    }
    if not color:
        C = {k: "" for k in C}

    # ---- header -----------------------------------------------------------
    d = last - prev
    arrow = ("▲ " if d > 0 else "▼ " if d < 0 else "• ") + fmt(abs(d))
    dcol = C["up"] if d > 0 else C["down"] if d < 0 else C["dim"]
    pad = " " * a.indent
    print(f"{pad}{C['bold']}Rating{C['r']}  {C['bold']}{fmt(last)}{C['r']}  "
          f"{dcol}{arrow}{C['r']}  "
          f"{C['dim']}high {fmt(hi_v)}  low {fmt(lo_v)}  last {n} contest{'s' if n != 1 else ''}{C['r']}")

    if n < 2:
        return

    # ---- geometry ---------------------------------------------------------
    term = shutil.get_terminal_size((100, 24)).columns
    axis_w = len(fmt(hi_v)) + 3  # room for tick labels and the price tag
    cols = a.cols or max(20, min(60, term - a.indent - axis_w - 2))
    rows = max(3, a.rows)
    cv, guide = Canvas(cols, rows), Canvas(cols, rows)

    span = hi_v - lo_v
    margin = span * 0.06 if span else 5.0
    top, bot = hi_v + margin, lo_v - margin

    def ydot(v):
        return round((top - v) / (top - bot) * (cv.h - 1))

    xs = [round(i * (cv.w - 1) / (n - 1)) for i in range(n)]
    ys = [ydot(v) for v in vals]

    # ---- draw -------------------------------------------------------------
    if not a.no_guide:
        for x in range(0, cv.w, 4):
            guide.dot(x, ys[-1])
    for i in range(n - 1):
        if a.step:
            cv.line(xs[i], ys[i], xs[i + 1], ys[i])
            cv.line(xs[i + 1], ys[i], xs[i + 1], ys[i + 1])
        else:
            cv.line(xs[i], ys[i], xs[i + 1], ys[i + 1])
    for dx in (-1, 0):                      # fat dot on the latest point
        for dy in (0, 1):
            cv.dot(xs[-1] + dx, min(ys[-1] + dy, cv.h - 1))

    # ---- axis labels (right side, like a price scale) -----------------------
    labels = {}
    step = nice_step((top - bot) / max(2, rows // 2))
    t = math.ceil(bot / step) * step
    used = set()
    while t <= top:
        r = min(rows - 1, max(0, ydot(t) // 4))
        if r not in used and r != ys[-1] // 4:
            labels[r] = fmt(t)
            used.add(r)
        t += step
    tag_row = ys[-1] // 4

    # ---- render -----------------------------------------------------------
    for r in range(rows):
        out = []
        for c in range(cols):
            m, g = cv.cells[r][c], guide.cells[r][c]
            if m:
                out.append(C["line"] + chr(0x2800 + m) + C["r"])
            elif g:
                out.append(C["dim"] + chr(0x2800 + g) + C["r"])
            else:
                out.append(" ")
        side = ""
        if r == tag_row:
            side = f" {C['tag']} {fmt(last)} {C['r']}"
        elif r in labels:
            side = f" {C['dim']}{labels[r]}{C['r']}"
        print(pad + "".join(out) + side)

    # ---- footer: dates ----------------------------------------------------
    if pts[0][0] and pts[-1][0]:
        l = datetime.fromtimestamp(pts[0][0]).strftime("%b %Y")
        rr = datetime.fromtimestamp(pts[-1][0]).strftime("%b %Y")
        gap = max(1, cols - len(l) - len(rr))
        print(f"{pad}{C['dim']}{l}{' ' * gap}{rr}{C['r']}")


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        pass
