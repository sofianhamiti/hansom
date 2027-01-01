#!/usr/bin/env python3
"""Publish one approved Hansom release from the maintainer's SageMaker terminal."""
import argparse
import base64
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from checks import approved_pr, wait_for_checks
from release_io import INPUT_NAMES, REPO, file_sha256, gh, split_s3

ASSETS = INPUT_NAMES[:2]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def s3(operation, bucket, key, *args):
    return subprocess.run(["aws", "s3api", operation, "--bucket", bucket, "--key", key, *args],
                          text=True, capture_output=True, check=True)


def load_manifest(bucket, key, digest):
    require(re.fullmatch(r"[0-9a-f]{64}", digest), "Expected a SHA-256 for the approval")
    state = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "hansom-release"
    state.mkdir(parents=True, exist_ok=True, mode=0o700)
    receipt = state / (digest + ".json")
    if not receipt.exists():
        with tempfile.TemporaryDirectory(dir=state) as d:
            incoming = Path(d) / "manifest.json"
            s3("get-object", bucket, key, str(incoming))
            require(file_sha256(incoming) == digest, "Downloaded manifest differs from the approval")
            incoming.replace(receipt)
    require(file_sha256(receipt) == digest, "Stored manifest differs from the approval")
    m = json.loads(receipt.read_text())
    require(m["repo"] == REPO and type(m["pr"]) is int and m["pr"] > 0, "Unexpected repository or PR")
    require(re.fullmatch(r"[0-9a-f]{40}", m["head"]), "Invalid approved commit")
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", m["version"]), "Invalid release version")
    require(key.split("/")[-3:] == [m["version"], m["head"], "manifest.json"], "Manifest at unexpected key")
    require(set(m["files"]) == set(INPUT_NAMES), "Unexpected manifest inputs")
    for name, item in m["files"].items():
        require(type(item["bytes"]) is int and item["bytes"] > 0 and
                re.fullmatch(r"[0-9a-f]{64}", item["sha256"]), f"Invalid receipt for {name}")
    return m


def release_for(tag):
    """Drafts too, which GitHub lists for the maintainer only."""
    found = []
    for page in itertools.count(1):
        releases = gh(f"releases?per_page=100&page={page}")
        found += [release for release in releases if release["tag_name"] == tag]
        if len(releases) < 100:
            break
    require(len(found) < 2, f"More than one release for {tag}. Delete the wrong draft first")
    return found[0] if found else None


def tag_commit(tag):
    # matching-refs returns an empty array when the tag has not been created yet.
    refs = gh(f"git/matching-refs/tags/{tag}")
    for ref in refs:
        if ref["ref"] == f"refs/tags/{tag}":
            obj = ref["object"]
            while obj["type"] == "tag":
                obj = gh("git/tags/" + obj["sha"])["object"]
            require(obj["type"] == "commit", "Release tag does not identify a commit")
            return obj["sha"]
    return None


def verify_assets(release, files, complete):
    seen = set()
    for asset in release["assets"]:
        name = asset["name"]
        require(name in ASSETS and name not in seen, f"Unexpected release asset: {name}")
        expect = files[name]
        require(asset["state"] == "uploaded" and asset["size"] == expect["bytes"] and
                asset.get("digest") == "sha256:" + expect["sha256"], f"Release asset differs: {name}")
        seen.add(name)
    if complete:
        require(seen == set(ASSETS), "Published release is missing an asset")
    return seen


def check_latest(version):
    try:
        tag = gh("releases/latest")["tag_name"]
    except subprocess.CalledProcessError as e:
        if "HTTP 404" in (e.stderr or ""):
            return
        raise
    if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", tag):
        require(tuple(map(int, version.split("."))) >= tuple(map(int, tag[1:].split("."))),
                f"A newer version ({tag}) is already published")


