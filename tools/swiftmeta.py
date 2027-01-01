#!/usr/bin/env python3
"""Read Swift reflection records from a Mach-O file without loading its code.

Usage: python3 -I tools/swiftmeta.py App --out metadata.json [--text]

Layouts: swiftlang/swift include/swift/{ABI/Metadata.h,ABI/MetadataValues.h,
RemoteInspection/Records.h}, and Apple's mach-o/fixup-chains.h.
"""

import argparse
from bisect import bisect_right
from collections import defaultdict
from dataclasses import dataclass
import json
import mmap
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import time
import zlib


class DecodeError(ValueError):
    """A reference or record lies outside the file or has an invalid layout."""


@dataclass(frozen=True)
class Segment:
    address: int
    size: int
    offset: int
    file_size: int


@dataclass(frozen=True)
class Section:
    address: int
    size: int


@dataclass
class DemangleJob:
    token: str
    candidate: str
    fallback: str
    replacements: dict
    module: str = ""


def raw_string(data):
    return "".join(chr(b) if 32 <= b < 127 else f"\\x{b:02x}" for b in data)


def mangled_module(name):
    name = name.removeprefix("_").removeprefix("$s").removeprefix("$S")
    if name.startswith("So"):
        return "__C"
    if name.startswith(("s", "S")):
        return "Swift"
    match = re.match(r"(\d+)", name)
    if match and len(match[0]) <= len(str(len(name))):
        start = match.end()
        length = int(match[0])
        if start + length <= len(name):
            return name[start:start + length]
    return ""


