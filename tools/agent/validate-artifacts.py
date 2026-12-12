#!/usr/bin/env python3
"""Independent draft-07 validation of every generated JSON artifact and hash.

Run only in the authorized project execution container, with python3-jsonschema.
Usage: python3 tools/agent/validate-artifacts.py _site
"""
import hashlib
import json
from pathlib import Path
import re
import sys

from jsonschema import Draft7Validator


SCHEMA_NAMES = ("manifest", "index", "tags", "script", "framework-lxc",
                "deployment-authored", "deployment-section")


class ArtifactIntegrityError(ValueError):
    """A listed artifact's bytes or schema do not match publication metadata."""


def require_records(inventory, required):
    missing = sorted(set(required) - inventory.keys())
    if missing:
        raise ValueError(f"missing required artifact records: {', '.join(missing)}")


def load_inventory(manifest):
    prefix = f"agent/v1/{manifest['revision']}/"
    inventory = {}
    for artifact in manifest["artifacts"]:
        path = artifact["path"]
        logical = path.removeprefix(prefix)
        if logical == path or any(part in ("", ".", "..") for part in logical.split("/")):
            raise ValueError(f"artifact path must be under the selected revision: {path}")
        if logical in inventory:
            raise ValueError(f"duplicate artifact record: {path}")
        inventory[logical] = artifact
    require_records(inventory, ["index.json", "tags.json", "framework/lxc.json",
                                *(f"schema/{name}.json" for name in SCHEMA_NAMES)])
    return inventory


def script_inventory(inventory, scripts):
    slugs = set()
    required = []
    for script in scripts:
        slug = script["slug"]
        if not re.fullmatch(r"[a-z0-9][a-z0-9._-]*", slug):
            raise ValueError(f"invalid LXC slug: {slug!r}")
        if slug in slugs:
            raise ValueError(f"duplicate LXC slug in index.json: {slug}")
        slugs.add(slug)
        required.extend((f"scripts/lxc/{slug}.json", f"source/lxc/{slug}.sh",
                         f"deployment/lxc/{slug}/effects.json"))
    require_records(inventory, required)


def main():
    site = Path(sys.argv[1])
    base = site / "agent/v1"
    manifest = json.loads((base / "manifest.json").read_text())
    schemas = {name: json.loads((base / "schema" / f"{name}.json").read_text()) for name in SCHEMA_NAMES}
    for schema in schemas.values():
        Draft7Validator.check_schema(schema)
    Draft7Validator(schemas["manifest"]).validate(manifest)
    inventory = load_inventory(manifest)
    checked = 1
    sources = 0
    documents = {}
    for logical, artifact in inventory.items():
        path = site / artifact["path"]
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != artifact["sha256"]:
            raise ArtifactIntegrityError(f"SHA256 mismatch: {path}")
        if re.fullmatch(r"source/lxc/[a-z0-9][a-z0-9._-]*\.sh", logical):
            sources += 1
            continue
        value = json.loads(data)
        if logical.startswith("schema/"):
            if value != schemas[Path(logical).stem]:
                raise ArtifactIntegrityError(f"schema alias mismatch: {path}")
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
        documents[logical] = value
        checked += 1
    scripts = documents["index.json"]["scripts"]
    if manifest["counts"]["scripts"] != len(scripts) or manifest["counts"]["lxc"] != len(scripts):
        raise ValueError("index.json does not match manifest script counts")
    script_inventory(inventory, scripts)
    require_deployment_sections(inventory, documents, scripts)
    print(f"PASS: {checked} JSON artifacts, {len(schemas)} schemas, {sources} exact sources; all manifest hashes agree")


def require_deployment_sections(inventory, documents, scripts):
    for script in scripts:
        slug = script["slug"]
        sections = documents[f"scripts/lxc/{slug}.json"]["deployment"]["sections"]
        paths = {name: f"deployment/lxc/{slug}/{name}.json" for name in sections}
        require_records(inventory, paths.values())
        for name, path in paths.items():
            total = sections[name]["total"]
            actual = len(documents[path]["items"])
            if total != actual:
                raise ArtifactIntegrityError(
                    f"deployment section total mismatch: {path} (descriptor has {total}, section has {actual})"
                )


if __name__ == "__main__":
    try:
        main()
    except ArtifactIntegrityError as error:
        print(f"validate-artifacts: {error}", file=sys.stderr)
        raise SystemExit(1) from error