def finish(m, bucket, prefix, directory):
    tag = "v" + m["version"]
    release = release_for(tag)
    pr = approved_pr(m["pr"], m["head"])
    if not release or release["draft"]:
        check_latest(m["version"])
    if not pr["merged"]:
        require(not release and not tag_commit(tag), "Version already exists before this PR was merged")
    if not release or release["draft"]:
        for name, item in m["files"].items():
            path = directory / name
            s3("get-object", bucket, prefix + name, str(path))
            require(path.stat().st_size == item["bytes"] and file_sha256(path) == item["sha256"],
                    f"Staged file differs from approval: {name}")
    if not pr["merged"]:
        wait_for_checks(m["pr"], m["head"])
        pr = approved_pr(m["pr"], m["head"])
        if not pr["merged"]:
            subprocess.run(["gh", "pr", "merge", str(m["pr"]), "--repo", REPO, "--squash",
                            "--match-head-commit", m["head"]], check=True)
            pr = approved_pr(m["pr"], m["head"])
    require(pr["merged"] and pr["merge_commit_sha"], "GitHub did not confirm the merge")
    merge = pr["merge_commit_sha"]
    require(gh("git/commits/" + merge)["tree"]["sha"] == gh("git/commits/" + m["head"])["tree"]["sha"],
            "Merged source differs from the approved build")
    target = tag_commit(tag)
    require(target is None or target == merge, "Existing release tag points to another commit")
    if not release:
        release = gh("releases", method="POST", fields={
            "tag_name": tag, "target_commitish": merge, "name": "Hansom " + m["version"],
            "body": (directory / "release-notes.md").read_text(), "draft": True, "prerelease": False})
    endpoint = f"releases/{release['id']}"
    require(not release["prerelease"], "Version exists as a prerelease")
    if release["draft"]:
        require(release["target_commitish"] == merge or target == merge, "Draft targets another commit")
        require(release["body"].strip() == (directory / "release-notes.md").read_text().strip(),
                "Draft release notes differ from approval")
        # An interrupted upload leaves an unfinished asset that blocks its name.
        for asset in release["assets"]:
            if asset["name"] in ASSETS and asset["state"] != "uploaded":
                gh(f"releases/assets/{asset['id']}", method="DELETE")
        release["assets"] = [asset for asset in release["assets"] if asset["state"] == "uploaded" or asset["name"] not in ASSETS]
        seen = verify_assets(release, m["files"], complete=False)
        for name in ASSETS:
            if name not in seen:
                subprocess.run(["gh", "release", "upload", tag, str(directory / name), "--repo", REPO], check=True)
        verify_assets(gh(endpoint), m["files"], complete=True)
        require(tag_commit(tag) in (None, merge), "Release tag changed")
        check_latest(m["version"])
        release = gh(endpoint, method="PATCH", fields={"draft": False, "make_latest": "true"})
    require(not release["draft"] and tag_commit(tag) == merge, "Could not verify the published tag")
    verify_assets(gh(endpoint), m["files"], complete=True)
    return release["html_url"]


def cleanup(bucket, key, digest, size=None):
    try:
        obj = json.loads(s3("head-object", bucket, key, "--checksum-mode", "ENABLED").stdout)
    except subprocess.CalledProcessError as e:
        if "(404)" in (e.stderr or "") or "(NotFound)" in (e.stderr or ""):
            return
        raise
    require(obj.get("ChecksumSHA256") == base64.b64encode(bytes.fromhex(digest)).decode() and
            (size is None or obj["ContentLength"] == size), f"Transfer object changed: {key}")
    s3("delete-object", bucket, key, "--if-match", obj["ETag"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest")
    parser.add_argument("sha256")
    args = parser.parse_args()
    bucket, key = split_s3(args.manifest)
    m = load_manifest(bucket, key, args.sha256)
    prefix = key[:-len("manifest.json")]
    with tempfile.TemporaryDirectory() as d:
        url = finish(m, bucket, prefix, Path(d))
    print("Published and verified:", url, flush=True)
    for name, item in m["files"].items():
        cleanup(bucket, prefix + name, item["sha256"], item["bytes"])
    cleanup(bucket, key, args.sha256)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        sys.exit(e.stderr or str(e))
    except (RuntimeError, ValueError, KeyError, OSError) as e:
        sys.exit(str(e))
