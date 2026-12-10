#!/usr/bin/env python3
"""Independent draft-07 validation of every generated JSON artifact and hash.

Run only in the authorized project execution container, with python3-jsonschema.
Usage: python3 tools/agent/validate-artifacts.py _site
"""
import hashlib
import json
from pathlib import Path
import sys

from jsonschema import Draft7Validator


def main():
    site = Path(sys.argv[1])
    base = site / "agent/v1"
    manifest = json.loads((base / "manifest.json").read_text())
    schemas = {p.stem: json.loads(p.read_text()) for p in (base / "schema").glob("*.json")}
    for schema in schemas.values():
        Draft7Validator.check_schema(schema)
    Draft7Validator(schemas["manifest"]).validate(manifest)
    checked = 1
    sources = 0
    for artifact in manifest["artifacts"]:
        path = site / artifact["path"]
        data = path.read_bytes()
        assert hashlib.sha256(data).hexdigest() == artifact["sha256"], path
        relative = path.relative_to(base).as_posix()
        if relative.endswith(".sh"):
            sources += 1
            continue
        value = json.loads(data)
        logical = relative.split("/", 1)[1]
        if logical.startswith("schema/"):
            assert value == schemas[Path(logical).stem], path
            continue
        if logical == "index.json":
            name = "index"
        elif logical == "tags.json":
            name = "tags"
        elif logical == "framework/lxc.json":
            name = "framework-lxc"
        elif logical.startswith("deployment/"):
            name = "deployment-section"
        elif logical.startswith("scripts/"):
            name = "script"
        else:
            raise AssertionError(f"unclassified artifact: {logical}")
        Draft7Validator(schemas[name]).validate(value)
        checked += 1
    print(f"PASS: {checked} JSON artifacts, {len(schemas)} schemas, {sources} exact sources; all manifest hashes agree")


if __name__ == "__main__":
    main()
