#!/usr/bin/env python3
"""Stack frames nearest to given times into one image (top-down, in the order given).

usage: python3 -I tools/sheet.py <run-dir> <out.png> <crop WxH> <t_ms> [<t_ms> ...]
"""
import os
import subprocess
import sys


def main():
    run, out, crop = sys.argv[1], sys.argv[2], sys.argv[3]
    times = [int(t) for t in sys.argv[4:]]
    frames_dir = os.path.join(run, "frames")
    files = sorted(os.listdir(frames_dir))

    def stamp(name):
        return int(name.split("_t")[1].replace("ms.png", ""))

    picks = [min(files, key=lambda f: abs(stamp(f) - t)) for t in times]
    w, h = crop.split("x")
    args = []
    for p in picks:
        args += ["-i", os.path.join(frames_dir, p)]
    n = len(picks)
    graph = "".join(f"[{i}:v]crop={w}:{h}:0:0,pad={w}:{int(h)+4}:0:0:red[v{i}];" for i in range(n))
    graph += "".join(f"[v{i}]" for i in range(n)) + f"vstack=inputs={n}[out]"
    subprocess.run(["ffmpeg", "-v", "error", "-y", *args, "-filter_complex", graph, "-map", "[out]", out], check=True)
    for i, p in enumerate(picks):
        print(f"row {i}: {p}")


if __name__ == "__main__":
    main()
