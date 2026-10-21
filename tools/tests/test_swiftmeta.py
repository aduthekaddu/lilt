"""Exercise the decoder against metadata emitted by the installed Swift compiler."""

import json
from pathlib import Path
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "swiftmeta.py"
FIXTURE = """
import SwiftUI

public class Parent {
    public let identifier: Int = 7
    public var enabled: Bool = true
    public init() {}
}
public class Child: Parent {
    public struct Nested: Equatable {
        public var count: Int = 0
        public let title: String = "fixture"
    }
    public var nested: Nested = Nested()
    public let label: String = "child"
}
public enum Choice {
    case plain
    case payload(Child.Nested)
    indirect case recursive(Choice)
}
public struct Box<T> {
    public var value: T
    public let optional: T?
}
public protocol LocalProtocol {}
extension Child.Nested: LocalProtocol {}
extension Child.Nested {
    public struct Deeper { public var ready: Bool = false }
}
public struct Widget: View {
    public var body: some View { Text("fixture") }
}
public struct ExternalFields {
    public var text: Text = Text("stored")
    public var values: [Child.Nested] = []
    public var optional: Child.Nested? = nil
    public var mixed: (Child.Nested, Box<Int>)? = nil
    public var dictionary: [String: Child.Nested] = [:]
    public var callback: ((Child.Nested) -> Box<String>)? = nil
}
public func localType() -> Any.Type {
    struct Local { var number: Int = 1 }
    return Local.self
}
"""


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"),
                     "requires macOS and swiftc with the SwiftUI SDK")
class SwiftmetaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix="swiftmeta-", dir=Path(__file__).parent)
        cls.addClassCleanup(cls.temporary.cleanup)
        cls.root = Path(cls.temporary.name)
        source = cls.root / "Fixture.swift"
        source.write_text(FIXTURE, encoding="utf-8")
        cls.binary = cls.root / "libFixture.dylib"
        # The decoder reads arm64 (thin, or the arm64 slice of a universal file), so the fixture
        # is built for arm64 on every Mac; without a target an Intel Mac would build x86_64.
        process = subprocess.run(
            ["swiftc", "-target", "arm64-apple-macosx14.0", "-emit-library",
             "-enable-library-evolution", "-module-name",
             "SwiftmetaFixture", "-module-cache-path", str(cls.root / "cache"),
             str(source), "-o", str(cls.binary)],
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)
        if process.returncode:
            raise AssertionError(f"swiftc exited {process.returncode}:\n{process.stdout}{process.stderr}")
        cls.result, cls.text = cls.decode(cls.binary)

    @classmethod
    def decode(cls, binary):
        output = cls.root / (binary.name + ".json")
        process = subprocess.run(
            [sys.executable, "-I", "-B", str(SCRIPT), str(binary), "--out", str(output), "--text"],
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
        if process.returncode:
            raise AssertionError(f"decoder exited {process.returncode}:\n{process.stdout}{process.stderr}")
        return json.loads(output.read_text(encoding="utf-8")), process.stdout

    def test_reflection_records(self):
        result = self.result
        self.assertEqual(result["stats"]["decode_errors"], 0, result["stats"])
        self.assertFalse(result["limitations"], result["limitations"])
        types = {t["name"]: t for t in result["types"]}
        child = types["SwiftmetaFixture.Child"]
        self.assertEqual(child["kind"], "class")
        self.assertIn("Parent", child["superclass"])
        fields = {f["name"]: f for f in child["fields"]}
        self.assertEqual(fields["nested"]["type"], "SwiftmetaFixture.Child.Nested")
        self.assertTrue(fields["nested"]["mutable"])
        self.assertFalse(fields["label"]["mutable"])
        self.assertEqual(fields["label"]["type"], "String")
        self.assertTrue(fields["nested"]["mangled_type"])
        nested = types["SwiftmetaFixture.Child.Nested"]
        self.assertEqual({f["name"]: f["type"] for f in nested["fields"]},
                         {"count": "Int", "title": "String"})
        self.assertIn("SwiftmetaFixture.Child.Nested.Deeper", types)
        self.assertTrue(any("Local" in name and "anonymous" in name for name in types), types.keys())
        cases = {c["name"]: c for c in types["SwiftmetaFixture.Choice"]["cases"]}
        self.assertIsNone(cases["plain"]["type"])
        self.assertEqual(cases["payload"]["type"], "SwiftmetaFixture.Child.Nested")
        self.assertTrue(cases["recursive"]["indirect"])
        box = types["SwiftmetaFixture.Box"]
        self.assertTrue(box["generic"])
        self.assertEqual({f["name"] for f in box["fields"]}, {"value", "optional"})
        self.assertTrue(all(f["type"] for f in box["fields"]))
        external = {f["name"]: f for f in types["SwiftmetaFixture.ExternalFields"]["fields"]}
        self.assertIn("Text", external["text"]["type"])
        self.assertEqual(external["values"]["type"], "[SwiftmetaFixture.Child.Nested]")
        self.assertEqual(external["optional"]["type"], "SwiftmetaFixture.Child.Nested?")
        self.assertEqual(external["mixed"]["type"],
                         "(SwiftmetaFixture.Child.Nested, SwiftmetaFixture.Box<Int>)?")
        self.assertEqual(external["dictionary"]["type"], "[String : SwiftmetaFixture.Child.Nested]")
        self.assertIn("SwiftmetaFixture.Child.Nested", external["callback"]["type"])
        self.assertIn("SwiftmetaFixture.Box", external["callback"]["type"])
        self.assertNotIn("SwiftmetaRef", external["callback"]["type"])
        self.assertIn({"name": "SwiftmetaFixture.LocalProtocol", "parent": "SwiftmetaFixture"},
                      result["protocols"])
        conformances = {(c["type"], c["protocol"]) for c in result["conformances"]}
        self.assertIn(("SwiftmetaFixture.Child.Nested", "SwiftmetaFixture.LocalProtocol"), conformances)
        self.assertIn(("SwiftmetaFixture.Child.Nested", "Swift.Equatable"), conformances)
        self.assertIn(("SwiftmetaFixture.Widget", "SwiftUI.View"), conformances)
        self.assertIn("class SwiftmetaFixture.Child : ", self.text)
        self.assertIn("conforms to SwiftUI.View: SwiftmetaFixture.Widget", self.text)

    def test_malformed_type_record_continues(self):
        data = bytearray(self.binary.read_bytes())
        _, offset, _ = self.sections(data)["__swift5_types"]
        struct.pack_into("<i", data, offset, 0x7FFFFFFC)
        malformed = self.root / "malformed.dylib"
        malformed.write_bytes(data)
        result, _ = self.decode(malformed)
        self.assertEqual(result["stats"]["decode_errors"], 1, result["stats"])
        self.assertEqual(len(result["types"]), len(self.result["types"]) - 1)
        self.assertEqual(result["conformances"], self.result["conformances"])

    @staticmethod
    def sections(data):
        sections = {}
        cursor = 32
        for _ in range(struct.unpack_from("<I", data, 16)[0]):
            command, size = struct.unpack_from("<II", data, cursor)
            if command == 0x19:
                for i in range(struct.unpack_from("<I", data, cursor + 64)[0]):
                    pos = cursor + 72 + i * 80
                    name = data[pos:pos + 16].rstrip(b"\0").decode()
                    address, length, offset = struct.unpack_from("<QQI", data, pos + 32)
                    sections[name] = address, offset, length
            cursor += size
        return sections

    def test_indirect_type_and_symbolic_references(self):
        data = bytearray(self.binary.read_bytes())
        sections = self.sections(data)
        code_address, code_offset, _ = sections["__text"]
        types_address, types_offset, _ = sections["__swift5_types"]
        descriptor = types_address + struct.unpack_from("<i", data, types_offset)[0]
        # The fixture is never executed, so its code bytes can hold test pointers.
        struct.pack_into("<Q", data, code_offset, descriptor)
        struct.pack_into("<i", data, types_offset, (code_address - types_address) | 1)
        ref_address, ref_offset, length = sections["__swift5_typeref"]
        cursor = ref_offset
        changed = False
        while cursor < ref_offset + length:
            byte = data[cursor]
            if byte == 1:
                base = ref_address + cursor - ref_offset + 1
                target = base + struct.unpack_from("<i", data, cursor + 1)[0]
                struct.pack_into("<Q", data, code_offset + 8, target)
                data[cursor] = 2
                struct.pack_into("<i", data, cursor + 1, code_address + 8 - base)
                changed = True
                break
            cursor += (5 if byte <= 0x17 else 9) if 1 <= byte <= 31 else 1
        self.assertTrue(changed, "fixture must contain a direct symbolic context reference")
        indirect = self.root / "indirect.dylib"
        indirect.write_bytes(data)
        result, _ = self.decode(indirect)
        self.assertEqual(result["stats"]["decode_errors"], 0, result["stats"])
        for key in ("types", "protocols", "conformances"):
            if key == "types":
                for entry in result[key]:
                    for field in entry["fields"] + entry["cases"]:
                        field.pop("mangled_type")
                expected = json.loads(json.dumps(self.result[key]))
                for entry in expected:
                    for field in entry["fields"] + entry["cases"]:
                        field.pop("mangled_type")
            else:
                expected = self.result[key]
            self.assertEqual(result[key], expected)

    def test_universal_selects_arm64(self):
        data = self.binary.read_bytes()
        self.assertEqual(struct.unpack_from("<I", data, 4)[0], 0x100000C)
        for wide in (False, True):
            with self.subTest(fat64=wide):
                header = struct.pack(">II", 0xCAFEBABF if wide else 0xCAFEBABE, 2)
                fmt = ">IIQQII" if wide else ">IIIII"
                for cpu, offset, size in ((0x1000007, 4096, 32), (0x100000C, 8192, len(data))):
                    values = (cpu, 0, offset, size, 12) + ((0,) if wide else ())
                    header += struct.pack(fmt, *values)
                universal = self.root / f"universal-{wide}"
                universal.write_bytes(header.ljust(8192, b"\0") + data)
                result, _ = self.decode(universal)
                self.assertEqual(result["arch"], "arm64")
                self.assertEqual(result["stats"]["decode_errors"], 0, result["stats"])
                self.assertEqual(result["types"], self.result["types"])

    def test_chained_binds_and_rebases(self):
        module = runpy.run_path(str(SCRIPT))
        base = 0x100000000
        symbol = b"_$s7SwiftUI4ViewMp\0"
        for pointer_format in (2, 6):
            for import_format, import_size in ((1, 4), (2, 8), (3, 16)):
                with self.subTest(pointer=pointer_format, imports=import_format):
                    data = bytearray(4096)
                    struct.pack_into("<8I", data, 0, 0xFEEDFACF, 0x100000C, 0, 6, 2, 88, 0, 0)
                    struct.pack_into("<II16sQQQQIIII", data, 32, 0x19, 72, b"__TEXT",
                                     base, 4096, 0, 4096, 7, 5, 0, 0)
                    payload = 512
                    struct.pack_into("<4I", data, 104, 0x80000034, 16, payload,
                                     60 + import_size + len(symbol))
                    struct.pack_into("<7I", data, payload, 0, 28, 60,
                                     60 + import_size, 1, import_format, 0)
                    struct.pack_into("<2I", data, payload + 28, 1, 8)
                    struct.pack_into("<IHHQIHH", data, payload + 36, 24, 4096,
                                     pointer_format, 0, 0, 1, 1024)
                    data[payload + 60 + import_size:payload + 60 + import_size + len(symbol)] = symbol
                    target = base + 0x200 if pointer_format == 2 else 0x200
                    struct.pack_into("<3Q", data, 1024, target | (2 << 51),
                                     (1 << 63) | (2 << 51), target | (0xAB << 36))
                    report = module["Decoder"]("synthetic")
                    image = module["MachO"](bytes(data), report)
                    self.assertEqual(image.pointer(base + 1024), base + 0x200)
                    self.assertEqual(image.pointer(base + 1032), symbol[:-1].decode())
                    self.assertEqual(image.pointer(base + 1040), (base + 0x200) | (0xAB << 56))
                    self.assertEqual(report.result["stats"]["decode_errors"], 0, report.result)

    def test_truncated_input_reports_error(self):
        truncated = self.root / "truncated"
        truncated.write_bytes(b"\xcf\xfa\xed\xfe")
        result, _ = self.decode(truncated)
        self.assertEqual(result["stats"]["decode_errors"], 1)
        self.assertEqual(result["types"], [])


if __name__ == "__main__":
    unittest.main()
