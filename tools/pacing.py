#!/usr/bin/env python3
"""Frame pacing during motion: how many display frames were missed while the island moved.

usage: python3 -I tools/pacing.py <run-dir> [<run-dir> ...]

ScreenCaptureKit delivers a frame only when pixels change. In the slow tail of a spring,
consecutive frames can be pixel-identical, so a gap there is not a drop. Only gaps between
frames that both move the outline by at least 2 px per frame (fast motion) count as missed.
"""
import csv
import os
import sys

FRAME = 1 / 60


def segments(rows, gap=0.12):
    out, cur, prev = [], None, None
    for r in rows:
        if prev is not None:
            changed = abs(r["w"] - prev["w"]) >= 0.5 or abs(r["h"] - prev["h"]) >= 0.5
            if changed:
                if cur is None or r["t"] - cur[-1]["t"] > gap:
                    if cur:
                        out.append(cur)
                    cur = [prev]
                cur.append(r)
        prev = r
    if cur:
        out.append(cur)
    return out


total_intervals = total_missed = 0
for run in sys.argv[1:]:
    rows = []
    with open(os.path.join(run, "frames.csv")) as f:
        for r in csv.DictReader(f):
            rows.append({"t": float(r["t"]), "w": float(r["width"] or 0), "h": float(r["height"] or 0)})
    missed = intervals = 0
    for seg in segments(rows):
        for prev, a, b, nxt in zip(seg, seg[1:], seg[2:], seg[3:]):
            def speed(x, y):
                return max(abs(y["w"] - x["w"]), abs(y["h"] - x["h"])) / max(1, round((y["t"] - x["t"]) / FRAME))
            if speed(prev, a) < 2 or speed(b, nxt) < 2:
                continue
            dt = b["t"] - a["t"]
            intervals += 1
            if dt > FRAME * 1.5:
                missed += round(dt / FRAME) - 1
    total_intervals += intervals
    total_missed += missed
    print(f"{os.path.basename(run)}: {intervals} moving frame intervals, {missed} missed frames")
print(f"total: {total_intervals} intervals, {total_missed} missed ({100 * total_missed / max(1, total_intervals + total_missed):.1f}% of frames)")
