#!/usr/bin/env python3
"""Stage a tested Mac release for publication from SageMaker."""

import argparse
import base64
import json
import re
import shlex
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

from release_io import INPUT_NAMES, REPO, file_sha256, split_s3


REPO_ROOT = Path(__file__).resolve().parents[2]
VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"
GIT_SHA = r"[0-9a-f]{40}"
# What can change after the build: none of it goes into the app.
NOT_IN_APP = ("README.md", "CHANGELOG.md", "app/Tests")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def verify_source(tree, head):
    if not isinstance(tree, str) or not re.fullmatch(GIT_SHA, tree):
        raise ValueError("artifacts.json needs the full productTree hash")
    for object_id, kind in ((tree, "tree"), (head, "commit")):
        object_type = subprocess.check_output(
            ["git", "cat-file", "-t", object_id], cwd=REPO_ROOT, text=True
        ).strip()
        if object_type != kind:
            raise ValueError(f"expected a git {kind} for {object_id}")

    diff = subprocess.run(
        ["git", "diff", "--quiet", "--no-ext-diff", "--ignore-submodules=none",
         tree, head, "--", ".", *(":(exclude)" + path for path in NOT_IN_APP)], cwd=REPO_ROOT,
    )
    if diff.returncode == 1:
        raise ValueError("the approved head differs from the built source in more than " + ", ".join(NOT_IN_APP))
    diff.check_returncode()


def changelog_notes(head, version):
    """What CHANGELOG.md of the approved commit says under that version, without its heading."""
    text = subprocess.check_output(["git", "show", f"{head}:CHANGELOG.md"], cwd=REPO_ROOT, text=True, encoding="utf-8")
    sections = re.split(r"^## ", text, flags=re.MULTILINE)[1:]
    found = [body.strip() for heading, _, body in (section.partition("\n") for section in sections)
             if re.match(rf"\[?{re.escape(version)}(?:[\]\s]|$)", heading)]
    if len(found) != 1 or not found[0]:
        raise ValueError(f"CHANGELOG.md of the approved commit needs one section with text for {version}. Add it, or use --notes")
    return found[0] + "\n"


def verify_feed(path, version, dmg_length):
    items = ET.parse(path).findall("./channel/item")
    if len(items) != 1:
        raise ValueError("expected one release in appcast.xml")
    item = items[0]
    enclosures = item.findall("enclosure")
    url = f"https://github.com/{REPO}/releases/download/v{version}/Hansom.dmg"
    if (item.findtext(SPARKLE + "version") != version
            or item.findtext(SPARKLE + "shortVersionString") != version
            or len(enclosures) != 1
            or enclosures[0].get("url") != url
            or enclosures[0].get("length") != str(dmg_length)
            or not enclosures[0].get(SPARKLE + "edSignature")):
        raise ValueError("appcast.xml does not describe the expected signed DMG")


def prepare(package, notes, version, pr, head):
    if not re.fullmatch(VERSION, version) or not re.fullmatch(GIT_SHA, head) or pr < 1:
        raise ValueError("provide a version in X.Y.Z format, a positive PR and a full git commit SHA")
    artifacts = json.loads((package / "evidence/artifacts.json").read_text())
    upgrade = json.loads((package / "evidence/upgrade.json").read_text())
    if artifacts["version"] != version:
        raise ValueError("artifacts.json version differs from the requested release")
    verify_source(artifacts["productTree"], head)

    paths = {name: package / "assets" / name for name in INPUT_NAMES}
    paths["release-notes.md"] = notes
    files = {}
    for name, path in paths.items():
        size = path.stat().st_size
        if size == 0:
            raise ValueError(f"{name} is empty")
        record = {"sha256": file_sha256(path), "bytes": size}
        if name != "release-notes.md" and artifacts["assets"][name] != record:
            raise ValueError(f"{name} differs from the build receipt")
        files[name] = record

    dmg = files["Hansom.dmg"]
    if (upgrade["end"] != version or not re.fullmatch(VERSION, upgrade["start"])
            or tuple(map(int, upgrade["start"].split("."))) >= tuple(map(int, version.split(".")))
            or upgrade["installer_sha256"] != dmg["sha256"]
            or any(upgrade[k] is not True for k in ("signature_ok", "staple_ok", "gatekeeper_ok"))):
        raise ValueError("upgrade.json does not confirm a signed upgrade to this exact DMG")
    verify_feed(paths["appcast.xml"], version, dmg["bytes"])
    return paths, {"version": version, "pr": pr, "head": head, "repo": REPO, "files": files}


def put_immutable(bucket, key, path, record):
    checksum = base64.b64encode(bytes.fromhex(record["sha256"])).decode("ascii")
    dest = ["--bucket", bucket, "--key", key, "--output", "json", "--no-cli-pager"]
    put = ["aws", "s3api", "put-object", *dest, "--body", str(path), "--if-none-match", "*",
           "--checksum-algorithm", "SHA256", "--checksum-sha256", checksum]
    result = subprocess.run(put, capture_output=True, text=True)
    if result.returncode and "(ConditionalRequestConflict)" in result.stderr:
        result = subprocess.run(put, capture_output=True, text=True)
    if result.returncode and "(PreconditionFailed)" not in result.stderr:
        raise ValueError(f"could not stage {key}: {result.stderr.strip()}")

    metadata = json.loads(subprocess.check_output(
        ["aws", "s3api", "head-object", *dest, "--checksum-mode", "ENABLED"], text=True,
    ))
    if metadata.get("ChecksumSHA256") != checksum or metadata.get("ContentLength") != record["bytes"]:
        raise ValueError(f"S3 object has a different checksum or size: {key}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--s3", required=True, help="private S3 staging prefix")
    parser.add_argument("--version", required=True)
    parser.add_argument("--pr", required=True, type=int)
    parser.add_argument("--head", required=True, help="full approved git commit")
    parser.add_argument("--package", required=True, type=Path)
    parser.add_argument("--notes", type=Path, help="release notes to use instead of the version's section in CHANGELOG.md")
    args = parser.parse_args()
    head = args.head.lower()
    location = f"{args.s3.rstrip('/')}/{args.version}/{head}"
    bucket, prefix = split_s3(location)
    with tempfile.TemporaryDirectory() as directory:
        notes = args.notes
        if notes is None:
            notes = Path(directory) / "release-notes.md"
            notes.write_bytes(changelog_notes(head, args.version).encode("utf-8"))
        paths, manifest = prepare(args.package, notes, args.version, args.pr, head)
        for name, path in paths.items():
            put_immutable(bucket, f"{prefix}/{name}", path, manifest["files"][name])

        path = Path(directory) / "manifest.json"
        path.write_bytes((json.dumps(manifest, sort_keys=True, indent=2) + "\n").encode("utf-8"))
        digest = file_sha256(path)
        put_immutable(bucket, f"{prefix}/manifest.json", path,
                      {"sha256": digest, "bytes": path.stat().st_size})
    print(shlex.join(["python3", "tools/release/publish.py", f"{location}/manifest.json", digest]))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TypeError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
        sys.exit(f"Cannot stage release: {error}")
