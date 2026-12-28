"""Static v1 wire contract checks. Uses only the Python standard library."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCHEMAS = ROOT / "schemas" / "events"
SOURCE = (ROOT / "src/event_store/events.zig").read_text()


def example(spec):
    if "const" in spec:
        return spec["const"]
    if "enum" in spec:
        return spec["enum"][0]
    if spec["type"] == "integer":
        return spec["minimum"]
    if spec["type"] == "boolean":
        return False
    if spec["type"] == "array":
        return [example(spec["items"]) for _ in range(spec["minItems"])]
    if spec["type"] == "object":
        return {k: example(spec["properties"][k]) for k in spec["required"]}
    pattern = spec.get("pattern", "")
    width = re.search(r"\{(\d+)\}", pattern)
    return "0x" + "0" * int(width[1]) if width else "0"


def validate(test, spec, value):
    """Check the v1 schema keywords used by the fixtures."""
    if "const" in spec:
        test.assertEqual(isinstance(value, bool), isinstance(spec["const"], bool))
        test.assertEqual(value, spec["const"])
        return
    kind = spec["type"]
    if kind == "object":
        test.assertIsInstance(value, dict)
        test.assertTrue(set(spec["required"]) <= value.keys())
        for key, item in value.items():
            validate(test, spec["properties"][key], item)
            for dependency in spec.get("dependentRequired", {}).get(key, []):
                test.assertIn(dependency, value)
    elif kind == "array":
        test.assertIsInstance(value, list)
        test.assertTrue(spec["minItems"] <= len(value) <= spec["maxItems"])
        for item in value:
            validate(test, spec["items"], item)
    elif kind == "integer":
        test.assertIs(type(value), int)
        test.assertTrue(spec["minimum"] <= value <= spec["maximum"])
    elif kind == "string":
        test.assertIsInstance(value, str)
        test.assertRegex(value, spec.get("pattern", ".*"))
        if "enum" in spec:
            test.assertIn(value, spec["enum"])
    else:
        test.assertEqual(kind, "boolean")
        test.assertIs(type(value), bool)


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


class EventContracts(unittest.TestCase):
    def test_payloads(self):
        files = sorted(SCHEMAS.glob("*.schema.json"))
        self.assertEqual(len(files), 20)
        for path in files:
            with self.subTest(schema=path.name):
                schema = json.loads(path.read_text())
                name = path.name.split(".")[0]
                zig_name = "".join(part.title() for part in name.split("-")) + "Event"
                body = SOURCE.split(f"pub const {zig_name} = struct {{")[1].split("\n};")[0]
                fields = dict(re.findall(r"^    (\w+): ([^,=\n]+?)(?: = [^,\n]+)?,", body, re.M))
                self.assertEqual(fields.keys(), schema["properties"].keys())
                required = {k for k, t in fields.items() if not t.startswith("?")}
                self.assertEqual(required, set(schema["required"]))
                self.assertEqual(schema["properties"]["event_version"]["const"], 1)
                payload = example(schema)
                validate(self, schema, json.loads(json.dumps(payload)))
                # JSON booleans are distinct from numbers even though True == 1 in Python.
                for version in (True, False, "1", 0, 2, None):
                    with self.subTest(version=version), self.assertRaises(AssertionError):
                        validate(self, schema, {**payload, "event_version": version})
                for key in required:
                    missing = payload.copy()
                    del missing[key]
                    with self.assertRaises(AssertionError):
                        validate(self, schema, missing)
                for key, field in fields.items():
                    if field.startswith("?"):
                        self.assertIn(f"{key}: {field} = null,", body)
                    if field.lstrip("?") not in ("u32", "u64"):
                        continue
                    limit = (1 << int(field.lstrip("?u"))) - 1
                    prop = schema["properties"][key]
                    self.assertEqual(prop["maximum"], limit)
                    validate(self, prop, limit)
                    with self.assertRaises(AssertionError):
                        validate(self, prop, limit + 1)
                    with self.assertRaises(AssertionError):
                        validate(self, prop, prop["minimum"] - 1)

    def test_canonical_fixtures(self):
        files = list((ROOT / "testdata/events").glob("*.golden.json"))
        self.assertEqual(len(files), 4)
        for path in files:
            fixture = json.loads(path.read_text())
            schema = SCHEMAS / (fixture["event_name"] + ".schema.json")
            validate(self, json.loads(schema.read_text()), fixture["payload"])
            self.assertEqual(canonical(fixture["payload"]), fixture["canonical_json"])

    def test_canonical_escapes(self):
        # src/event_store/id.test.zig checks the same text.
        text = 'p"\\\n\r\t\x01\x1f\x7f\u00e9|'
        self.assertEqual(
            canonical({"z": 1, "peer_id": text}),
            '{"peer_id":"p\\"\\\\\\n\\r\\t\\u0001\\u001f\x7f\u00e9|","z":1}',
        )
        self.assertEqual(canonical("\b\f\0"), '"\\b\\f\\u0000"')


if __name__ == "__main__":
    unittest.main()
