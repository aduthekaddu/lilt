#!/usr/bin/env python3
"""Recover the constant arguments of animation calls from an arm64 disassembly.

usage: python3 -I tools/anim-constants.py <macho> <llvm-objdump --macho -d output> [--json out.json]

Walks the disassembly linearly, tracking constants materialized into general and
floating-point registers (mov/movk, fmov, movi, adrp/add/ldr), and records the
argument registers at every call to a SwiftUI animation API stub or to
objc_msgSend with an animation selector. Values a register received from
anywhere else (a computation, a load from a non-constant address) are reported
as None. This is a heuristic: it reads straight-line code and resets at returns.
"""
import argparse
import collections
import json
import os
import re
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import swiftmeta  # noqa: E402

SWIFT_TARGETS = {
    "$s7SwiftUI9AnimationV6spring8response15dampingFraction13blendDurationACSd_S2dtFZ": ("Animation.spring(response:dampingFraction:blendDuration:)", "ddd"),
    "$s7SwiftUI9AnimationV6spring_13blendDurationAcA6SpringV_SdtFZ": ("Animation.spring(_:blendDuration:)", "d"),
    "$s7SwiftUI6SpringV8duration6bounceACSd_SdtcfC": ("Spring(duration:bounce:)", "dd"),
    "$s7SwiftUI6SpringV8response12dampingRatioACSd_SdtcfC": ("Spring(response:dampingRatio:)", "dd"),
    "$s7SwiftUI9AnimationV6spring8duration6bounce13blendDurationACSd_S2dtFZ": ("Animation.spring(duration:bounce:blendDuration:)", "ddd"),
    "$s7SwiftUI9AnimationV6smooth8duration11extraBounceACSd_SdtFZ": ("Animation.smooth(duration:extraBounce:)", "dd"),
    "$s7SwiftUI9AnimationV6snappy8duration11extraBounceACSd_SdtFZ": ("Animation.snappy(duration:extraBounce:)", "dd"),
    "$s7SwiftUI9AnimationV6bouncy8duration11extraBounceACSd_SdtFZ": ("Animation.bouncy(duration:extraBounce:)", "dd"),
    "$s7SwiftUI9AnimationV17interactiveSpring8response15dampingFraction13blendDurationACSd_S2dtFZ": ("Animation.interactiveSpring(response:dampingFraction:blendDuration:)", "ddd"),
    "$s7SwiftUI9AnimationV19interpolatingSpring4mass9stiffness7damping15initialVelocityACSd_S3dtFZ": ("Animation.interpolatingSpring(mass:stiffness:damping:initialVelocity:)", "dddd"),
    "$s7SwiftUI9AnimationV19interpolatingSpring8duration6bounce15initialVelocityACSd_S2dtFZ": ("Animation.interpolatingSpring(duration:bounce:initialVelocity:)", "ddd"),
    "$s7SwiftUI9AnimationV9easeInOut8durationACSd_tFZ": ("Animation.easeInOut(duration:)", "d"),
    "$s7SwiftUI9AnimationV7easeOut8durationACSd_tFZ": ("Animation.easeOut(duration:)", "d"),
    "$s7SwiftUI9AnimationV6easeIn8durationACSd_tFZ": ("Animation.easeIn(duration:)", "d"),
    "$s7SwiftUI9AnimationV6linear8durationACSd_tFZ": ("Animation.linear(duration:)", "d"),
    "$s7SwiftUI9AnimationV11timingCurve___8durationACSd_S3dSdtFZ": ("Animation.timingCurve(_:_:_:_:duration:)", "ddddd"),
    "$s7SwiftUI9AnimationV5delayyACSdF": ("Animation.delay(_:)", "d"),
    "$s7SwiftUI9AnimationV5speedyACSdF": ("Animation.speed(_:)", "d"),
    "$s7SwiftUI14SpringKeyframeV_8duration6spring13startVelocityACyxGx_SdSgAA0C0VxSgtcfC": ("SpringKeyframe.init", "d"),
}
SELECTORS = {
    "setDamping:", "setStiffness:", "setMass:", "setInitialVelocity:", "setDuration:", "setSpeed:",
    "setBeginTime:", "initWithPerceptualDuration:bounce:", "setAnimationDuration:",
    "functionWithControlPoints::::", "setAllowsImplicitAnimation:",
}
# "100000c48:\t01 00 00 14\tb\t0x100000c4c ; symbol stub for: _..." -- llvm-objdump --macho -d
# prints the four instruction bytes between the address and the mnemonic unless it was given
# --no-show-raw-insn, so they are optional here and never taken for the mnemonic.
LINE = re.compile(r"^([0-9a-f]+):\s+(?:(?:[0-9a-f]{2} ){3}[0-9a-f]{2}\s+)?(\S+)\s*(.*?)\s*(?:;\s*(.*))?$")
VOLATILE_X = [f"x{i}" for i in range(19)]
VOLATILE_D = [f"d{i}" for i in range(8)] + [f"s{i}" for i in range(8)]