class MachO:
    """Map unslid virtual addresses to bytes in the selected 64-bit slice."""

    def __init__(self, data, report):
        self.data = data
        self.report = report
        self.base = 0
        self.size = len(data)
        self.arch = "unknown"
        self.sections = {}
        self.segments = []
        self.fixups = {}
        self.chained = []
        self.dyld_info = False
        self.select_slice()
        if self.read(0, 4) != b"\xcf\xfa\xed\xfe":
            raise DecodeError("expected a little-endian 64-bit Mach-O")
        cpu, _, _, count, command_bytes = self.unpack("IIIII", 4)
        self.arch = {0x100000C: "arm64", 0x1000007: "x86_64"}.get(cpu, hex(cpu))
        end = 32 + command_bytes
        self.check_range(32, command_bytes)
        cursor = 32
        for _ in range(count):
            try:
                command, size = self.unpack("II", cursor)
                if size < 8 or cursor + size > end:
                    raise DecodeError("invalid load command size")
                if command == 0x19:
                    self.segment(cursor, size)
                elif command == 0x80000034:
                    if size < 16:
                        raise DecodeError("truncated chained-fixups load command")
                    self.chained.append(self.unpack("II", cursor + 8))
                elif command in (0x22, 0x80000022):
                    self.dyld_info = True
            except DecodeError as exc:
                report.error(f"load command: {exc}")
                break
            cursor += size
        self.segments.sort(key=lambda s: s.address)
        self.addresses = [s.address for s in self.segments]
        bases = [s.address for s in self.segments if s.offset == 0 and s.file_size]
        if not bases:
            raise DecodeError("no file-backed Mach-O header segment")
        self.image_base = min(bases)
        if self.dyld_info:
            report.limit("LC_DYLD_INFO[_ONLY] bind opcodes are not decoded; "
                         "external references without chained fixups remain raw.")
        for offset, size in self.chained:
            try:
                self.chained_fixups(offset, size)
            except (DecodeError, UnicodeError, zlib.error) as exc:
                report.error(f"chained fixups: {exc}")

    def check_range(self, offset, size):
        if offset < 0 or size < 0 or offset + size > self.size:
            raise DecodeError(f"file range {offset:#x}+{size:#x} is out of bounds")

    def read(self, offset, size):
        self.check_range(offset, size)
        return self.data[self.base + offset:self.base + offset + size]

    def unpack(self, fmt, offset):
        size = struct.calcsize("<" + fmt)
        if offset < 0 or offset + size > self.size:
            raise DecodeError(f"truncated {fmt} at file offset {offset:#x}")
        return struct.unpack_from("<" + fmt, self.data, self.base + offset)

    def select_slice(self):
        magic = self.read(0, 4)
        fat = {b"\xca\xfe\xba\xbe": (">", False),
               b"\xca\xfe\xba\xbf": (">", True),
               b"\xbe\xba\xfe\xca": ("<", False),
               b"\xbf\xba\xfe\xca": ("<", True)}
        if magic not in fat:
            return
        endian, wide = fat[magic]
        count = struct.unpack(endian + "I", self.read(4, 4))[0]
        stride = 32 if wide else 20
        self.check_range(8, count * stride)
        slices = []
        for i in range(count):
            fmt = endian + ("IIQQII" if wide else "IIIII")
            cpu, subtype, offset, size, *_ = struct.unpack(
                fmt, self.read(8 + i * stride, stride))
            if cpu == 0x100000C:
                slices.append((subtype & 0xFFFFFF != 0, offset, size))
        if not slices:
            raise DecodeError("universal binary has no arm64 slice")
        _, offset, size = min(slices)
        self.check_range(offset, size)
        self.base, self.size = offset, size

    def segment(self, offset, command_size):
        if command_size < 72:
            raise DecodeError("truncated segment command")
        address, size, file_offset, file_size = self.unpack("QQQQ", offset + 24)
        count = self.unpack("I", offset + 64)[0]
        if 72 + count * 80 > command_size:
            raise DecodeError("section table exceeds segment command")
        self.check_range(file_offset, file_size)
        self.segments.append(Segment(address, size, file_offset, file_size))
        for i in range(count):
            pos = offset + 72 + i * 80
            section, segment = self.unpack("16s16s", pos)
            key = (segment.rstrip(b"\0").decode("ascii", "replace"),
                   section.rstrip(b"\0").decode("ascii", "replace"))
            section_address, section_size = self.unpack("QQ", pos + 32)
            self.sections[key] = Section(section_address, section_size)

    def file_range(self, address, size=1):
        index = bisect_right(self.addresses, address) - 1
        if index >= 0:
            seg = self.segments[index]
            delta = address - seg.address
            if 0 <= delta and delta + size <= seg.file_size:
                return seg.offset + delta, seg.offset + seg.file_size
        raise DecodeError(f"unmapped virtual address {address:#x}+{size:#x}")

    def at(self, fmt, address):
        offset, _ = self.file_range(address, struct.calcsize("<" + fmt))
        return self.unpack(fmt, offset)

    def relative(self, address, mask=0, indirect=False, nullable=False):
        value = self.at("i", address)[0]
        if value == 0 and nullable:
            return None
        target = address + (value & ~mask)
        return self.pointer(target) if indirect and value & 1 else target

    def pointer(self, address):
        if address in self.fixups:
            return self.fixups[address]
        value = self.at("Q", address)[0]
        if not value:
            raise DecodeError(f"unresolved pointer at {address:#x}")
        return value

    def cstring(self, address):
        offset, end = self.file_range(address)
        stop = self.data.find(b"\0", self.base + offset, self.base + end)
        if stop < 0:
            raise DecodeError(f"unterminated string at {address:#x}")
        return self.data[self.base + offset:stop].decode("utf-8", "strict")

    def chained_fixups(self, offset, size):
        self.check_range(offset, size)

        def get(fmt, pos):
            if pos < offset or pos + struct.calcsize("<" + fmt) > offset + size:
                raise DecodeError("chained-fixups payload is truncated")
            return self.unpack(fmt, pos)

        version, starts, imports, symbols, count, fmt, symbol_fmt = get("7I", offset)
        if version != 0 or fmt not in (1, 2, 3) or symbol_fmt not in (0, 1):
            self.report.limit(f"Unsupported chained-fixups header: "
                              f"version={version}, imports={fmt}, symbols={symbol_fmt}.")
            return
        if symbols > size:
            raise DecodeError("symbol pool is out of bounds")
        pool = self.read(offset + symbols, size - symbols)
        if symbol_fmt == 1:
            pool = zlib.decompress(pool)
        imported = []
        stride = {1: 4, 2: 8, 3: 16}[fmt]
        for i in range(count):
            pos = offset + imports + i * stride
            values = get({1: "I", 2: "Ii", 3: "Qq"}[fmt], pos)
            name_offset = values[0] >> (32 if fmt == 3 else 9)
            stop = pool.find(b"\0", name_offset)
            if name_offset >= len(pool) or stop < 0:
                raise DecodeError("invalid import symbol name")
            imported.append(pool[name_offset:stop].decode("utf-8", "strict"))
            if fmt != 1 and values[1]:
                self.report.limit("Nonzero chained import addends are ignored in symbol names.")
        starts += offset
        segment_count = get("I", starts)[0]
        for i in range(segment_count):
            entry = get("I", starts + 4 + i * 4)[0]
            if not entry:
                continue
            try:
                pos = starts + entry
                length, page_size, pointer_fmt, segment_offset, _, pages = get("IHHQIH", pos)
                if pos + length > offset + size:
                    raise DecodeError("chain segment table is out of bounds")
                if length < 22 + pages * 2 or page_size == 0:
                    raise DecodeError("invalid chain page table")
                if pointer_fmt not in (2, 6):
                    self.report.limit(f"Unsupported chained pointer format {pointer_fmt}.")
                    continue
                for page in range(pages):
                    start = get("H", pos + 22 + page * 2)[0]
                    if start == 0xFFFF:
                        continue
                    page_starts = [start]
                    if start & 0x8000:
                        page_starts = []
                        index = start & 0x7FFF
                        while True:
                            if 22 + index * 2 + 2 > length:
                                raise DecodeError("chain overflow table is out of bounds")
                            value = get("H", pos + 22 + index * 2)[0]
                            page_starts.append(value & 0x7FFF)
                            index += 1
                            if value & 0x8000:
                                break
                    page_address = self.image_base + segment_offset + page * page_size
                    for start in page_starts:
                        try:
                            self.chain(page_address, page_size, start, pointer_fmt, imported)
                        except DecodeError as exc:
                            self.report.error(f"chain page {page}: {exc}")
            except DecodeError as exc:
                self.report.error(f"chain segment {i}: {exc}")

    def chain(self, page, size, start, fmt, imported):
        while True:
            if start + 8 > size:
                raise DecodeError("chained pointer leaves its page")
            address = page + start
            value = self.at("Q", address)[0]
            if value >> 63:
                ordinal = value & 0xFFFFFF
                if ordinal >= len(imported):
                    raise DecodeError("chained bind ordinal is out of bounds")
                self.fixups[address] = imported[ordinal]
                if (value >> 24) & 0xFF:
                    self.report.limit("Nonzero chained pointer addends are ignored in symbol names.")
            else:
                target = value & ((1 << 36) - 1)
                high = ((value >> 36) & 0xFF) << 56
                self.fixups[address] = (target + (self.image_base if fmt == 6 else 0)) | high
            step = ((value >> 51) & 0xFFF) * 4
            if not step:
                break
            start += step


