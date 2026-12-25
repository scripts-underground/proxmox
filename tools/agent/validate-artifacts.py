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


CONTRACT = json.loads(Path(__file__).with_name("contract").joinpath("publication.json").read_text())
SLUG = re.compile(CONTRACT["slug_pattern"])
# The contract lists these templates in artifact-role order.
INDEX_PATH, TAGS_PATH, FRAMEWORK_PATH = CONTRACT["required"]
SCRIPT_PATH, SOURCE_PATH, EFFECTS_PATH = CONTRACT["per_script_required"]


class ArtifactIntegrityError(ValueError):
    """A listed artifact's bytes or schema do not match publication metadata."""


def require_records(inventory, required):
    missing = sorted(set(required) - inventory.keys())
    if missing:
        raise ValueError(f"missing required artifact records: {', '.join(missing)}")


def schema_paths(contract):
    return {contract["schema_path"].format(name=name): name for name in contract["schemas"]}


def optional_templates(contract):
    return [contract["section_path"].replace("{section}", section)
            for section in contract["per_script_optional_sections"]]


def expected_paths(contract, slugs, sections_by_slug):
    paths = set(contract["required"]) | schema_paths(contract).keys()
    for slug in slugs:
        paths.update(path.format(slug=slug) for path in contract["per_script_required"])
        optional = set(sections_by_slug.get(slug, ())).intersection(contract["per_script_optional_sections"])
        paths.update(contract["section_path"].format(slug=slug, section=section) for section in optional)
    return paths


def script_matcher(template):
    pattern = SLUG.pattern.removeprefix("^").removesuffix("$")
    return re.compile(re.escape(template).replace(re.escape("{slug}"), f"(?:{pattern})"))


FIXED_SCHEMAS = {INDEX_PATH: "index", TAGS_PATH: "tags", FRAMEWORK_PATH: "framework-lxc"}
SCRIPT_SCHEMAS = [(script_matcher(template), name) for template, name in (
    (SCRIPT_PATH, "script"), (SOURCE_PATH, None), (EFFECTS_PATH, "deployment-section"),
    *((path, "deployment-section") for path in optional_templates(CONTRACT)),
)]


def artifact_schema(path):
    if path in FIXED_SCHEMAS:
        return FIXED_SCHEMAS[path]
    for pattern, name in SCRIPT_SCHEMAS:
        if pattern.fullmatch(path):
            return name
    raise ArtifactIntegrityError(f"unknown artifact records: {path}")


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
    require_records(inventory, expected_paths(CONTRACT, (), {}))
    return inventory


def index_slugs(scripts):
    slugs = set()
    for script in scripts:
        slug = script["slug"]
        if not SLUG.fullmatch(slug):
            raise ValueError(f"invalid LXC slug: {slug!r}")
        if slug in slugs:
            raise ValueError(f"duplicate LXC slug in index.json: {slug}")
        slugs.add(slug)
    return slugs


def main():
    site = Path(sys.argv[1])
    base = site / "agent/v1"
    manifest = json.loads((base / "manifest.json").read_text())
    schema_files = schema_paths(CONTRACT)
    schemas = {name: json.loads((base / path).read_text()) for path, name in schema_files.items()}
    for schema in schemas.values():
        Draft7Validator.check_schema(schema)
    Draft7Validator(schemas["manifest"]).validate(manifest)
    inventory = load_inventory(manifest)
    checked = 1
    sources = 0
    documents = {}
    for logical, artifact in inventory.items():
        name = schema_files[logical] if logical in schema_files else artifact_schema(logical)
        path = site / artifact["path"]
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != artifact["sha256"]:
            raise ArtifactIntegrityError(f"SHA256 mismatch: {path}")
        if name is None:
            sources += 1
            continue
        value = json.loads(data)
        if logical in schema_files:
            if value != schemas[name]:
                raise ArtifactIntegrityError(f"schema alias mismatch: {path}")
            continue
        Draft7Validator(schemas[name]).validate(value)
        documents[logical] = value
        checked += 1
    scripts = documents[INDEX_PATH]["scripts"]
    if manifest["counts"]["scripts"] != len(scripts) or manifest["counts"]["lxc"] != len(scripts):
        raise ValueError("index.json does not match manifest script counts")
    slugs = index_slugs(scripts)
    require_records(inventory, expected_paths(CONTRACT, slugs, {}))
    sections_by_slug = {slug: documents[SCRIPT_PATH.format(slug=slug)]["deployment"]["sections"] for slug in slugs}
    expected = expected_paths(CONTRACT, slugs, sections_by_slug)
    require_records(inventory, expected)
    extra = sorted(inventory.keys() - expected)
    if extra:
        raise ArtifactIntegrityError(f"unknown artifact records: {', '.join(extra)}")
    check_section_totals(documents, sections_by_slug)
    print(f"PASS: {checked} JSON artifacts, {len(schemas)} schemas, {sources} exact sources; all manifest hashes agree")


def check_section_totals(documents, sections_by_slug):
    for slug, sections in sections_by_slug.items():
        for name, descriptor in sections.items():
            path = CONTRACT["section_path"].format(slug=slug, section=name)
            total = descriptor["total"]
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
