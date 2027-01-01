import base64
import contextlib
import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import checks
import publish

HEAD, MERGE, OTHER = "a" * 40, "b" * 40, "c" * 40
PREFIX = f"staging/1.2.3/{HEAD}/"
CONTENT = {"Hansom.dmg": b"installer", "appcast.xml": b"feed", "release-notes.md": b"Changes.\n"}


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Killed(BaseException):
    """The process ends here: nothing in it can catch that."""


class World:
    """GitHub and S3, as they are between two runs of the command. It can end the command at any call to them."""

    def __init__(self):
        manifest = {"version": "1.2.3", "pr": 8, "head": HEAD, "repo": publish.REPO,
                    "files": {name: {"sha256": sha(data), "bytes": len(data)} for name, data in CONTENT.items()}}
        self.objects = {PREFIX + name: data for name, data in CONTENT.items()}
        self.objects[PREFIX + "manifest.json"] = json.dumps(manifest).encode()
        self.digest = sha(self.objects[PREFIX + "manifest.json"])
        self.merged, self.merges, self.releases, self.tags = False, 0, [], {}
        self.trees = {HEAD: "tree", MERGE: "tree"}
        self.head, self.latest, self.ids = HEAD, "v1.2.2", 100
        self.calls, self.kill, self.log = 0, None, []

    def call(self, act, change=None):
        """`kill` is (number of the call, before or after it took effect)."""
        self.calls += 1
        if self.kill == (self.calls, "before"):
            raise Killed
        result = act()
        if change:
            self.log.append(change)
        if self.kill == (self.calls, "after"):
            raise Killed
        return result

    def gh(self, path, *, method="GET", fields=None):
        return self.call(lambda: json.loads(json.dumps(self.api(path, method, fields))),
                         None if method == "GET" else f"{method} {path}")

    def api(self, path, method, fields):
        repo = {"full_name": publish.REPO}
        if path == "pulls/8":
            return {"merged": self.merged, "state": "closed" if self.merged else "open", "draft": False,
                    "merge_commit_sha": MERGE, "head": {"sha": self.head, "repo": repo}, "base": {"ref": "main", "repo": repo}}
        if path.startswith("git/commits/"):
            return {"tree": {"sha": self.trees[path.rsplit("/", 1)[1]]}}
        if path.startswith("git/matching-refs/tags/"):
            return [{"ref": f"refs/tags/{t}", "object": {"type": "commit", "sha": c}} for t, c in self.tags.items()]
        if path == "releases/latest":
            return {"tag_name": self.latest}
        if path.startswith("releases?"):
            return self.releases
        if path == "releases":
            self.ids += 1
            self.releases.append({"id": self.ids, "assets": [], "html_url": "https://example.org/v1.2.3", **fields})
            return self.releases[-1]
        if path.startswith("releases/assets/") and method == "DELETE":
            for release in self.releases:
                release["assets"] = [a for a in release["assets"] if a["id"] != int(path.rsplit("/", 1)[1])]
            return None
        release = next(r for r in self.releases if path == f"releases/{r['id']}")
        if method == "PATCH":
            release["draft"] = fields["draft"]
            self.tags.setdefault(release["tag_name"], release["target_commitish"])
            self.latest = release["tag_name"]
        return release

    def asset(self, name, data, state="uploaded"):
        self.ids += 1
        return {"id": self.ids, "name": name, "state": state, "size": len(data), "digest": "sha256:" + sha(data) if state == "uploaded" else None}

    def run(self, command, **_):
        done = subprocess.CompletedProcess(command, 0, "", "")
        if command[:3] == ["gh", "pr", "merge"]:
            assert command[command.index("--match-head-commit") + 1] == self.head and "--admin" not in command

            def merge():
                self.merged, self.merges = True, self.merges + 1
            self.call(merge, "merge")
        elif command[:3] == ["gh", "release", "upload"]:
            path, assets = Path(command[4]), self.releases[0]["assets"]
            assert "--clobber" not in command and path.name not in [a["name"] for a in assets]
            self.call(lambda: assets.append(self.asset(path.name, b"", "starter")), "upload begins")

            def upload():
                assets[-1] = self.asset(path.name, path.read_bytes())
            self.call(upload, "upload " + path.name)
        elif command[:2] == ["aws", "s3api"]:
            key = command[command.index("--key") + 1]
            if command[2] == "get-object":
                self.call(lambda: Path(command[-1]).write_bytes(self.objects[key]))
            elif key not in self.objects:
                raise subprocess.CalledProcessError(1, command, stderr="An error occurred (404)")
            elif command[2] == "head-object":
                data = self.objects[key]
                done.stdout = self.call(lambda: json.dumps({"ContentLength": len(data), "ETag": sha(data),
                                                            "ChecksumSHA256": base64.b64encode(hashlib.sha256(data).digest()).decode()}))
            else:
                assert command[2] == "delete-object" and command[-2:] == ["--if-match", sha(self.objects[key])]
                self.call(lambda: self.objects.pop(key), "delete " + key)
        else:
            raise AssertionError(command)
        return done