class Memory:
    def __init__(self, path):
        with open(path, "rb") as f:
            data = f.read()
        self.macho = swiftmeta.MachO(data, _Report())

    def u64(self, address):
        try:
            if address in self.macho.fixups:
                value = self.macho.fixups[address]
                return value if isinstance(value, int) else None
            return self.macho.at("Q", address)[0]
        except Exception:
            return None

    def f64(self, address):
        bits = self.u64(address)
        return struct.unpack("<d", struct.pack("<Q", bits))[0] if bits is not None else None

    def cstring(self, address):
        try:
            return self.macho.cstring(address)
        except Exception:
            return None


class _Report:
    def error(self, *_):
        pass

    def limit(self, *_):
        pass


def imm(text):
    text = text.strip().lstrip("#")
    value = int(text, 16) if "0x" in text else int(text)
    return value & 0xFFFFFFFFFFFFFFFF


def as_double(bits):
    return struct.unpack("<d", struct.pack("<Q", bits & 0xFFFFFFFFFFFFFFFF))[0]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("macho")
    ap.add_argument("disassembly")
    ap.add_argument("--json")
    args = ap.parse_args()
    mem = Memory(args.macho)
    x = {}
    d = {}
    calls = []
    with open(args.disassembly, errors="replace") as f:
        for raw in f:
            m = LINE.match(raw.rstrip("\n"))
            if not m:
                continue
            addr, op, operands, comment = m.group(1), m.group(2), m.group(3), m.group(4) or ""
            ops = [o.strip() for o in re.split(r",(?![^\[]*\])", operands)] if operands else []
            dst = ops[0] if ops else None
            try:
                if op == "mov" and len(ops) == 2 and ops[0].startswith("x") and ops[1].startswith("#"):
                    x[ops[0]] = imm(ops[1])
                    continue
                if op == "mov" and len(ops) == 2 and ops[0].startswith("x") and ops[1].startswith("x"):
                    x[ops[0]] = x.get(ops[1])
                    continue
                if op == "movk" and ops[0].startswith("x"):
                    shift = int(re.search(r"lsl #(\d+)", operands).group(1)) if "lsl" in operands else 0
                    base = x.get(ops[0])
                    if base is not None:
                        value = imm(ops[1].split()[0])
                        x[ops[0]] = (base & ~(0xFFFF << shift) | (value << shift)) & 0xFFFFFFFFFFFFFFFF
                    continue
                if op == "adrp":
                    hit = re.search(r"0x[0-9a-f]+", comment)
                    x[ops[0]] = int(hit.group(0), 16) if hit else None
                    continue
                if op == "add" and len(ops) == 3 and ops[0].startswith("x") and ops[2].startswith("#"):
                    base = x.get(ops[1])
                    x[ops[0]] = base + imm(ops[2]) if base is not None else None
                    continue
                if op in ("ldr", "ldur") and ops and ops[0][0] in "xd" and len(ops) == 2:
                    mm = re.match(r"\[(x\d+|sp|x29)(?:,\s*#(-?(?:0x)?[0-9a-f]+))?\]$", ops[1])
                    base = x.get(mm.group(1)) if mm else None
                    target = base + (int(mm.group(2), 0) if mm and mm.group(2) else 0) if base is not None else None
                    if ops[0].startswith("x"):
                        x[ops[0]] = mem.u64(target) if target else None
                    else:
                        d[ops[0]] = mem.f64(target) if target else None
                    continue
                if op == "fmov" and len(ops) == 2:
                    if ops[1].startswith("#"):
                        d[ops[0]] = float(ops[1][1:])
                    elif ops[1].startswith("x"):
                        bits = x.get(ops[1])
                        d[ops[0]] = as_double(bits) if bits is not None else None
                    elif ops[1].startswith("w"):
                        bits = x.get("x" + ops[1][1:])
                        d[ops[0]] = struct.unpack("<f", struct.pack("<I", bits & 0xFFFFFFFF))[0] if bits is not None else None
                    elif ops[1][0] in "ds":
                        d[ops[0]] = d.get(ops[1])
                    continue
                if op.startswith("movi") and ops and "#0" in operands:
                    reg = ops[0]
                    if reg.startswith("v"):
                        reg = "d" + re.sub(r"\D", "", reg.split(".")[0])
                    d[reg] = 0.0
                    continue
                if op in ("bl", "b") and ("symbol stub for:" in comment or "_objc_msgSend" in comment):
                    sym = comment.split("symbol stub for:")[-1].strip().lstrip("_") if "symbol stub for:" in comment else ""
                    if sym in SWIFT_TARGETS:
                        name, sig = SWIFT_TARGETS[sym]
                        values = [d.get(f"d{i}") for i in range(len(sig))]
                        calls.append({"address": "0x" + addr, "call": name, "args": values})
                    elif sym == "objc_msgSend":
                        sel_ptr = x.get("x1")
                        sel = mem.cstring(sel_ptr) if sel_ptr else None
                        if sel in SELECTORS:
                            values = [d.get(f"d{i}") for i in range(4)]
                            fvals = [d.get(f"s{i}") for i in range(4)]
                            calls.append({"address": "0x" + addr, "call": f"objc {sel}", "args": values, "float_args": fvals})
                    for r in VOLATILE_X:
                        x.pop(r, None)
                    for r in VOLATILE_D:
                        d.pop(r, None)
                    continue
                if op in ("bl", "blr", "br"):
                    for r in VOLATILE_X:
                        x.pop(r, None)
                    for r in VOLATILE_D:
                        d.pop(r, None)
                    continue
                if op in ("ret", "b") or op.startswith("b.") is False and op == "retab":
                    x.clear()
                    d.clear()
                    continue
                if dst:
                    if dst.startswith("x") or dst.startswith("w"):
                        x.pop("x" + dst[1:], None)
                    elif dst[0] in "dsqv":
                        d.pop("d" + re.sub(r"\D", "", dst.split(".")[0]), None)
                        d.pop("s" + re.sub(r"\D", "", dst.split(".")[0]), None)
            except (ValueError, AttributeError, IndexError):
                if dst:
                    x.pop(dst, None)
                    d.pop(dst, None)
    summary = collections.Counter()
    for c in calls:
        key = (c["call"], tuple(None if v is None else round(v, 4) for v in c["args"]))
        summary[key] += 1
    for (call, values), n in sorted(summary.items(), key=lambda kv: (kv[0][0], -kv[1])):
        print(f"{n:4d}x {call} {list(values)}")
    if args.json:
        with open(args.json, "w") as f:
            json.dump(calls, f, indent=1)


if __name__ == "__main__":
    main()
