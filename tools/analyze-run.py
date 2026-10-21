#!/usr/bin/env python3
"""Turn a lilt-probe scenario run into motion segments.

usage: python3 -I tools/analyze-run.py <run-dir> [--gap 0.12] [--json out.json]

A segment is a run of frames in which the island outline keeps changing, closed by
`--gap` seconds without change. For each segment it reports the triggering event,
latency from that event, duration, start/end/peak size, overshoot and how the
change progressed at fixed fractions of the segment (to compare easing curves).
"""
import argparse
import csv
import json
import math
import os


def load(run):
    frames = []
    with open(os.path.join(run, "frames.csv")) as f:
        for r in csv.DictReader(f):
            w = float(r["width"] or 0)
            h = float(r["height"] or 0)
            frames.append({
                "t": float(r["t"]), "w": w, "h": h,
                "x0": float(r["min_x"]) if r["min_x"] else None,
                "bw": float(r["bottom_w0"]) if r.get("bottom_w0") else 0.0,
            })
    events = []
    path = os.path.join(run, "events.csv")
    if os.path.exists(path):
        with open(path) as f:
            for r in csv.DictReader(f):
                events.append({"t": float(r["t"]), "action": r["action"], "detail": r["detail"]})
    return frames, events


def segments(frames, gap):
    out = []
    current = None
    prev = None
    for fr in frames:
        if prev is not None:
            changed = abs(fr["w"] - prev["w"]) >= 0.5 or abs(fr["h"] - prev["h"]) >= 0.5
            if changed:
                if current is None or fr["t"] - current["last_change"] > gap:
                    if current:
                        out.append(current)
                    current = {"start_frame": prev, "frames": [prev], "last_change": fr["t"]}
                current["frames"].append(fr)
                current["last_change"] = fr["t"]
            elif current is not None and fr["t"] - current["last_change"] <= gap:
                current["frames"].append(fr)
        prev = fr
    if current:
        out.append(current)
    return out


def spring_value(t, response, zeta):
    """Normalized step response of a spring at rest (SwiftUI's response/damping convention)."""
    if t <= 0:
        return 0.0
    w = 2 * math.pi / response
    if zeta < 1:
        wd = w * math.sqrt(1 - zeta * zeta)
        return 1 - math.exp(-zeta * w * t) * (math.cos(wd * t) + zeta * w / wd * math.sin(wd * t))
    if zeta == 1:
        return 1 - math.exp(-w * t) * (1 + w * t)
    wd = w * math.sqrt(zeta * zeta - 1)
    return 1 - math.exp(-zeta * w * t) * (math.cosh(wd * t) + zeta * w / wd * math.sinh(wd * t))


def fit_spring(frames, axis):
    """Least-squares fit of (response, damping ratio, start offset) to one axis of a segment."""
    a, b = frames[0][axis], frames[-1][axis]
    span = b - a
    if abs(span) < 20:
        return None
    t0 = frames[0]["t"]
    pts = [(f["t"] - t0, (f[axis] - a) / span) for f in frames]
    best = None
    for offset in (-0.016, -0.008, 0.0, 0.008, 0.016):
        for ri in range(15, 91):
            response = ri / 100
            for zi in range(40, 131, 2):
                zeta = zi / 100
                err = 0.0
                for t, y in pts:
                    d = spring_value(t - offset, response, zeta) - y
                    err += d * d
                if best is None or err < best[0]:
                    best = (err, response, zeta, offset)
    err, response, zeta, offset = best
    rms = math.sqrt(err / len(pts))
    return {"response": response, "damping": zeta, "offset_ms": round(offset * 1000), "rms": round(rms, 4)}


def describe(seg, events):
    fs = seg["frames"]
    start, end = fs[0], fs[-1]
    t0 = start["t"]
    # the settled value is the last frame of the segment
    trigger = None
    for e in events:
        if e["t"] <= t0 + 0.02:
            trigger = e
    res = {
        "t_start": round(t0, 4),
        "t_settle": round(seg["last_change"], 4),
        "duration_ms": round((seg["last_change"] - t0) * 1000, 1),
        "frames": len(fs),
        "from": [start["w"], start["h"]],
        "to": [end["w"], end["h"]],
        "trigger": f'{trigger["action"]} {trigger["detail"]}'.strip() if trigger else None,
        "latency_ms": round((t0 - trigger["t"]) * 1000, 1) if trigger else None,
    }
    for axis in ("w", "h"):
        fit = fit_spring(fs, axis)
        if fit:
            res[f"fit_{axis}"] = fit
    for axis, key in (("w", 0), ("h", 1)):
        a, b = start[axis], end[axis]
        span = b - a
        values = [f[axis] for f in fs]
        if abs(span) >= 1:
            peak = max(values) if span > 0 else min(values)
            res[f"overshoot_{axis}_pct"] = round((peak - b) / span * 100, 1)
            # time to reach 50/90/98 percent of the change
            for frac in (0.5, 0.9, 0.98):
                hit = next((f["t"] for f in fs if (f[axis] - a) / span >= frac), None)
                res[f"t{int(frac*100)}_{axis}_ms"] = round((hit - t0) * 1000, 1) if hit is not None else None
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--gap", type=float, default=0.12)
    ap.add_argument("--json")
    args = ap.parse_args()
    frames, events = load(args.run)
    segs = [describe(s, events) for s in segments(frames, args.gap)]
    print(f"{os.path.basename(os.path.normpath(args.run))}: {len(frames)} frames, {len(segs)} motion segments")
    for e in events:
        print(f"  event t={e['t']:.3f} {e['action']} {e['detail']}")
    for s in segs:
        extra = " ".join(f"{k}={v}" for k, v in s.items() if k.startswith(("overshoot", "t98")))
        for axis in ("w", "h"):
            fit = s.get(f"fit_{axis}")
            if fit:
                extra += f" fit_{axis}=(resp {fit['response']:.2f}, damp {fit['damping']:.2f}, rms {fit['rms']})"
        print(f"  seg t={s['t_start']:.3f} dur={s['duration_ms']}ms frames={s['frames']} {s['from']} -> {s['to']} "
              f"trigger=[{s['trigger']}] latency={s['latency_ms']}ms {extra}")
    if args.json:
        with open(args.json, "w") as f:
            json.dump({"run": args.run, "segments": segs, "events": events}, f, indent=1)


if __name__ == "__main__":
    main()