class PublishTest(unittest.TestCase):
    def setUp(self):
        self.start()

    def start(self):
        """A new world and a new home directory."""
        self.world = World()
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = home.name

    def publish(self, kill=None, checks_pass=True):
        world = self.world
        world.kill, world.calls = kill, 0
        argv = ["publish.py", f"s3://bucket/{PREFIX}manifest.json", world.digest]
        wait = patch.object(publish, "wait_for_checks", side_effect=None if checks_pass else RuntimeError("App (Swift) ended with failure"))
        with patch.dict(os.environ, {"XDG_STATE_HOME": self.home}), patch("sys.argv", argv), wait, \
                patch.object(publish, "gh", world.gh), patch.object(checks, "gh", world.gh), \
                patch.object(publish.subprocess, "run", world.run), contextlib.redirect_stdout(io.StringIO()):
            publish.main()

    def assert_published(self):
        world = self.world
        self.assertEqual((world.merges, len(world.releases), world.tags), (1, 1, {"v1.2.3": MERGE}))
        release = world.releases[0]
        self.assertFalse(release["draft"])
        self.assertEqual({a["name"]: a["digest"] for a in release["assets"]},
                         {name: "sha256:" + sha(CONTENT[name]) for name in publish.ASSETS})
        self.assertEqual(world.objects, {})

    def refused(self, message, **how):
        before = len(self.world.log)
        with self.assertRaisesRegex((ValueError, RuntimeError), message):
            self.publish(**how)
        return self.world.log[before:]

    def test_ended_at_any_call_the_same_command_completes_it(self):
        self.publish()
        self.assert_published()
        calls = self.world.calls
        self.assertGreater(calls, 30)
        for number in range(1, calls + 1):
            for when in ("before", "after"):
                with self.subTest(call=number, when=when):
                    self.start()
                    with self.assertRaises(Killed):
                        self.publish(kill=(number, when))
                    release = next(iter(self.world.releases), None)
                    if release and not release["draft"]:  # never public without all of it
                        self.assertEqual([a["state"] for a in release["assets"]], ["uploaded"] * 2)
                    self.publish()
                    self.assert_published()

    def test_ended_again_and_again(self):
        for number in range(1, 400):
            try:
                self.publish(kill=(number, "after"))
                break
            except Killed:
                pass
        self.assert_published()

    def test_once_more_changes_nothing(self):
        self.publish()
        before = list(self.world.log)
        self.publish()
        self.assertEqual(self.world.log, before)
        self.assert_published()

    def test_nothing_changes_when_a_check_fails(self):
        self.assertEqual(self.refused("App .Swift. ended", checks_pass=False), [])

    def test_nothing_changes_before_the_merge_when_something_differs(self):
        def staged(world): world.objects[PREFIX + "Hansom.dmg"] = b"tampered!"
        def manifest(world): world.objects[PREFIX + "manifest.json"] += b" "
        def moved(world): world.head = OTHER
        def newer(world): world.latest = "v1.10.0"
        def tagged(world): world.tags["v1.2.3"] = OTHER
        for change, message in [(staged, "Staged file differs"), (manifest, "manifest differs"), (moved, "no longer matches"),
                                (newer, "newer version"), (tagged, "already exists")]:
            with self.subTest(change=change.__name__):
                self.start()
                change(self.world)
                self.assertEqual(self.refused(message), [])

    def test_nothing_is_published_over_something_else(self):
        def tree(world): world.trees[MERGE] = "another"
        def tag(world): world.tags["v1.2.3"] = OTHER
        def asset(world): world.releases[0]["assets"] = [world.asset("Hansom.dmg", b"another")]
        def extra(world): world.releases[0]["assets"] = [world.asset("other.zip", b"another", "starter")]
        def notes(world): world.releases[0]["body"] = "Other words"
        def target(world): world.releases[0]["target_commitish"] = OTHER
        def twice(world): world.releases.append(dict(world.releases[0], id=7))
        for change, message in [(tree, "Merged source differs"), (tag, "another commit"), (asset, "asset differs"), (extra, "Unexpected release asset"),
                                (notes, "notes differ"), (target, "another commit"), (twice, "More than one release")]:
            with self.subTest(change=change.__name__):
                self.start()
                self.world.merged, self.world.merges = True, 1
                self.world.releases.append({"id": 1, "tag_name": "v1.2.3", "target_commitish": MERGE, "body": "Changes.", "draft": True,
                                            "prerelease": False, "assets": [], "html_url": ""})
                change(self.world)
                self.assertEqual(self.refused(message), [])

    def test_a_published_release_is_never_repaired(self):
        self.publish()
        self.world.releases[0]["assets"].pop()
        self.assertEqual(self.refused("missing an asset"), [])


if __name__ == "__main__":
    unittest.main()