class Decoder:
    TOKEN = re.compile(r"@@swiftmeta\d+@@")
    KINDS = {16: "class", 17: "struct", 18: "enum"}

    def __init__(self, binary):
        self.result = {"binary": str(binary), "arch": "unknown", "types": [],
                       "protocols": [], "conformances": [], "limitations": [],
                       "stats": {"decode_errors": 0, "error_samples": []}}
        self.names = {}
        self.active_names = set()
        self.mangled = {}
        self.symbols = {}
        self.jobs = []
        self.values = {}
        self.field_descriptors = {}

    def error(self, message):
        stats = self.result["stats"]
        stats["decode_errors"] += 1
        if len(stats["error_samples"]) < 12:
            stats["error_samples"].append(str(message))

    def limit(self, message):
        if message not in self.result["limitations"]:
            self.result["limitations"].append(message)

    def token(self):
        token = f"@@swiftmeta{len(self.values)}@@"
        self.values[token] = token
        return token

    def job(self, candidate, fallback, replacements=None, module=""):
        token = self.token()
        self.jobs.append(DemangleJob(token, candidate, fallback, replacements or {}, module))
        self.values[token] = fallback
        return token

    def symbol_name(self, symbol):
        if symbol not in self.symbols:
            candidate = symbol.removeprefix("_")
            if candidate.startswith(("$s", "$S")):
                self.symbols[symbol] = self.job(candidate, symbol, module=mangled_module(symbol))
            else:
                self.symbols[symbol] = symbol
        return self.symbols[symbol]

    def context_name(self, reference):
        if isinstance(reference, str):
            return self.symbol_name(reference)
        if reference is None:
            return ""
        if reference in self.names:
            return self.names[reference]
        if reference in self.active_names or len(self.active_names) >= 128:
            raise DecodeError("cyclic or excessively deep context parent chain")
        self.active_names.add(reference)
        try:
            flags = self.image.at("I", reference)[0]
            kind = flags & 31
            parent_ref = self.image.relative(reference + 4, 1, True, True)
            parent = self.context_name(parent_ref)
            if kind in (0, 3, 16, 17, 18):
                name = self.image.cstring(self.image.relative(reference + 8))
                if not name:
                    raise DecodeError("empty context name")
                full = f"{parent}.{name}" if parent else name
            elif kind == 1:
                full, _ = self.mangled_name(self.image.relative(reference + 8), qualified=True)
            elif kind in (2, 4):
                full = f"{parent}.<{'anonymous' if kind == 2 else 'opaque'}@{reference:#x}>"
                if kind == 2 and flags & 0x10000:
                    name_pos = reference + 8
                    if flags & 0x80:
                        params, requirements, _, _ = self.image.at("4H", name_pos)
                        name_pos += 8 + ((params + 3) & ~3) + requirements * 12
                    full, _ = self.mangled_name(self.image.relative(name_pos), qualified=True)
            else:
                raise DecodeError(f"unknown context kind {kind} at {reference:#x}")
            self.names[reference] = full
            return full
        finally:
            self.active_names.remove(reference)

    def mangled_name(self, address, qualified=False):
        key = address, qualified
        if key in self.mangled:
            return self.mangled[key]
        offset, end = self.image.file_range(address)
        cursor = offset
        encoded = []
        readable = []
        replacements = {}
        while cursor < end:
            byte = self.image.read(cursor, 1)[0]
            if not byte:
                break
            if byte == 0xFF:
                cursor += 1
                continue
            if 1 <= byte <= 31:
                width = 4 if byte <= 0x17 else 8
                payload = self.image.read(cursor + 1, width)
                if cursor + 1 + width > end:
                    raise DecodeError("symbolic reference crosses the mapped segment")
                if byte in (1, 2):
                    target = address + (cursor - offset) + 1 + struct.unpack("<i", payload)[0]
                    target = self.image.pointer(target) if byte == 2 else target
                    try:
                        name = self.context_name(target)
                        kind = self.image.at("I", target)[0] & 31 if isinstance(target, int) else 17
                        if isinstance(target, str) and target.endswith("Mp"):
                            kind = 3
                    except (DecodeError, UnicodeError, RecursionError) as exc:
                        self.error(f"symbolic reference at {address:#x}: {exc}")
                        name, kind = f"<unresolved@{target}>", 17
                    label = f"SwiftmetaRef{len(replacements):06d}"
                    replacements[label] = name
                    encoded.append(f"s{len(label)}{label}" + {16: "C", 17: "V", 18: "O", 3: "P"}.get(kind, "V"))
                    readable.append(name)
                else:
                    self.limit(f"Symbolic reference kind 0x{byte:02x} is retained raw.")
                    raw = raw_string(bytes([byte]) + payload)
                    encoded.append(raw)
                    readable.append(raw)
                cursor += 1 + width
            else:
                char = chr(byte)
                encoded.append(char)
                readable.append(char)
                cursor += 1
        else:
            raise DecodeError(f"unterminated mangled name at {address:#x}")
        raw = raw_string(self.image.read(offset, cursor - offset))
        candidate = "".join(encoded)
        if not candidate.startswith(("$s", "$S")):
            candidate = "$s" + candidate
        token = self.job(candidate, "".join(readable), replacements,
                         mangled_module(candidate) if qualified and not replacements else "")
        self.mangled[key] = token, raw
        return token, raw

    def relative_mangled(self, address):
        target = self.image.relative(address, nullable=True)
        return self.mangled_name(target) if target is not None else (None, None)

    def records(self, section_name):
        section = self.image.sections.get(("__TEXT", section_name))
        if section is None:
            return
        if section.size % 4:
            self.error(f"{section_name} has a truncated record")
        for pos in range(section.address, section.address + section.size - 3, 4):
            yield pos

    def fields(self, address):
        if address in self.field_descriptors:
            return self.field_descriptors[address]
        section = self.image.sections.get(("__TEXT", "__swift5_fieldmd"))
        if section is None or not (section.address <= address and address + 16 <= section.address + section.size):
            raise DecodeError(f"field descriptor {address:#x} is outside __swift5_fieldmd")
        kind, stride, count = self.image.at("HHI", address + 8)
        if kind > 8:
            raise DecodeError(f"unknown field descriptor kind {kind}")
        if stride < 12 and count:
            raise DecodeError(f"invalid field record stride {stride}")
        if address + 16 + count * stride > section.address + section.size:
            raise DecodeError("field records exceed __swift5_fieldmd")
        superclass, _ = self.relative_mangled(address + 4)
        fields, cases = [], []
        for i in range(count):
            pos = address + 16 + i * stride
            try:
                flags = self.image.at("I", pos)[0]
                name = self.image.cstring(self.image.relative(pos + 8))
                if not name:
                    raise DecodeError("empty field or case name")
                field_type, raw = self.relative_mangled(pos + 4)
                if kind in (2, 3):
                    cases.append({"name": name, "type": field_type,
                                  "mangled_type": raw, "indirect": bool(flags & 1)})
                else:
                    fields.append({"name": name, "mutable": bool(flags & 2),
                                   "type": field_type, "mangled_type": raw})
            except (DecodeError, UnicodeError, RecursionError) as exc:
                self.error(f"field record {pos:#x}: {exc}")
        self.field_descriptors[address] = superclass, fields, cases
        return superclass, fields, cases

    def decode_types(self):
        seen = set()
        for pos in self.records("__swift5_types"):
            try:
                value = self.image.at("i", pos)[0]
                kind = value & 3
                address = pos + (value & ~3)
                if kind == 1:
                    address = self.image.pointer(address)
                elif kind != 0:
                    raise DecodeError(f"unsupported type reference kind {kind}")
                if address in seen:
                    continue
                if isinstance(address, str):
                    self.limit("External entries in __swift5_types have no local field records.")
                    continue
                flags = self.image.at("I", address)[0]
                kind = self.KINDS.get(flags & 31)
                if kind is None:
                    raise DecodeError(f"unexpected nominal descriptor kind {flags & 31}")
                entry = {"kind": kind, "name": self.context_name(address),
                         "generic": bool(flags & 0x80), "superclass": None,
                         "fields": [], "cases": []}
                seen.add(address)
                self.result["types"].append(entry)
                try:
                    field = self.image.relative(address + 16, nullable=True)
                    if field is not None:
                        entry["superclass"], entry["fields"], entry["cases"] = self.fields(field)
                    if kind == "class" and entry["superclass"] is None:
                        entry["superclass"], _ = self.relative_mangled(address + 20)
                except (DecodeError, UnicodeError, RecursionError) as exc:
                    self.error(f"type fields {address:#x}: {exc}")
            except (DecodeError, UnicodeError, RecursionError) as exc:
                self.error(f"type record {pos:#x}: {exc}")

    def decode_protocols(self):
        for pos in self.records("__swift5_protos"):
            try:
                address = self.image.relative(pos, 3, True)
                if isinstance(address, int) and self.image.at("I", address)[0] & 31 != 3:
                    raise DecodeError("protocol reference does not name a protocol descriptor")
                parent = None
                if isinstance(address, int):
                    parent = self.context_name(self.image.relative(address + 4, 1, True, True))
                self.result["protocols"].append({"name": self.context_name(address), "parent": parent})
            except (DecodeError, UnicodeError, RecursionError) as exc:
                self.error(f"protocol record {pos:#x}: {exc}")

    def decode_conformances(self):
        for pos in self.records("__swift5_proto"):
            try:
                address = self.image.relative(pos)
                protocol = self.context_name(self.image.relative(address, 1, True))
                flags = self.image.at("I", address + 12)[0]
                kind = (flags >> 3) & 7
                target = self.image.relative(address + 4)
                if kind == 1:
                    target = self.image.pointer(target)
                if kind in (0, 1):
                    name = self.context_name(target)
                elif kind == 2:
                    name = self.image.cstring(target)
                elif kind == 3:
                    symbol = self.image.pointer(target)
                    if not isinstance(symbol, str):
                        self.limit("Local Objective-C class conformances require Objective-C metadata decoding.")
                        name = f"<ObjC class@{symbol:#x}>"
                    else:
                        name = symbol.removeprefix("_OBJC_CLASS_$_")
                else:
                    raise DecodeError(f"invalid conformance type reference kind {kind}")
                self.result["conformances"].append({"type": name, "protocol": protocol})
            except (DecodeError, UnicodeError, RecursionError) as exc:
                self.error(f"conformance record {pos:#x}: {exc}")

    def demangle(self):
        executable = "/Library/Developer/CommandLineTools/usr/bin/swift-demangle"
        if not Path(executable).is_file():
            executable = shutil.which("swift-demangle")
        if not executable:
            self.limit("swift-demangle is unavailable; mangled fragments are retained raw.")
            return
        candidates = list(dict.fromkeys(job.candidate for job in self.jobs))
        decoded = {}
        for start in range(0, len(candidates), 1000):
            batch = candidates[start:start + 1000]
            try:
                process = subprocess.run([executable, "--simplified", "--compact"],
                                         input="\n".join(batch) + "\n", text=True,
                                         stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                         timeout=20, check=False)
                lines = process.stdout.splitlines()
                if process.returncode or len(lines) != len(batch):
                    self.limit("swift-demangle failed a batch; affected manglings are retained raw.")
                    continue
                decoded.update(zip(batch, lines))
            except (OSError, subprocess.TimeoutExpired):
                self.limit("swift-demangle could not finish; affected manglings are retained raw.")
                break
        successes = 0
        for job in self.jobs:
            value = decoded.get(job.candidate, job.candidate)
            if value == job.candidate:
                continue
            # Simplified demangling can erase function argument and result types.
            if any(label not in value for label in job.replacements):
                continue
            for prefix in ("protocol descriptor for ", "nominal type descriptor for ",
                           "module descriptor ", "extension descriptor for "):
                value = value.removeprefix(prefix)
            if job.module and not value.startswith(job.module + "."):
                value = job.module + "." + value
            if job.replacements:
                pattern = "|".join(map(re.escape, job.replacements))
                value = re.sub(pattern, lambda match: job.replacements[match[0]], value)
            self.values[job.token] = value
            successes += 1
        self.result["stats"]["demangle_jobs"] = len(self.jobs)
        self.result["stats"]["demangled"] = successes
        self.result["stats"]["demangle_processes"] = (len(candidates) + 999) // 1000

    def materialize(self):
        resolved = {}

        def expand(value, active=frozenset()):
            def replace(match):
                marker = match[0]
                if marker in resolved:
                    return resolved[marker]
                if marker not in self.values:
                    return marker
                if marker in active or len(active) >= 128:
                    self.error("cyclic symbolic name")
                    return "<cyclic name>"
                result = expand(self.values[marker], active | {marker})
                resolved[marker] = result
                return result
            return self.TOKEN.sub(replace, value)

        def visit(value):
            if isinstance(value, str):
                return expand(value)
            if isinstance(value, list):
                return [visit(item) for item in value]
            if isinstance(value, dict):
                return {key: visit(item) for key, item in value.items()}
            return value

        for key in ("types", "protocols", "conformances"):
            self.result[key] = visit(self.result[key])

    def decode(self):
        started = time.perf_counter()
        try:
            with open(self.result["binary"], "rb") as stream:
                if stream.seek(0, 2) == 0:
                    raise DecodeError("empty input file")
                with mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as data:
                    self.image = MachO(data, self)
                    self.result["arch"] = self.image.arch
                    self.decode_types()
                    self.decode_protocols()
                    self.decode_conformances()
                    self.demangle()
                    self.materialize()
        except (DecodeError, UnicodeError, OSError, RecursionError) as exc:
            self.error(exc)
        stats = self.result["stats"]
        stats.update(types=len(self.result["types"]),
                     fields=sum(len(t["fields"]) for t in self.result["types"]),
                     cases=sum(len(t["cases"]) for t in self.result["types"]),
                     protocols=len(self.result["protocols"]),
                     conformances=len(self.result["conformances"]),
                     runtime_seconds=round(time.perf_counter() - started, 6))
        return self.result


def print_text(result):
    for entry in result["types"]:
        superclass = " : " + entry["superclass"] if entry["superclass"] else ""
        members = [f"{f['name']}: {f['type'] or '?'}" for f in entry["fields"]]
        members += [f"case {c['name']}" + (f"({c['type']})" if c["type"] else "")
                    for c in entry["cases"]]
        print(f"{entry['kind']} {entry['name']}{superclass}  {{ {'; '.join(members)} }}")
    grouped = defaultdict(list)
    for entry in result["conformances"]:
        grouped[entry["protocol"]].append(entry["type"])
    for protocol, names in sorted(grouped.items()):
        print(f"conforms to {protocol}: {'; '.join(names)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("macho", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--text", action="store_true")
    args = parser.parse_args()
    if args.out.resolve() == args.macho.resolve():
        parser.error("--out must differ from the input binary")
    result = Decoder(args.macho).decode()
    with args.out.open("w", encoding="utf-8") as stream:
        json.dump(result, stream, indent=2, ensure_ascii=True)
        stream.write("\n")
    if args.text:
        print_text(result)
    return 0


if __name__ == "__main__":
    sys.exit(main())
